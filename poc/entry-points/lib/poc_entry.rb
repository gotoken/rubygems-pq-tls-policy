# frozen_string_literal: true

require_relative "poc_entry/gate"

# LIBRARY side of the PoC: a caller supplies declarative requirements as data.
# Nothing here reads environment variables or configuration files; choosing
# those belongs to the applications (poc_entry/application.rb).
module PocEntry
  class Unusable < StandardError; end
  class Unsupported < StandardError; end

  Entry = Struct.new(:origin, :policy)

  module_function

  # +policy+ is a plain Hash in the poc/policy-format. It is added to whatever
  # is already required and cannot relax it.
  def use(policy, origin: "caller")
    require_relative "poc_entry/policy"
    reason = Policy.invalid_reason(policy)
    raise Unusable, "#{origin}: #{reason}" if reason

    deliver([Entry.new(origin, policy.dup.freeze)])
    Gate.arm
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

  # A runtime without a client cannot check anything. Refuse if any policy
  # requires it, and say so otherwise.
  def deliver(entries, client: method(:client))
    require_relative "poc_entry/policy"
    required = entries.any? { |entry| Policy.required?(entry.policy) }
    chosen = client.call
    chosen.add(entries)
    Gate.client = chosen
    Gate.required ||= required
  rescue LoadError
    raise Unsupported, "this RubyGems has no client that can apply the policy" if required

    warn "[tls-policy] this RubyGems cannot observe connections; nothing is reported"
  end
end
