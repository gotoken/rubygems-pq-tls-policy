# frozen_string_literal: true

require "rubygems/vendored_net_http"
require_relative "policy"
require_relative "report"

module PocEntry
  # Stand-in for the #28 consumer: holds the policies it was given and records
  # when a connection used them. It hooks Gem::Net::HTTP only, so it sees
  # RubyGems' and Bundler's connections and no application traffic.
  module StubClient
    # Not a StandardError, so that no `rescue => e` on the way (Bundler's
    # self-install, the plugin loader, its bug report template) swallows it.
    class Refused < SystemExit
      def initialize(message)
        super(1, message)
      end
    end

    @entries = [].freeze

    class << self
      attr_reader :entries

      # Append only: there is no way to replace or remove an entry.
      def add(new_entries)
        @entries = (@entries + new_entries).freeze
        trace("arrived", new_entries.map(&:origin).join(","))
        Gem::Net::HTTP.prepend(Hook) unless Gem::Net::HTTP <= Hook
      end

      def trace(event, detail)
        file = ENV["POC_ENTRY_LOG"]
        File.write(file, "#{Process.pid} #{event} #{detail}\n", mode: "a") if file
      end

      def check!(http, socket)
        observed = observe(socket)
        entries.each do |entry|
          result = Policy.evaluate(normalize(entry.policy), observed)
          result["connection"] = { "host" => http.address, "port" => http.port }
          trace("checked", "#{entry.origin} #{result['decision']}")
          line = Report.line(entry.origin, result)
          warn line
          raise Refused, line if result["decision"] == "reject"
        end
      end

      def observe(socket)
        chain = socket.peer_cert_chain&.map do |cert|
          OpenSSL::ASN1.decode(cert.to_der).value[1].value[0].oid
        end
        { "group" => (socket.group if socket.respond_to?(:group)), "chain_signature_oids" => chain }
      end

      # The format allows algorithm names; compare as OIDs.
      def normalize(policy)
        rule = policy["certificate_signature"] or return policy
        oids = rule["allowed_algorithms"].map { |name| oid(name) }
        policy.merge("certificate_signature" => rule.merge("allowed_algorithms" => oids))
      end

      def oid(name)
        OpenSSL::ASN1::ObjectId.new(name).oid
      rescue OpenSSL::ASN1::ASN1Error
        name
      end
    end

    module Hook
      def connect
        super
        return unless use_ssl?

        begin
          StubClient.check!(self, @socket.io)
        rescue Exception # rubocop:disable Lint/RescueException
          close_refused
          raise
        end
      end

      private

      def close_refused
        @socket&.close
      end
    end
  end
end
