# frozen_string_literal: true

module PocEntry
  # Validation and evaluation of the draft poc/policy-format version 1. A
  # stand-in for the #28 consumer; it uses no gem and no OpenSSL.
  module Policy
    ACTIONS = %w[reject report].freeze
    RULES = {
      "key_exchange" => "allowed_groups",
      "certificate_signature" => "allowed_algorithms"
    }.freeze

    module_function

    # Returns nil when valid, otherwise a reason that quotes no input values.
    def invalid_reason(policy)
      return "policy is not an object" unless policy.is_a?(Hash)
      return "unsupported policy version" unless policy["version"] == 1
      return "unknown top-level key" unless (policy.keys - RULES.keys - %w[version require_authenticated]).empty?

      RULES.each do |name, list|
        next unless policy.key?(name)

        reason = invalid_rule(policy[name], list)
        return "#{name}: #{reason}" if reason
      end
      return unless policy.key?("require_authenticated")
      return "require_authenticated must be a boolean" unless [true, false].include?(policy["require_authenticated"])

      "require_authenticated: false contradicts a rejecting rule" if
        !policy["require_authenticated"] && rejects?(policy)
    end

    def invalid_rule(rule, list)
      return "not an object" unless rule.is_a?(Hash)
      return "missing or unknown key" unless rule.keys.sort == [list, "on_mismatch", "on_unavailable"].sort

      values = rule[list]
      return "#{list} must be a non-empty list of strings" unless
        values.is_a?(Array) && !values.empty? && values.all?(String)

      "unknown action" unless ACTIONS.include?(rule["on_mismatch"]) && ACTIONS.include?(rule["on_unavailable"])
    end

    def rejects?(policy)
      RULES.keys.any? { |name| policy[name]&.values_at("on_mismatch", "on_unavailable")&.include?("reject") }
    end

    # Whether a connection that cannot be shown to comply must be refused.
    def required?(policy)
      policy["require_authenticated"] == true || rejects?(policy)
    end

    # observed: authenticated, tls_version, resumed, group, leaf_signature_oid
    def evaluate(policy, observed)
      checks = [authentication(policy, observed)]
      if (rule = policy["key_exchange"])
        group = observed["group"]
        found = group && rule["allowed_groups"].any? { |g| g.casecmp?(group) }
        # TLS 1.3 resumption still exchanges keys; TLS 1.2 does not.
        resumed = observed["resumed"] && observed["tls_version"] != "TLSv1.3"
        checks << check("key_exchange", rule, group, found, origin(observed, resumed))
      end
      if (rule = policy["certificate_signature"])
        oid = observed["leaf_signature_oid"]
        found = oid && rule["allowed_algorithms"].include?(oid)
        checks << check("certificate_signature", rule, oid, found, origin(observed, observed["resumed"]))
      end
      { "version" => 1, "decision" => checks.any? { |c| c["action"] == "reject" } ? "reject" : "allow",
        "checks" => checks }
    end

    def authentication(policy, observed)
      value = observed["authenticated"] || "unavailable"
      action = required?(policy) ? "reject" : "report"
      rule = { "on_mismatch" => action, "on_unavailable" => action }
      seen = value unless value == "unavailable"
      check("authentication", rule, seen, value == "verified", origin(observed, observed["resumed"]))
    end

    def origin(observed, from_original)
      return "unknown" if observed["resumed"].nil?

      from_original ? "original_handshake" : "this_handshake"
    end

    def check(name, rule, seen, found, observed_in)
      status = if seen.nil? then "unavailable"
               else found ? "match" : "mismatch"
               end
      action = status == "match" ? "allow" : rule["on_#{status}"]
      reason = { "match" => "allowed", "mismatch" => "observed value is not allowed",
                 "unavailable" => "this runtime gave no observation" }.fetch(status)
      { "rule" => name, "status" => status, "observed" => Array(seen), "action" => action, "reason" => reason,
        "observed_in" => observed_in }
    end
  end
end
