# frozen_string_literal: true

require_relative "test_helper"
require "rbconfig"

class PatchLoadTest < Minitest::Test
  include EnvHelper

  def test_install_if_enabled_returns_false_when_disabled
    with_env("RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => nil) do
      refute Gem::PqTlsPolicy.install_if_enabled
    end
  end

  def test_diagnostic_runs
    output = StringIO.new
    assert Gem::PqTlsPolicy::Diagnostic.report(output)
    assert_includes output.string, "ruby="
  rescue LoadError
    skip "OpenSSL unavailable on this runtime"
  end

  # A subprocess, because removing HTTPSPool breaks RubyGems itself. With a
  # vendored Gem::Net::HTTP the policy does not need the pool.
  def test_diagnostic_runtime_line_agrees_with_key_exchange_policy
    script = <<~RUBY
      require "rubygems/request"
      Gem::Request.send(:remove_const, :HTTPSPool) if defined?(Gem::Request::HTTPSPool)
      require "rubygems_pq_tls_policy"
      Gem::PqTlsPolicy::Diagnostic.report($stdout)
    RUBY
    lib = File.expand_path("../lib", __dir__)
    output = IO.popen([RbConfig.ruby, "-I#{lib}", "-e", script], &:read)

    assert $?.success?, output
    policy = output[/^key_exchange_policy=(\w+)$/, 1]
    refute_nil policy, output
    assert_equal policy, output[/^pq_tls_policy_runtime=(\w+)$/, 1], output
  end

  def test_enabled_policy_fails_early_on_unsupported_runtime
    require "openssl"

    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS" => "X25519MLKEM768"
    ) do
      # As in validate_runtime!, JRuby has no OpenSSL library version to check.
      skip "runtime supports PQ TLS policy" if OpenSSL::SSL::SSLSocket.method_defined?(:group) &&
        (RUBY_ENGINE == "jruby" || Gem::PqTlsPolicy.openssl_runtime_version_at_least?(3, 5, 0))

      error = assert_raises(Gem::PqTlsPolicy::UnsupportedRuntime) do
        Gem::PqTlsPolicy.install_if_enabled
      end

      assert_includes error.message, "RubyGems PQ TLS policy cannot be enabled"
      assert_includes error.message, "OpenSSL"
    end
  rescue LoadError
    skip "OpenSSL unavailable on this runtime"
  end

  def test_plugin_entrypoint_exits_on_policy_error
    singleton = class << Gem::PqTlsPolicy; self; end
    singleton.alias_method :__original_install_if_enabled, :install_if_enabled
    singleton.define_method(:install_if_enabled) do
      raise Gem::PqTlsPolicy::UnsupportedRuntime, "unsupported runtime"
    end

    _, err = capture_io do
      error = assert_raises(SystemExit) do
        Gem::PqTlsPolicy.install_if_enabled_for_plugin!
      end

      refute error.success?
    end

    assert_includes err, "RubyGems PQ TLS policy failed to load"
    assert_includes err, "unsupported runtime"
    assert_includes err, "Gem::PqTlsPolicy::UnsupportedRuntime"
  ensure
    if singleton&.method_defined?(:__original_install_if_enabled)
      singleton.alias_method :install_if_enabled, :__original_install_if_enabled
      singleton.remove_method :__original_install_if_enabled
    end
  end
end
