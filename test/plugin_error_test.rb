# frozen_string_literal: true

require_relative "test_helper"

require "fileutils"
require "rbconfig"
require "tmpdir"

# Loads the plugin entrypoint of a broken copy of this gem the way RubyGems
# does, which rescues the error and goes on. RubyGems 3.1 and older rescue every
# Exception, which is what the loader does here.
class PluginErrorTest < Minitest::Test
  PREFIX = "RUBYGEMS_GEM_SERVER_TLS_"
  LIB = File.expand_path("../lib", __dir__)

  LOADER = <<~'RUBY'
    begin
      load ARGV.fetch(0)
    rescue ::Exception => e
      warn "swallowed by RubyGems: #{e.class}"
    end
    puts "command ran"
  RUBY

  BREAKAGES = {
    "SyntaxError" => ->(lib) { File.write(File.join(lib, "patch.rb"), "def (\n") },
    "LoadError" => ->(lib) { File.delete(File.join(lib, "config.rb")) },
    "NoMethodError" => ->(lib) { File.write(File.join(lib, "diagnostic.rb"), "nil.broken\n") }
  }.freeze

  ENFORCING = [
    { "KEY_EXCHANGE_POLICY" => "pq_required" },
    { "CERT_SIGNATURE_POLICY" => "pq_required" },
    { "CERT_SIGNATURE_POLICY" => "pq_observe" },
    { "KEY_EXCHANGE_POLICY" => "pqc_only" },
    { "KEY_EXCHANGE_POLICY" => "pq_required", "KEY_EXCHANGE_TRACE" => "1" }
  ].freeze

  def test_configured_policy_aborts_whatever_fails
    BREAKAGES.each do |error, breakage|
      with_broken_copy(breakage) do |plugin|
        ENFORCING.each do |env|
          out, err, success = load_plugin(plugin, env)

          refute success, "#{error} #{env}: #{err}"
          assert_equal "", out
          assert_includes err, "RubyGems PQ TLS policy failed to load"
          assert_includes err, "(#{error})"
        end
      end
    end
  end

  # An error raised by an installation step, not by loading our files. The
  # redefinition goes last so that it wins.
  def test_configured_policy_aborts_when_installation_fails
    breakage = lambda do |lib|
      File.open(File.join(File.dirname(lib), "rubygems_pq_tls_policy.rb"), "a") do |file|
        file.puts "def (Gem::PqTlsPolicy).install!(*); nil.broken; end"
      end
    end
    with_broken_copy(breakage) do |plugin|
      _out, err, success = load_plugin(plugin, "KEY_EXCHANGE_TRACE" => nil, "CERT_SIGNATURE_POLICY" => "pq_required")

      refute success
      assert_includes err, "RubyGems PQ TLS policy failed to load"
      assert_includes err, "(NoMethodError)"
    end
  end

  def test_trace_only_warns_and_goes_on
    with_broken_copy(BREAKAGES.fetch("SyntaxError")) do |plugin|
      %w[KEY_EXCHANGE_TRACE CERT_SIGNATURE_TRACE].each do |name|
        out, err, success = load_plugin(plugin, name => "1")

        assert success, err
        assert_equal "command ran\n", out
        assert_includes err, "[rubygems:tls] warning: tracing is not available"
        refute_includes err, "swallowed"
      end
    end
  end

  def test_trace_only_warns_on_an_unsupported_runtime
    breakage = lambda do |lib|
      File.open(File.join(File.dirname(lib), "rubygems_pq_tls_policy.rb"), "a") do |file|
        file.puts "def (Gem::PqTlsPolicy).validate_runtime!(*); raise Gem::PqTlsPolicy::UnsupportedRuntime, 'no hook'; end"
      end
    end
    with_broken_copy(breakage) do |plugin|
      out, err, success = load_plugin(plugin, "KEY_EXCHANGE_TRACE" => "1")

      assert success, err
      assert_equal "command ran\n", out
      assert_includes err, "tracing is not available: no hook"
    end
  end

  def test_unconfigured_is_left_to_rubygems
    with_broken_copy(BREAKAGES.fetch("SyntaxError")) do |plugin|
      [nil, "", "default", "off", "disabled"].each do |value|
        out, err, success = load_plugin(plugin, "KEY_EXCHANGE_POLICY" => value, "CERT_SIGNATURE_POLICY" => value)

        assert success, err
        assert_equal "command ran\n", out
        assert_includes err, "swallowed by RubyGems: SyntaxError"
      end
    end
  end

  private

  def with_broken_copy(breakage)
    Dir.mktmpdir do |dir|
      FileUtils.cp_r(LIB, dir)
      breakage.call(File.join(dir, "lib", "rubygems_pq_tls_policy"))
      yield File.join(dir, "lib", "rubygems_plugin.rb")
    end
  end

  def load_plugin(plugin, values)
    clean = ENV.keys.grep(/\A(#{PREFIX}|BUNDLE|RUBY(OPT|LIB)\z)/).map { |key| [key, nil] }.to_h
    env = clean.merge(values.map { |key, value| [PREFIX + key, value] }.to_h)

    Dir.mktmpdir do |dir|
      out = File.join(dir, "out")
      err = File.join(dir, "err")
      success = system(env, RbConfig.ruby, "-e", LOADER, plugin, out: out, err: err)
      [File.read(out), File.read(err), success]
    end
  end
end
