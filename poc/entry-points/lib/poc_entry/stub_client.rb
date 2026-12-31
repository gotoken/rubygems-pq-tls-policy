# frozen_string_literal: true

require_relative "policy"
require_relative "report"

module PocEntry
  # Stand-in for the #28 consumer: holds the policies it was given and checks
  # each new connection. It cannot check a request on an already open one.
  module StubClient
    @entries = [].freeze
    @exit = false

    class << self
      attr_reader :entries

      # Append only: there is no way to replace or remove an entry.
      def add(new_entries)
        @entries = (@entries + new_entries).freeze
      end

      def prepare(_http) = nil

      def verify(http, socket)
        observed = observe(http, socket)
        entries.each do |entry|
          result = Policy.evaluate(normalize(entry.policy), observed)
          result["connection"] = { "host" => http.address, "port" => http.port }
          line = Report.line(entry.origin, result)
          warn line
          raise Refused, line if result["decision"] == "reject"
        end
      end

      def observe(http, socket)
        certificate = socket.peer_cert
        { "authenticated" => authenticated(http, socket), "tls_version" => socket.ssl_version,
          "resumed" => socket.session_reused?,
          "group" => (socket.group if socket.respond_to?(:group)),
          "leaf_signature_oid" => certificate && OpenSSL::ASN1.decode(certificate.to_der).value[1].value[0].oid }
      end

      # Weaker than #28's: a verify callback that accepts a failure is not seen.
      def authenticated(http, socket)
        certificate = socket.peer_cert
        verified = http.verify_mode != OpenSSL::SSL::VERIFY_NONE && socket.verify_result == OpenSSL::X509::V_OK &&
                   certificate && OpenSSL::SSL.verify_certificate_identity(certificate, http.address)
        verified ? "verified" : "unverified"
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
  end
end
