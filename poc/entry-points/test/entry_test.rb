# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "tmpdir"
require_relative "../lib/poc_entry"
require_relative "../lib/poc_entry/report"

class EntryTest < Minitest::Test
  CASES = JSON.parse(File.read(File.expand_path("../../policy-format/fixtures/cases.json", __dir__)))
  REQUIRE = { "version" => 1, "key_exchange" => { "allowed_groups" => ["X25519MLKEM768"],
                                                  "on_mismatch" => "reject", "on_unavailable" => "reject" } }.freeze
  RELAXED = { "version" => 1, "key_exchange" => { "allowed_groups" => ["x25519"],
                                                  "on_mismatch" => "report", "on_unavailable" => "report" } }.freeze

  def test_shared_policy_cases
    CASES["policies"].each do |c|
      assert_equal c["valid"], PocEntry::Policy.invalid_reason(c["policy"]).nil?, c["name"]
    end
  end

  def test_shared_evaluation_cases
    CASES["evaluations"].each do |c|
      result = PocEntry::Policy.evaluate(c["policy"], c["observed"])
      assert_equal c["expected_statuses"], result["checks"].to_h { |x| x.values_at("rule", "status") }, c["name"]
      assert_equal c["expected_decision"], result["decision"], c["name"]
    end
  end

  def test_absent_policy_loads_nothing
    with_dir do |dir|
      assert_equal [[], []], resolve(dir)
    end
  end

  def test_every_trusted_source_adds_a_requirement
    with_dir do |dir|
      system = gemrc(dir, "system", policy(dir, "system.json", REQUIRE))
      user = gemrc(dir, "user", policy(dir, "user.json", RELAXED))
      env = { "RUBYGEMS_TLS_POLICY" => policy(dir, "env.json", RELAXED) }
      entries, = resolve(dir, env: env, gemrcs: [["system gemrc", system], ["user gemrc", user]])
      assert_equal ["system gemrc", "user gemrc", "RUBYGEMS_TLS_POLICY"], entries.map(&:origin)
      assert_equal %w[reject allow allow], decisions(entries, "x25519"), "a later source must not relax"
    end
  end

  def test_norc_does_not_drop_a_gemrc_policy
    with_dir do |dir|
      file = gemrc(dir, "system", policy(dir, "system.json", REQUIRE))
      require "rubygems/config_file"
      Gem.configuration = Gem::ConfigFile.new(["--norc"])
      assert_equal 1, resolve(dir, gemrcs: [["system gemrc", file]]).first.size
    ensure
      Gem.configuration = nil
    end
  end

  def test_project_config_cannot_select_or_relax
    with_dir do |dir|
      relaxed = policy(dir, "relaxed.json", RELAXED)
      Dir.mkdir("#{dir}/.bundle")
      File.write("#{dir}/.bundle/config", "---\nBUNDLE_TLS_POLICY: \"#{relaxed}\"\n")
      env = { "RUBYGEMS_TLS_POLICY" => policy(dir, "required.json", REQUIRE),
              "BUNDLE_GEMFILE" => "#{dir}/sub/Gemfile" }
      entries, warnings = resolve(dir, env: env, project_config: PocEntry::Sources.project_config_file(env))
      assert_equal %w[reject], decisions(entries, "x25519")
      assert_match(/ignored/, warnings.join)
    end
  end

  def test_relative_path_is_refused
    assert_unusable(/must be absolute/) { |_dir| "policy.json" }
  end

  def test_url_is_not_fetched
    assert_unusable(/must be absolute/) { |_dir| "https//example.invalid/p.json" }
  end

  def test_missing_file_is_not_the_same_as_no_policy
    assert_unusable(/not readable/) { |dir| "#{dir}/nope.json" }
  end

  def test_invalid_json_is_refused_without_quoting_it
    error = assert_unusable(/not valid JSON/) do |dir|
      File.write("#{dir}/p.json", "token: s3cretpw")
      "#{dir}/p.json"
    end
    refute_includes error.message, "s3cretpw"
  end

  def test_unsupported_version_is_refused
    assert_unusable(/unsupported policy version/) { |dir| policy(dir, "v2.json", { "version" => 2 }) }
  end

  def test_caller_argument_is_validated
    assert_raises(PocEntry::Sources::Unusable) { PocEntry.use({ "version" => 1, "plugin" => "x" }) }
  end

  def test_runtime_without_a_client_refuses_a_required_policy
    missing = -> { raise LoadError }
    entry = PocEntry::Sources::Entry
    assert_raises(PocEntry::Unsupported) { PocEntry.deliver([entry.new("env", REQUIRE)], client: missing) }
    assert_output("", /nothing is reported/) { PocEntry.deliver([entry.new("env", RELAXED)], client: missing) }
  end

  def test_report_prints_only_result_fields
    result = PocEntry::Policy.evaluate(REQUIRE, { "group" => nil })
    result["connection"] = { "host" => "example.org", "port" => 443, "password" => "s3cretpw" }
    line = PocEntry::Report.line("env", result)
    assert_includes line, "key_exchange=unavailable(-) reject: this runtime gave no observation"
    refute_includes line, "s3cretpw"
  end

  private

  def with_dir
    Dir.mktmpdir { |dir| yield dir }
  end

  def policy(dir, name, data)
    File.write("#{dir}/#{name}", JSON.generate(data))
    "#{dir}/#{name}"
  end

  def gemrc(dir, name, path)
    File.write("#{dir}/#{name}.gemrc", "---\ntls_policy: #{path}\n")
    "#{dir}/#{name}.gemrc"
  end

  def resolve(dir, env: {}, gemrcs: [], project_config: "#{dir}/.bundle/config")
    PocEntry::Sources.resolve(env: env, gemrcs: gemrcs, project_config: project_config)
  end

  def decisions(entries, group)
    entries.map { |e| PocEntry::Policy.evaluate(e.policy, { "group" => group })["decision"] }
  end

  def assert_unusable(pattern)
    with_dir do |dir|
      path = yield dir
      error = assert_raises(PocEntry::Sources::Unusable) { resolve(dir, env: { "RUBYGEMS_TLS_POLICY" => path }) }
      assert_match pattern, error.message
      error
    end
  end
end
