# frozen_string_literal: true

require "rubygems/tls_policy" # raises LoadError without the #28 patch
require_relative "report"

module PocEntry
  # Hands policy data to the #28 consumer, using the process-wide requirement
  # list added by process-requirements.patch. A prototype, not a proposed API.
  # A refusal is the client's ViolationError, a SecurityError: final, not
  # retried, and reported by the patched `gem` and `bundle` as an error.
  module Client
    class << self
      def add(entries)
        entries.each do |entry|
          Gem::TLSPolicy.require_for_process(Gem::TLSPolicy.new(entry.policy), reporter(entry.origin))
        end
      end

      # The connection pools decided before the policy was resolved, so attach
      # the check to this connection here.
      def prepare(http)
        http.extend(Gem::TLSPolicy::Connection) unless Gem::TLSPolicy.requirements.empty?
      end

      def verify(_http, _socket) = nil # done by the client's on_connect

      # The client only stores results, and `exec` skips at_exit, so print each
      # one as it is recorded.
      def reporter(origin)
        results = Gem::TLSPolicy::Results.new
        results.define_singleton_method(:record) do |result|
          super(result)
          warn Report.line(origin, result)
          self
        end
        results
      end
    end
  end
end
