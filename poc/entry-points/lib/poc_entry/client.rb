# frozen_string_literal: true

require "rubygems/tls_policy" # raises LoadError without the #28 patch
require_relative "report"

module PocEntry
  # Hands policy data to the #28 consumer, using the process-wide requirement
  # list added by process-requirements.patch.
  module Client
    @exit_on_reject = false

    class << self
      # A command-line process exits on a refusal: the client's error is a
      # StandardError, which Bundler's self-install would swallow and its CLI
      # would report as a bug. A library gets the exception.
      attr_accessor :exit_on_reject

      def add(entries)
        entries.each do |entry|
          Gem::TLSPolicy.require_for_process(Gem::TLSPolicy.new(entry.policy), reporter(entry.origin))
        end
      end

      # The client only stores results, and `exec` skips at_exit, so print each
      # one as it is recorded.
      def reporter(origin)
        results = Gem::TLSPolicy::Results.new
        results.define_singleton_method(:record) do |result|
          super(result)
          warn Report.line(origin, result)
          exit(1) if result["decision"] == "reject" && Client.exit_on_reject
          self
        end
        results
      end
    end
  end
end
