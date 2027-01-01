# frozen_string_literal: true

require_relative "test_helper"

# Loads Gem::Net::HTTP where RubyGems has it, as before any real connection.
require "rubygems/request"
require "rbconfig"
require "tmpdir"

class VersionSupportTest < Minitest::Test
  Support = Gem::PqTlsPolicy::VersionSupport
  Refused = Gem::PqTlsPolicy::UnsupportedRuntime
  Bundler = Gem::PqTlsPolicy::BundlerSupport
  Rubygems = Gem::PqTlsPolicy::RubygemsSupport
  PRODUCTS = [Bundler, Rubygems].freeze

  def allowed(support, version)
    { support.override_env => version }
  end

  def refusal(support, version, env = {}, &probe)
    assert_raises(Refused) { support.check!(version, true, env, &probe || -> { flunk "probed" }) }.message
  end

  def test_classes
    PRODUCTS.each do |support|
      { "2.8.0" => :unlisted, "3.8.0" => :unlisted, "4.0.27" => :newer_patch, "4.1.4" => :supported,
        "4.1.4.1" => :newer_patch, "4.1.5" => :newer_patch, "4.1.4.rc1" => :prerelease,
        "4.1.5.rc1" => :prerelease, "4.2.0.dev" => :prerelease, "4.2.0" => :unlisted,
        "5.0.0" => :unlisted }.each do |version, status|
        assert_equal status, support.status(version), "#{support.name} #{version}"
      end
    end
    assert_equal :too_old, Bundler.status("2.5.6")
    assert_equal :too_old, Bundler.status("2.5.7.rc1")
  end

  def test_the_documented_versions_are_supported
    %w[2.5.7 2.5.23 2.6.9 2.7.2 4.0.26 4.1.4].each { |v| assert_equal :supported, Bundler.status(v), v }
    %w[3.5.0 3.5.23 3.6.9 3.7.2 4.0.26 4.1.4].each { |v| assert_equal :supported, Rubygems.status(v), v }
  end

  def test_incompatible_comes_first_and_no_permission_admits_it
    listed = Support.new(name: "Thing", tested: { "4.1" => "4.1.4" }, override_env: "ALLOW", known_bad: ["= 4.1.6"])
    [[Bundler, "2.5.6"], [Bundler, "2.5.7.rc1"], [listed, "4.1.6"]].each do |support, version|
      message = refusal(support, version, allowed(support, version))

      assert_includes message, "#{support.name} #{version} is incompatible"
      refute_includes message, support.override_env
    end
  end

  def test_supported_versions_are_silent
    PRODUCTS.each do |support|
      assert_nil support.check!("4.1.4", true, {}) { flunk "probed" }
      refute support.needs_probe?("4.1.4")
    end
  end

  def test_prereleases_and_unlisted_minors_need_the_exact_version_allowed
    PRODUCTS.each do |support|
      %w[4.1.5.rc1 4.1.4.rc1 4.2.0.dev 4.2.0].each do |version|
        message = refusal(support, version)
        assert_includes message, "#{support.name} #{version} is not tested"
        assert_includes message, "#{support.override_env}=#{version}"
        refusal(support, version, allowed(support, "4.2"))
        refute support.needs_probe?(version, {})

        warning = support.check!(version, true, allowed(support, version)) { nil }
        assert_includes warning, "not tested"
        assert_includes warning, "because #{support.override_env}=#{version} is set"
        assert_includes warning, "some requests may not be checked"
        assert support.needs_probe?(version, allowed(support, version))
      end
    end
  end

  def test_a_newer_patch_runs_when_the_probe_finds_no_problem
    PRODUCTS.each do |support|
      %w[4.0.27 4.1.5].each do |version|
        warning = support.check!(version, true, {}) { nil }

        assert_includes warning, "#{support.name} #{version} is not tested"
        assert_includes warning, "some requests may not be checked"
        assert support.needs_probe?(version, {})
      end
    end
  end

  def test_no_permission_admits_a_failed_probe
    PRODUCTS.each do |support|
      %w[4.1.5 4.1.5.rc1 4.2.0].each do |version|
        message = refusal(support, version, allowed(support, version)) { "is incompatible: x does not reach" }

        assert_includes message, "#{support.name} #{version} is incompatible: x does not reach"
        refute_includes message, support.override_env
      end
    end
  end

  def test_only_rubygems_refusals_say_how_to_update_this_gem
    assert_includes refusal(Rubygems, "4.2.0"), "gem install --local FILE"
    refute_includes refusal(Bundler, "4.2.0"), "gem install --local"
  end

  def test_observing_warns_and_never_probes
    PRODUCTS.each do |support|
      %w[4.1.5 4.1.5.rc1 4.2.0].each do |version|
        warning = support.check!(version, false, allowed(support, version)) { flunk "probed" }

        assert_includes warning, "not tested"
        assert_includes warning, "some requests may not be checked"
      end
    end
    assert_includes Bundler.check!("2.5.6", false, {}) { flunk "probed" }, "is incompatible"
    assert_includes Bundler.check!("4.1.5", false, {}, note: "Earlier.") { flunk "probed" }, ". Earlier."
  end
end

class RuntimeProbeTest < Minitest::Test
  Probe = Gem::PqTlsPolicy::RuntimeProbe
  PATHS = %w[rubygems_fetch bundler_metadata bundler_download].freeze

  def report(**changes)
    fields = { "rubygems" => "1", "bundler" => "2", "bundler_lib" => "/nonexistent", **PATHS.to_h { |p| [p, "reached"] } }
    fields.merge(changes.transform_keys(&:to_s)).compact.map { |name, value| "#{name}\t#{value}\n" }.join
  end

  def judge(output, lib = "/nonexistent")
    Probe.judge(output, lib, rubygems: "1", bundler: "2")
  end

  def test_judging_a_report
    assert_nil judge(report)
    assert_nil judge("rubygems\t1\nrubygems_fetch\treached\n", nil)
    missed = judge(report(bundler_download: "no connection (returned)"))
    assert_includes missed, "is incompatible with this policy: bundler_download does not reach the policy"
    ["", "garbage\n", report(bundler_metadata: nil)].each do |output|
      assert_includes judge(output), "could not be checked"
      assert_includes judge(output), "bundler_metadata"
      assert_includes judge(output), "unreadable output"
    end
    assert_includes judge(report(bundler: "3")), "same versions"
    assert_includes judge(report(bundler_lib: "/other")), "same versions"
  end

  def check(body, timeout: 30)
    Dir.mktmpdir do |dir|
      File.write("#{dir}/probe.rb", body)
      Probe.check(nil, script: "#{dir}/probe.rb", timeout: timeout)
    end
  end

  def test_a_crash_a_timeout_and_unreadable_output_fail
    assert_includes check("exit 3"), "exited with 3"
    assert_includes check("Process.kill(:KILL, Process.pid)"), "failed (it exited with"
    assert_includes check("sleep 30", timeout: 1), "no answer in 1 seconds"
    assert_includes check('puts "nothing"'), "unreadable output"
    assert_includes check(%q(puts "rubygems_fetch\treached"; exit 1)), "exited with 1"
  end

  def test_the_probe_inherits_no_preload_policy_proxy_or_bundler_setting
    names = %w[RUBYOPT RUBYLIB RUBYGEMS_GEMDEPS RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY
               BUNDLE_GEMFILE BUNDLER_VERSION GEMRC HTTPS_PROXY http_proxy]
    old = names.to_h { |name| [name, ENV[name]] }
    names.each { |name| ENV[name] = "-W0" }
    seen = check(<<~RUBY)
      left = %w[#{names.join(' ')}].select { |name| ENV[name] == "-W0" }
      puts "rubygems\\t\#{Gem::VERSION}", "rubygems_fetch\\t\#{left.empty? ? 'reached' : left.join(',')}"
    RUBY

    assert_nil seen
  ensure
    old.each { |name, value| ENV[name] = value }
  end

  def test_the_probe_reaches_the_policy_with_this_rubygems_and_bundler
    skip "this RubyGems has no Gem::Net::HTTP" unless defined?(Gem::Net::HTTP)

    script = 'require "bundler"; $LOAD_PATH.unshift ARGV[0]; require "rubygems_pq_tls_policy"; ' \
      'problem = Gem::PqTlsPolicy::RuntimeProbe.problem; ' \
      'abort "json loaded" if $LOADED_FEATURES.grep(%r{/json/}).any?; puts problem.inspect'
    lib = File.expand_path("../lib", __dir__)
    output = IO.popen([RbConfig.ruby, "-e", script, lib], err: %i[child out], &:read)

    assert_equal "nil\n", output
  end
end
