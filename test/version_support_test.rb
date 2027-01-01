# frozen_string_literal: true

require_relative "test_helper"

class VersionSupportTest < Minitest::Test
  Support = Gem::PqTlsPolicy::VersionSupport
  Refused = Gem::PqTlsPolicy::UnsupportedRuntime
  SUPPORT = Support.new(name: "Thing", min: "2.5.7", tested: { "2.5" => "2.5.23", "4.1" => "4.1.4" },
    override_env: "ALLOW", known_bad: ["= 4.1.6"])

  def test_status
    { "2.5.6" => :too_old, "2.5.7.rc1" => :too_old, "2.5.7" => :tested, "2.5.24" => :newer_patch,
      "2.6.0" => :new_minor, "4.0.27" => :new_minor, "4.1.4" => :tested, "4.1.4.rc1" => :newer_patch,
      "4.1.4.1" => :newer_patch, "4.1.5.rc1" => :newer_patch, "4.1.6" => :known_bad,
      "4.2.0.dev" => :new_minor, "5.0.0" => :new_minor }.each do |version, status|
      assert_equal status, SUPPORT.status(version), version
    end
  end

  def test_tables_cover_the_documented_versions
    %w[2.5.7 2.5.23 2.6.9 2.7.2 4.0.26 4.1.4].each do |version|
      assert_equal :tested, Gem::PqTlsPolicy::BundlerSupport.status(version), version
    end
    assert_equal :tested, Gem::PqTlsPolicy::RubygemsSupport.status("4.1.4")
    assert_equal :too_old, Gem::PqTlsPolicy::RubygemsSupport.status("3.4.22")
  end

  def test_tested_and_older_versions_need_no_probe
    %w[4.1.4 2.4.0].each { |version| assert_nil SUPPORT.check!(version, true, {}) { flunk "probed" } }
  end

  def test_newer_patch_runs_when_the_probe_finds_no_problem
    assert_includes SUPPORT.check!("4.1.5", true, {}) { nil }, "a probe, not a test"
  end

  def test_newer_patch_is_refused_when_the_probe_finds_a_problem
    error = assert_raises(Refused) { SUPPORT.check!("4.1.5", true, {}) { "the probe failed" } }

    assert_includes error.message, "the probe failed"
    assert_includes SUPPORT.check!("4.1.5", true, { "ALLOW" => "4.1.5" }) { flunk "probed" }, "unsupported"
  end

  def test_new_minor_is_refused_without_a_probe
    assert_raises(Refused) { SUPPORT.check!("4.2.0", true, {}) { flunk "probed" } }
    assert_raises(Refused) { SUPPORT.check!("4.2.0", true, { "ALLOW" => "4.2" }) { nil } }
    assert_includes SUPPORT.check!("4.2.0", true, { "ALLOW" => "4.2.0" }) { nil }, "unsupported"
  end

  def test_the_override_does_not_admit_a_known_bad_version
    assert_raises(Refused) { SUPPORT.check!("4.1.6", true, { "ALLOW" => "4.1.6" }) { nil } }
  end

  def test_observing_only_warns
    %w[4.1.5 4.1.6 4.2.0].each do |version|
      assert_includes SUPPORT.check!(version, false, {}) { flunk "probed" }, "reported as far as"
    end
  end

  def test_judging_a_report
    report = { "rubygems" => "1", "bundler" => "2",
      "paths" => { "rubygems_fetch" => "reached", "bundler_metadata" => "reached", "bundler_download" => "reached" } }
    judge = ->(value, lib = "lib") { Gem::PqTlsPolicy::RuntimeProbe.judge(value, lib, rubygems: "1", bundler: "2") }

    assert_nil judge.(report)
    assert_nil judge.({ "rubygems" => "1", "paths" => { "rubygems_fetch" => "reached" } }, nil)
    assert_includes judge.(nil), "failed"
    assert_includes judge.(report.merge("bundler" => "3")), "same versions"
    assert_includes judge.(report.merge("paths" => { "rubygems_fetch" => "reached" })), "bundler_metadata"
    missed = report["paths"].merge("bundler_download" => "opened a socket or resolved a name (open)")
    assert_includes judge.(report.merge("paths" => missed)), "bundler_download"
  end

  def test_the_probe_reaches_the_policy_with_this_rubygems
    assert_nil Gem::PqTlsPolicy::RuntimeProbe.problem(nil) if defined?(Gem::Net::HTTP)
  end
end
