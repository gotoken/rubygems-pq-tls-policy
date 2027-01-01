# frozen_string_literal: true

require_relative "test_helper"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require "rubygems_pq_tls_policy/launcher"

class LauncherTest < Minitest::Test
  Launcher = Gem::PqTlsPolicy::Launcher
  LIB = File.expand_path("../lib", __dir__)
  POLICY_VARIABLES = Gem::PqTlsPolicy::Config.constants.grep(/_ENV\z/)
    .map { |name| Gem::PqTlsPolicy::Config.const_get(name) }.freeze
  CERT_REQUIRED = { "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_required" }.freeze
  CERT_OBSERVE = { "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_observe" }.freeze

  def config(env = {})
    Gem::PqTlsPolicy::Config.new(env)
  end

  def run_ruby(env, *args)
    # Also drops what `bundle exec` adds, which preloads its own Bundler.
    inherited = ENV.keys.grep(/\A(BUNDLE_|BUNDLER_|RUBYOPT\z|RUBYLIB\z)/) + POLICY_VARIABLES
    clean = inherited.to_h { |name| [name, nil] }
    Open3.capture3(clean.merge(env), RbConfig.ruby, *args)
  end

  def run_launcher(env, *args)
    run_ruby(env, Launcher::ENTRY, *args)
  end

  # The launcher's guards need the RubyGems copy of net-http (RubyGems 3.5).
  def guards_available?
    require "rubygems/request"
    !Gem::PqTlsPolicy.send(:vendored_net_http).nil?
  end

  # The launcher set up as for `bundle exec` (no OpenSSL needed), then BODY.
  def run_prepared(env, body)
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    run_ruby(env, "-e", <<~RUBY)
      require #{File.join(LIB, 'rubygems_pq_tls_policy/launcher').dump}
      Launcher = Gem::PqTlsPolicy::Launcher
      Launcher.send(:prepare, ["exec"], ">= 0.a")
      #{body}
    RUBY
  end

  def check_bundler(version, env)
    capture_io { Launcher.send(:check_bundler, Gem::Version.new(version), config(env)) }.last
  end

  def test_launcher_file_is_named_bundle_and_is_not_executable
    assert_equal "bundle", File.basename(Launcher::ENTRY)
    assert File.file?(Launcher::ENTRY)
    refute File.executable?(Launcher::ENTRY)
  end

  def test_runs_bundler_silently_without_a_policy
    out, err, status = run_launcher({}, "--version")

    assert status.success?, err
    assert_match(/\d+\.\d+\.\d+/, out)
    refute_includes err, "[rubygems:tls]"
  end

  def test_takes_the_bundler_version_argument_like_the_stock_stub
    out, err, status = run_launcher({}, "_0.0.1_", "--version")

    refute status.success?
    assert_empty out
    assert_match(/bundler.*\(= 0\.0\.1\)/, err)
  end

  def test_invalid_configuration_stops_before_bundler
    out, err, status = run_launcher({ "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "bogus" }, "--version")

    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "Bundler was not started"
    assert_includes err, "InvalidConfiguration"
  end

  # An application may lock another openssl version than the default one.
  def test_openssl_is_not_loaded_at_launch_without_a_required_policy
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    [{ "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1" }, CERT_OBSERVE, CERT_REQUIRED].each do |env|
      out, err, status = run_ruby(env, "-e", <<~RUBY)
        require #{File.join(LIB, 'rubygems_pq_tls_policy/launcher').dump}
        Gem::PqTlsPolicy::Launcher.send(:prepare, ["console"], ">= 0.a")
        puts $LOADED_FEATURES.any? { |path| path.end_with?("/openssl.rb") }
      RUBY

      assert status.success?, err
      assert_equal "#{env == CERT_REQUIRED}\n", out, env.inspect
    end
  end

  def test_invalid_value_with_only_a_trace_variable_warns_and_runs_bundler
    env = { "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1",
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE" => "bogus" }
    out, err, status = run_launcher(env, "--version")

    assert status.success?, err
    assert_match(/\d+\.\d+\.\d+/, out)
    assert_includes err, "[rubygems:tls] warning: tracing is not available:"
    assert_includes err, "InvalidConfiguration"
  end

  def test_invalid_value_stops_before_bundler_when_observing_by_policy
    out, err, status = run_launcher(
      CERT_OBSERVE.merge("RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE" => "bogus"), "--version"
    )

    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "Bundler was not started"
  end

  def test_unexpected_setup_error_stops_before_bundler
    out, err, status = run_ruby(CERT_REQUIRED, "-e", <<~RUBY, "--", "--version")
      require #{File.join(LIB, 'rubygems_pq_tls_policy/launcher').dump}
      def (Gem::PqTlsPolicy).install_hook!; raise IOError, "boom"; end
      Gem::PqTlsPolicy::Launcher.start
    RUBY

    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "Bundler was not started: boom (IOError)"
  end

  def test_old_bundler_is_refused_under_a_required_policy
    error = assert_raises(Gem::PqTlsPolicy::UnsupportedRuntime) { check_bundler("2.4.22", CERT_REQUIRED) }
    assert_includes error.message, "refusing to run Bundler 2.4.22 under a required policy"
  end

  def test_bundler_that_replaces_the_checked_client_is_refused_under_a_required_policy
    error = assert_raises(Gem::PqTlsPolicy::UnsupportedRuntime) { check_bundler("2.5.6", CERT_REQUIRED) }
    assert_includes error.message, "refusing to run Bundler 2.5.6 under a required policy"
  end

  def test_old_bundler_is_reported_when_observing
    err = check_bundler("2.4.22", "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1")
    assert_includes err, "metadata connections are not reported"
  end

  def test_supported_bundler_is_accepted_and_a_newer_one_is_reported
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    assert_empty check_bundler("2.5.7", CERT_REQUIRED)
    assert_empty check_bundler("4.1.4", CERT_REQUIRED)
    assert_includes check_bundler("4.2.0.dev", CERT_OBSERVE), "is not tested with this policy, being a prerelease"
  end

  def test_newer_bundler_is_refused_under_a_required_policy
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    error = assert_raises(Gem::PqTlsPolicy::UnsupportedRuntime) { check_bundler("4.2.0", CERT_REQUIRED) }
    assert_includes error.message, "Bundler 4.2.0 is not tested with this policy"
  end

  def test_newer_bundler_selected_on_the_load_path_stops_before_its_command_line
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    run_with_fake_bundler("99.1.0", CERT_REQUIRED) do |out, err, status|
      assert_equal 1, status.exitstatus
      assert_equal "fake_bundler_loaded\n", out
      assert_includes err, "Bundler was not started"
      assert_includes err, "Bundler 99.1.0 is not tested with this policy"
    end
  end

  # The stand-in has no request paths, so its probe fails.
  def test_allowing_a_version_does_not_admit_one_that_fails_the_probe
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    env = CERT_REQUIRED.merge("RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER" => "99.1.0")
    run_with_fake_bundler("99.1.0", env) do |_out, err, _status|
      assert_includes err, "Bundler was not started"
      assert_includes err, "Bundler 99.1.0 is incompatible with this policy: bundler_metadata does not reach"
    end
  end

  def test_override_for_another_version_does_not_apply
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    env = CERT_REQUIRED.merge("RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER" => "99.1")
    run_with_fake_bundler("99.1.0", env) do |_out, err, status|
      assert_equal 1, status.exitstatus
      assert_includes err, "Bundler was not started"
    end
  end

  PERMISSIONS = [Gem::PqTlsPolicy::BundlerSupport, Gem::PqTlsPolicy::RubygemsSupport]
    .map(&:override_env).freeze

  # A Gemfile that sets both permissions, then the two checks and what an exec
  # into another Bundler would see. The probe is left out.
  GEMFILE_THEN_CHECK = <<~RUBY
    require "bundler"
    require "tempfile"
    gemfile = Tempfile.new("Gemfile")
    gemfile.write(#{PERMISSIONS.map { |name| "ENV[#{name.dump}] = '99.1.0'\n" }.join.dump})
    gemfile.close
    Bundler::Dsl.new.eval_gemfile(gemfile.path)
    def (Gem::PqTlsPolicy::RuntimeProbe).problem; end
    %i[check_untested_bundler! check_untested_rubygems!].each do |check|
      Gem::PqTlsPolicy.send(check, Gem::Version.new("99.1.0"), Gem::PqTlsPolicy.config)
    rescue Gem::PqTlsPolicy::Error => e
      puts e.message
    end
    $stdout.flush
    Bundler.with_original_env do
      system(RbConfig.ruby, "-e", "p ENV.values_at(*ARGV)", *#{PERMISSIONS.inspect})
    end
  RUBY

  def test_a_gemfile_cannot_allow_an_untested_version
    out, err, status = run_prepared(CERT_REQUIRED.merge(PERMISSIONS.to_h { |n| [n, nil] }), GEMFILE_THEN_CHECK)

    assert status.success?, err
    assert_includes out, "Bundler 99.1.0 is not tested with this policy; refusing"
    assert_includes out, "RubyGems 99.1.0 is not tested with this policy; refusing"
    assert_includes out, "[nil, nil]"
    refute_includes err, "It runs"
  end

  def test_the_caller_can_allow_an_untested_version
    env = CERT_REQUIRED.merge(PERMISSIONS.to_h { |n| [n, "99.1.0"] })
    out, err, status = run_prepared(env, GEMFILE_THEN_CHECK)

    assert status.success?, err
    assert_equal %(["99.1.0", "99.1.0"]\n), out
    PERMISSIONS.each { |name| assert_includes err, "It runs because #{name}=99.1.0 is set" }
  end

  # The plugin can be loaded after the Gemfile ran. Bundler kept what was there
  # before it.
  def test_a_plugin_loaded_after_the_gemfile_takes_no_permission_from_it
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    name = Gem::PqTlsPolicy::BundlerSupport.override_env
    out, err, = run_ruby({ name => nil }, "-I", LIB, "-e", <<~RUBY)
      require "bundler"
      ENV[#{name.dump}] = "99.1.0"
      require "rubygems_pq_tls_policy"
      p Gem::PqTlsPolicy::BundlerSupport.override?("99.1.0")
    RUBY

    assert_equal "false\n", out, err
  end

  # A stand-in Bundler to put on the load path, as with RUBYLIB.
  def with_fake_bundler(version)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "bundler.rb"), "module Bundler; VERSION = #{version.dump}; end\nputs :fake_bundler_loaded\n")
      yield dir
    end
  end

  # Runs the launcher with the stand-in first on the load path. The selected gem
  # has no lib of its own, like a default gem, so the stand-in is what loads on
  # every runtime.
  def run_with_fake_bundler(version, env)
    with_fake_bundler(version) do |dir|
      with_installed_bundler("4.0.25", executable: "require \"bundler\"\n", lib: false) do |gem_path|
        yield run_ruby(env.merge("RUBYLIB" => dir, "GEM_PATH" => gem_path), Launcher::ENTRY, "_4.0.25_", "--version")
      end
    end
  end

  # Bundler's own executable puts its lib before RUBYLIB, so a Bundler
  # installed as a regular gem is the one stock `bundle` loads.
  def test_selected_bundler_gem_wins_over_the_load_path_under_a_required_policy
    assert_selected_bundler_runs(CERT_REQUIRED)
  end

  def test_selected_bundler_gem_wins_over_the_load_path_when_observing
    assert_selected_bundler_runs(CERT_OBSERVE)
  end

  def assert_selected_bundler_runs(policy)
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    with_fake_bundler("2.4.22") do |load_path|
      with_installed_bundler("4.0.25") do |gem_path|
        env = policy.merge("RUBYLIB" => load_path, "GEM_PATH" => gem_path)
        out, err, status = run_ruby(env, Launcher::ENTRY, "_4.0.25_")

        assert status.success?, err
        assert_equal "ran 4.0.25\n", out
        refute_includes err, "2.4.22"
      end
    end
  end

  # A GEM_PATH with a stand-in Bundler gem whose executable starts like
  # Bundler's own.
  def with_installed_bundler(version, executable: nil, lib: true)
    Dir.mktmpdir do |dir|
      root = File.join(dir, "gems", "bundler-#{version}")
      FileUtils.mkdir_p(["#{root}/exe", "#{root}/lib", "#{dir}/specifications"])
      File.write("#{root}/lib/bundler.rb", "module Bundler; VERSION = #{version.dump}; end\n") if lib
      FileUtils.rmdir("#{root}/lib") unless lib
      File.write("#{root}/exe/bundle", executable || <<~'RUBY')
        base_path = File.expand_path("../lib", __dir__)
        $LOAD_PATH.unshift(base_path) if File.exist?(base_path)
        require "bundler"
        puts "ran #{Bundler::VERSION}"
      RUBY
      File.write("#{dir}/specifications/bundler-#{version}.gemspec", Gem::Specification.new do |spec|
        spec.name = "bundler"
        spec.version = version
        spec.summary = "stand-in"
        spec.authors = ["test"]
        spec.files = ["exe/bundle", *("lib/bundler.rb" if lib)]
        spec.bindir = "exe"
        spec.executables = ["bundle"]
      end.to_ruby)
      yield [dir, *Gem.path].join(File::PATH_SEPARATOR)
    end
  end

  def test_required_policy_is_refused_without_the_rubygems_copy_of_net_http
    skip "this RubyGems has Gem::Net::HTTP" if guards_available?

    out, err, status = run_launcher(CERT_REQUIRED, "--version")

    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "this RubyGems has no Gem::Net::HTTP"
  end

  def test_bundler_found_first_on_the_load_path_is_the_one_checked
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    run_with_fake_bundler("2.4.22", CERT_REQUIRED) do |out, err, status|
      assert_equal 1, status.exitstatus
      assert_equal "fake_bundler_loaded\n", out
      assert_includes err, "refusing to run Bundler 2.4.22 under a required policy"
    end
  end

  def test_bundler_loaded_before_the_launcher_is_checked
    skip "this RubyGems has no Gem::Net::HTTP" unless guards_available?

    with_fake_bundler("2.4.22") do |dir|
      _out, err, status = run_ruby(CERT_REQUIRED, "-I#{dir}", "-rbundler", Launcher::ENTRY, "--version")

      assert_equal 1, status.exitstatus
      assert_includes err, "refusing to run Bundler 2.4.22 under a required policy"
    end
  end

  def test_plain_http_is_refused_before_connecting_and_fails_the_command
    out, err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      require "socket"
      server = TCPServer.new("127.0.0.1", 0)
      begin
        Gem::Net::HTTP.new("127.0.0.1", server.addr[1]).start
      rescue Gem::PqTlsPolicy::Violation => e
        puts e.message
      end
      puts "accepted=\#{!server.wait_readable(0.2).nil?}"
    RUBY

    assert_equal 1, status.exitstatus
    assert_includes out, 'host="127.0.0.1" would be contacted without TLS'
    assert_includes out, "accepted=false"
    assert_includes err, "TLS policy failure"
  end

  def test_plain_http_is_reported_once_per_host_and_allowed_when_observing
    out, err, status = run_prepared(CERT_OBSERVE, <<~RUBY)
      require "socket"
      server = TCPServer.new("127.0.0.1", 0)
      2.times { Gem::Net::HTTP.new("127.0.0.1", server.addr[1]).start.finish }
      puts "accepted=\#{!server.wait_readable(0.2).nil?}"
    RUBY

    assert status.success?, err
    assert_includes out, "accepted=true"
    assert_equal 1, err.scan("host=127.0.0.1 is not TLS").size
  end

  def test_failure_stops_kernel_load
    out, err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      require "tempfile"
      script = Tempfile.new(["app", ".rb"])
      script.write("puts :app_ran")
      script.close
      Launcher.record_failure(Gem::PqTlsPolicy::Violation.new("first"))
      Kernel.load(script.path)
    RUBY

    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "TLS policy failure: first"
  end

  def test_policy_stays_when_the_environment_changes
    out, _err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      ENV.delete("RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY")
      puts Gem::PqTlsPolicy.config.cert_signature_pq_required?
    RUBY

    assert status.success?
    assert_equal "true\n", out
  end

  def test_failure_turns_a_successful_exit_into_a_failure_and_is_reported_once
    _out, err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      Launcher.record_failure(Gem::PqTlsPolicy::Violation.new("first"))
      Launcher.record_failure(Gem::PqTlsPolicy::Violation.new("second"))
    RUBY

    assert_equal 1, status.exitstatus
    assert_equal 1, err.scan("TLS policy failure: first").size
    refute_includes err, "second"
  end

  def test_failure_is_reported_when_warnings_are_off
    _out, err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      $VERBOSE = nil
      Launcher.record_failure(Gem::PqTlsPolicy::Violation.new("first"))
    RUBY

    assert_equal 1, status.exitstatus
    assert_includes err, "TLS policy failure: first"
  end

  def test_unforeseen_error_in_the_check_is_a_failure_when_required
    out, err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      module Boom
        def certificate_signature_failure(*)
          raise IOError, "boom"
        end
      end
      Gem::PqTlsPolicy.singleton_class.prepend(Boom)
      begin
        Gem::PqTlsPolicy.check_net_http_connection!(Object.new)
      rescue Gem::PqTlsPolicy::Violation => e
        puts e.message
      end
    RUBY

    assert_equal 1, status.exitstatus
    assert_includes out, "could not be checked"
    assert_includes err, "TLS policy failure"
  end

  def test_failure_keeps_another_exit_status
    _out, err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      Launcher.record_failure(Gem::PqTlsPolicy::Violation.new("first"))
      exit 7
    RUBY

    assert_equal 7, status.exitstatus
    assert_includes err, "TLS policy failure: first"
  end

  def test_no_failure_keeps_the_exit_status
    _out, err, status = run_prepared(CERT_REQUIRED, "exit 0")

    assert status.success?
    assert_empty err
  end

  def test_failure_stops_kernel_exec
    out, err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      Launcher.record_failure(Gem::PqTlsPolicy::Violation.new("first"))
      Kernel.exec(#{RbConfig.ruby.dump}, "-e", "puts :replaced")
    RUBY

    assert_equal 1, status.exitstatus
    assert_empty out
    assert_includes err, "TLS policy failure: first"
  end

  def test_kernel_exec_works_without_a_failure
    out, _err, status = run_prepared(CERT_REQUIRED, %(Kernel.exec(#{RbConfig.ruby.dump}, "-e", "puts :replaced")))

    assert status.success?
    assert_equal "replaced\n", out
  end

  # The listener would accept a connection; none must arrive.
  def test_connections_are_refused_before_connecting_after_a_failure
    out, err, status = run_prepared(CERT_REQUIRED, <<~RUBY)
      require "socket"
      server = TCPServer.new("127.0.0.1", 0)
      Launcher.record_failure(Gem::PqTlsPolicy::Violation.new("first"))
      2.times do
        begin
          Gem::Net::HTTP.new("127.0.0.1", server.addr[1]).start
        rescue Gem::PqTlsPolicy::Violation => e
          puts e.message
        end
      end
      puts "accepted=\#{!server.wait_readable(0.2).nil?}"
    RUBY

    assert_equal 1, status.exitstatus
    assert_equal 2, out.scan("connection refused because the TLS policy already failed").size
    assert_includes out, "accepted=false"
    assert_includes err, "2 later connection attempt(s) were refused"
  end
end
