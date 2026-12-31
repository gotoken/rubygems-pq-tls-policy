# frozen_string_literal: true

require_relative "helper"

# The shared fixture (poc/policy-format). No socket is involved.
class TestPolicyFormat < Minitest::Test
  CASES = JSON.parse(File.read(File.expand_path("../../policy-format/fixtures/cases.json", __dir__)))

  CASES["policies"].each do |c|
    define_method("test_policy: #{c["name"]}") do
      if c["valid"]
        policy = Gem::TLSPolicy.new(c["policy"])
        assert_equal c["policy"], policy.to_h
      else
        assert_raises(Gem::TLSPolicy::InvalidError) { Gem::TLSPolicy.new(c["policy"]) }
      end
    end
  end

  CASES["evaluations"].each do |c|
    define_method("test_evaluation: #{c["name"]}") do
      result = Gem::TLSPolicy.new(c["policy"]).evaluate(c["observed"])
      assert_equal c["expected_statuses"], result["checks"].to_h {|check| [check["rule"], check["status"]] }
      assert_equal c["expected_decision"], result["decision"]
      if c["expected_observed_in"]
        assert_equal c["expected_observed_in"], result["checks"].to_h {|check| [check["rule"], check["observed_in"]] }
      end
      assert_equal c["observed"]["authenticated"], result["connection"]["authenticated"]
      assert_equal 1, result["version"]
      assert_equal result, JSON.parse(JSON.generate(result)), "a result is JSON data"
    end
  end

  def policy_data
    { "version" => 1, "key_exchange" => { "allowed_groups" => ["a"], "on_mismatch" => "reject", "on_unavailable" => "report" } }
  end

  def test_policy_is_an_immutable_copy
    data = policy_data
    policy = Gem::TLSPolicy.new(data)
    data["key_exchange"]["allowed_groups"] << "b"
    assert_equal ["a"], policy.to_h["key_exchange"]["allowed_groups"]
    assert policy.frozen?
    assert_raises(FrozenError) { policy.to_h["key_exchange"]["allowed_groups"] << "c" }
    assert_raises(FrozenError) { policy.to_h["key_exchange"]["on_mismatch"] << "x" }
  end

  def test_policies_compare_by_value
    a = Gem::TLSPolicy.new(policy_data)
    b = Gem::TLSPolicy.new(policy_data)
    assert_equal a, b
    assert_equal 1, { a => 1, b => 2 }.size
    refute_equal a, Gem::TLSPolicy.new("version" => 1)
  end

  def test_symbol_keys_and_subclasses_of_hash_are_refused
    assert_raises(Gem::TLSPolicy::InvalidError) { Gem::TLSPolicy.new(version: 1) }
    assert_raises(Gem::TLSPolicy::InvalidError) { Gem::TLSPolicy.new(Class.new(Hash).new.merge("version" => 1)) }
    assert_raises(Gem::TLSPolicy::InvalidError) { Gem::TLSPolicy.new("version" => 1.0) }
  end

  def test_unknown_key_in_a_rule
    data = policy_data
    data["key_exchange"]["callback"] = "x"
    assert_raises(Gem::TLSPolicy::InvalidError) { Gem::TLSPolicy.new(data) }
  end

  def test_observation_error_always_rejects
    data = policy_data
    data["key_exchange"]["on_mismatch"] = "report"
    result = Gem::TLSPolicy.new(data).evaluate("group" => nil, "errors" => { "key_exchange" => "boom" })
    assert_equal "error", result["checks"][1]["status"]
    assert_equal "reject", result["decision"]
  end

  def test_evaluation_failure_is_an_error_check
    result = Gem::TLSPolicy.new(policy_data).evaluate("group" => 42)
    assert_equal %w[error reject], result["checks"][1].values_at("status", "action")
  end

  def test_algorithm_names_are_resolved_to_oids
    policy = Gem::TLSPolicy.new("version" => 1, "certificate_signature" => {
      "allowed_algorithms" => ["sha256WithRSAEncryption"], "on_mismatch" => "reject", "on_unavailable" => "reject"
    })
    result = policy.evaluate("authenticated" => "verified", "leaf_signature_oid" => "1.2.840.113549.1.1.11")
    assert_equal "allow", result["decision"]
  end

  def test_a_violation_is_not_a_standard_error
    refute_operator Gem::TLSPolicy::ViolationError, :<, StandardError
    assert_operator Gem::TLSPolicy::ViolationError, :<, SecurityError
  end

  def test_a_rule_that_can_reject_implies_authentication
    assert Gem::TLSPolicy.new(policy_data).require_authenticated?
    data = policy_data
    data["key_exchange"]["on_mismatch"] = "report"
    refute Gem::TLSPolicy.new(data).require_authenticated?
    assert Gem::TLSPolicy.new(data.merge("require_authenticated" => true)).require_authenticated?
  end

  def test_results_list_is_bounded
    results = Gem::TLSPolicy::Results.new(2)
    3.times {|i| results.record(i) }
    assert_equal [1, 2], results.to_a
    assert_equal 1, results.dropped
  end

  def test_constructors_take_only_a_policy_object
    assert_raises(ArgumentError) { Gem::RemoteFetcher.new(nil, nil, {}, tls_policy: policy_data) }
    assert_raises(ArgumentError) { Gem::RemoteFetcher.new(nil, nil, {}, tls_policy: Gem::TLSPolicy.new(policy_data), tls_results: []) }
    assert_raises(ArgumentError) { Gem::Request::ConnectionPools.new(nil, [], 1, tls_policy: Object.new) }
  end
end
