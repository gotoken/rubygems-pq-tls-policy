# frozen_string_literal: true

require_relative "poc_entry/sources"

# Application layer of the PoC. It hands policy data to the client; #28 replaces
# StubClient with the real consumer.
module PocEntry
  class Unsupported < StandardError; end

  module_function

  # Explicit caller argument, for a library. +policy+ is a plain Hash. It is
  # added to the configured policies and cannot relax them.
  def use(policy, origin: "caller")
    reason = Policy.invalid_reason(policy)
    raise Sources::Unusable, "#{origin}: #{reason}" if reason

    deliver([Sources::Entry.new(origin, policy.dup.freeze)])
  end

  # Selects the configured policies. Without one, nothing further is loaded.
  def configure(**options)
    entries, warnings = Sources.resolve(**options)
    warnings.each { |message| warn "[tls-policy] #{message}" }
    deliver(entries) unless entries.empty?
    entries
  end

  # For processes where an exception could be swallowed: exit instead.
  def configure!
    configure
    Client.exit_on_reject = true if defined?(Client)
  rescue Sources::Unusable, Unsupported => e
    abort "[tls-policy] refused before connecting: #{e.message}"
  end

  # The #28 consumer when RubyGems has it, otherwise the stand-in.
  def client
    require_relative "poc_entry/client"
    Client
  rescue LoadError => e
    raise unless e.path == "rubygems/tls_policy"

    require_relative "poc_entry/stub_client"
    StubClient
  end

  # A runtime without the client cannot check anything. Refuse if any policy
  # requires it, and say so otherwise.
  def deliver(entries, client: method(:client))
    client.call.add(entries)
  rescue LoadError
    if entries.any? { |entry| Policy.rejects?(entry.policy) }
      raise Unsupported, "this RubyGems has no client that can apply the policy"
    end

    warn "[tls-policy] this RubyGems cannot observe connections; nothing is reported"
  end
end
