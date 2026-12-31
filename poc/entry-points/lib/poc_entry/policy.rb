# frozen_string_literal: true

module PocEntry
  # Validation and evaluation of poc/policy-format version 1. A stand-in until
  # the #28 consumer is available; it uses no gem and no OpenSSL.
  module Policy
    ACTIONS = %w[reject report].freeze
    SCOPES = %w[leaf chain_any chain_all].freeze
    RULES = {
      "key_exchange" => "allowed_groups",
      "certificate_signature" => "allowed_algorithms"
    }.freeze

    module_function

    # Returns nil when valid, otherwise a reason that quotes no input values.
    def invalid_reason(policy)
      return "policy is not an object" unless policy.is_a?(Hash)
      return "unsupported policy version" unless policy["version"] == 1
      return "unknown top-level key" unless (policy.keys - RULES.keys - ["version"]).empty?

      RULES.each do |name, list|
        next unless policy.key?(name)

        reason = invalid_rule(policy[name], list, name == "certificate_signature")
        return "#{name}: #{reason}" if reason
      end
      nil
    end

    def invalid_rule(rule, list, scoped)
      keys = [list, "on_mismatch", "on_unavailable"]
      keys << "scope" if scoped
      return "not an object" unless rule.is_a?(Hash)
      return "missing or unknown key" unless rule.keys.sort == keys.sort

      values = rule[list]
      return "#{list} must be a non-empty list of strings" unless
        values.is_a?(Array) && !values.empty? && values.all?(String)
      return "unknown action" unless ACTIONS.include?(rule["on_mismatch"]) && ACTIONS.include?(rule["on_unavailable"])

      "unknown scope" if scoped && !SCOPES.include?(rule["scope"])
    end

    def rejects?(policy)
      RULES.keys.any? { |name| policy[name]&.values_at("on_mismatch", "on_unavailable")&.include?("reject") }
    end

    # observed: { "group" => String|nil, "chain_signature_oids" => Array|nil }
    def evaluate(policy, observed)
      checks = []
      if (rule = policy["key_exchange"])
        group = observed["group"]
        found = group && rule["allowed_groups"].any? { |g| g.casecmp?(group) }
        checks << check("key_exchange", rule, group && [group], found)
      end
      if (rule = policy["certificate_signature"])
        chain = observed["chain_signature_oids"]
        chain = nil if chain && chain.empty?
        allowed = rule["allowed_algorithms"]
        found = chain && case rule["scope"]
                         when "leaf" then allowed.include?(chain.first)
                         when "chain_any" then chain.any? { |oid| allowed.include?(oid) }
                         else chain.all? { |oid| allowed.include?(oid) }
                         end
        checks << check("certificate_signature", rule, chain, found)
      end
      { "version" => 1, "decision" => checks.any? { |c| c["action"] == "reject" } ? "reject" : "allow",
        "checks" => checks }
    end

    def check(name, rule, observed, found)
      status = if observed.nil? then "unavailable"
               else found ? "match" : "mismatch"
               end
      action = status == "match" ? "allow" : rule["on_#{status}"]
      reason = { "match" => "allowed", "mismatch" => "observed value is not allowed",
                 "unavailable" => "this runtime gave no observation" }.fetch(status)
      { "rule" => name, "status" => status, "observed" => observed, "action" => action, "reason" => reason }
    end
  end
end
