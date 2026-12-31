# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "tmpdir"
require_relative "../lib/poc_entry"
require_relative "../lib/poc_entry/application"
require_relative "../lib/poc_entry/json"
require_relative "../lib/poc_entry/policy"
require_relative "../lib/poc_entry/report"

class EntryTest < Minitest::Test
  CASES = JSON.parse(File.read(File.expand_path("../../policy-format/fixtures/cases.json", __dir__)))
  REQUIRE = { "version" => 1, "key_exchange" => { "allowed_groups" => ["X25519MLKEM768"],
                                                  "on_mismatch" => "reject", "on_unavailable" => "reject" } }.freeze
  RELAXED = { "version" => 1, "key_exchange" => { "allowed_groups" => ["x25519"],
                                                  "on_mismatch" => "report", "on_unavailable" => "report" } }.freeze
  App = PocEntry::Application

  def test_shared_policy_cases
    CASES["policies"].each do |c|
      assert_equal c["valid"], PocEntry::Policy.invalid_reason(c["policy"]).nil?, c["name"]
    end
  end

  def test_shared_evaluation_cases
    CASES["evaluations"].each do |c|
      result = PocEntry::Policy.evaluate(c["policy"], c["observed"])
      assert_equal c["expected_statuses"], column(result, "status"), c["name"]
      assert_equal c["expected_decision"], result["decision"], c["name"]
      assert_equal c["expected_observed_in"], column(result, "observed_in"), c["name"] if c["expected_observed_in"]
    end
  end

  def test_parser_agrees_with_json_on_every_shared_policy
    CASES["policies"].each do |c|
      text = JSON.pretty_generate(c["policy"])
      assert_equal JSON.parse(text), PocEntry::Json.parse(text), c["name"]
    end
  end

  def test_parser_refuses_what_it_does_not_understand
    ['', '{', '{}x', '{"a":1,}', '[1,]', '{"a" 1}', '{a:1}', '1.5', '01', '1e3', '"\n"', '"\\u0041"',
     '{"a":1,"a":2}', "[" * 20 + "]" * 20, "\"\xff\"", "nul"].each do |text|
      assert_raises(PocEntry::Json::Error, text.inspect) { PocEntry::Json.parse(text) }
    end
    assert_equal({ "a" => [1, true, nil, "é"] }, PocEntry::Json.parse(%({ "a" : [1, true, null, "é"] }\n)))
  end

  def test_no_policy_means_no_source
    with_dir { |_dir| assert_equal [], App.capture(env: {}, gemrcs: []) }
  end

  def test_every_trusted_source_adds_a_requirement
    with_dir do |dir|
      system = gemrc(dir, "system", "tls_policy: #{policy(dir, 'system.json', REQUIRE)}")
      user = gemrc(dir, "user", ":tls_policy: \"#{policy(dir, 'user.json', RELAXED)}\"")
      env = { "RUBYGEMS_TLS_POLICY" => policy(dir, "env.json", RELAXED) }
      entries = App.entries(App.capture(env: env, gemrcs: [["system gemrc", system], ["user gemrc", user]]))
      assert_equal ["system gemrc", "user gemrc", "RUBYGEMS_TLS_POLICY"], entries.map(&:origin)
      decisions = entries.map { |e| PocEntry::Policy.evaluate(e.policy, observed("x25519"))["decision"] }
      assert_equal %w[reject allow allow], decisions, "a later source must not relax"
    end
  end

  def test_capture_is_not_altered_by_later_changes
    with_dir do |dir|
      env = { "RUBYGEMS_TLS_POLICY" => policy(dir, "p.json", REQUIRE) }
      sources = App.capture(env: env, gemrcs: [])
      policy(dir, "p.json", RELAXED)
      env["RUBYGEMS_TLS_POLICY"] << "x"
      env.clear
      assert_equal [REQUIRE], Dir.chdir("/") { App.entries(sources) }.map(&:policy)
    end
  end

  def test_a_gemrc_mention_that_is_not_the_one_form_is_unusable
    ["tls_policy:\n  - /p.json", "{tls_policy: /p.json}", "gem:\n  tls_policy: /p.json",
     "\"tls_policy\": /p.json", "tls_policy:", "tls_policy: /p.json # why"].each do |line|
      assert_unusable(/one line/) { |dir| [{}, [["user gemrc", gemrc(dir, "u", line)]]] }
    end
    with_dir do |dir|
      assert_equal [], App.capture(env: {}, gemrcs: [["user gemrc", gemrc(dir, "u", "# tls_policy: /x")]])
    end
  end

  def test_project_config_cannot_select_and_is_warned_about
    with_dir do |dir|
      Dir.mkdir("#{dir}/.bundle")
      File.write("#{dir}/.bundle/config", "---\nBUNDLE_TLS_POLICY: \"/x.json\"\n")
      env = { "BUNDLE_GEMFILE" => "#{dir}/sub/Gemfile" }
      assert_equal [], App.capture(env: env, gemrcs: [])
      assert_match(/ignored/, App.project_warnings(App.project_config_file(env)).join)
    end
  end

  def test_unusable_sources
    assert_unusable(/must be absolute/) { [{ "RUBYGEMS_TLS_POLICY" => "policy.json" }, []] }
    assert_unusable(/must be absolute/) { [{ "RUBYGEMS_TLS_POLICY" => "https//example.invalid/p" }, []] }
    assert_unusable(/not readable/) { |dir| [{ "RUBYGEMS_TLS_POLICY" => "#{dir}/nope.json" }, []] }
    assert_unusable(/unsupported policy version/) do |dir|
      [{ "RUBYGEMS_TLS_POLICY" => policy(dir, "v2.json", { "version" => 2 }) }, []]
    end
    error = assert_unusable(/not valid JSON/) do |dir|
      File.write("#{dir}/p.json", "token: s3cretpw")
      [{ "RUBYGEMS_TLS_POLICY" => "#{dir}/p.json" }, []]
    end
    refute_includes error.message, "s3cretpw"
  end

  def test_library_argument_is_validated
    assert_raises(PocEntry::Unusable) { PocEntry.use({ "version" => 1, "plugin" => "x" }) }
  end

  def test_runtime_without_a_client_refuses_a_required_policy
    missing = -> { raise LoadError }
    entry = PocEntry::Entry
    assert_raises(PocEntry::Unsupported) { PocEntry.deliver([entry.new("env", REQUIRE)], client: missing) }
    assert_output("", /nothing is reported/) { PocEntry.deliver([entry.new("env", RELAXED)], client: missing) }
  end

  def test_report_prints_only_result_fields
    result = PocEntry::Policy.evaluate(REQUIRE, observed(nil))
    result["connection"] = { "host" => "example.org", "port" => 443, "password" => "s3cretpw" }
    line = PocEntry::Report.line("env", result)
    assert_includes line, "key_exchange=unavailable(-) reject: this runtime gave no observation"
    refute_includes line, "s3cretpw"
  end

  private

  def observed(group)
    { "authenticated" => "verified", "tls_version" => "TLSv1.3", "resumed" => false, "group" => group }
  end

  def column(result, key)
    result["checks"].to_h { |check| check.values_at("rule", key) }
  end

  def with_dir
    Dir.mktmpdir { |dir| yield dir }
  end

  def policy(dir, name, data)
    File.write("#{dir}/#{name}", JSON.generate(data))
    "#{dir}/#{name}"
  end

  def gemrc(dir, name, text)
    File.write("#{dir}/#{name}.gemrc", "---\n#{text}\n")
    "#{dir}/#{name}.gemrc"
  end

  def assert_unusable(pattern)
    with_dir do |dir|
      env, gemrcs = yield dir
      error = assert_raises(PocEntry::Unusable) { App.entries(App.capture(env: env, gemrcs: gemrcs)) }
      assert_match pattern, error.message
      error
    end
  end
end
