# frozen_string_literal: true

require_relative "test_helper"

require "openssl"
require "rbconfig"
require "tempfile"

# Installing the policy prepends process-global RubyGems classes, so every test
# here runs in its own Ruby process.
class InstallTest < Minitest::Test
  LIB = File.expand_path("../lib", __dir__)

  PRELUDE = <<~'RUBY'
    require "rubygems_pq_tls_policy"
    require "openssl"
    require "rubygems/request"

    def vendored?
      defined?(Gem::Net::HTTP) && !(defined?(::Net::HTTP) && Gem::Net::HTTP.equal?(::Net::HTTP))
    end

    def policy_stub(name, &block)
      singleton = Gem::PqTlsPolicy.singleton_class
      singleton.send(:define_method, name, &block)
      singleton.send(:private, name) if name == :vendored_net_http || name == :ruby_engine
    end

    def checked?(klass)
      klass.ancestors.include?(Gem::PqTlsPolicy::PerConnectionCheck)
    end

    def pool_patched?
      Gem::Request::HTTPPool.ancestors.include?(Gem::PqTlsPolicy::RequestHTTPPoolPatch)
    end

    # Accepts one connection on a local port, over TLS with a freshly made RSA
    # certificate when tls is true, and answers one HTTP request.
    def serve(tls)
      require "socket"
      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]
      cert = nil
      if tls
        key = OpenSSL::PKey::RSA.new(2048)
        cert = OpenSSL::X509::Certificate.new
        cert.version = 2
        cert.serial = 1
        cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=127.0.0.1")
        cert.public_key = key.public_key
        cert.not_before = Time.now - 60
        cert.not_after = Time.now + 3600
        factory = OpenSSL::X509::ExtensionFactory.new(cert, cert)
        cert.add_extension(factory.create_extension("subjectAltName", "IP:127.0.0.1"))
        cert.sign(key, OpenSSL::Digest::SHA256.new)
        context = OpenSSL::SSL::SSLContext.new
        context.cert = cert
        context.key = key
        server = OpenSSL::SSL::SSLServer.new(server, context)
      end
      thread = Thread.new do
        begin
          client = server.accept
          nil until ["\r\n", nil].include?(client.gets)
          client.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
          client.close
        rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
          # The client closes early when the policy rejects the connection.
        end
      end
      [port, cert, thread]
    end

    def get(port, cert)
      http = Gem::Net::HTTP.new("127.0.0.1", port, nil)
      if cert
        http.use_ssl = true
        http.cert_store = OpenSSL::X509::Store.new
        http.cert_store.add_cert(cert)
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      end
      http.start { http.get("/").body }
    end
  RUBY

  # Needs only certificate inspection, so it installs on every engine.
  CERT_REQUIRED = { "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_required" }.freeze
  CERT_OBSERVE = { "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_observe" }.freeze
  KEY_REQUIRED = { "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required" }.freeze

  def test_vendored_net_http_is_hooked_without_touching_net_http
    out = run_ruby(CERT_REQUIRED, <<~RUBY)
      abort "SKIP" unless vendored?
      Gem::PqTlsPolicy.install!
      p [checked?(Gem::Net::HTTP), pool_patched?, defined?(::Net::HTTP)]
      require "net/http"
      p checked?(::Net::HTTP)
    RUBY

    assert_equal "[true, false, nil]\nfalse\n", out
  end

  def test_vendored_hook_rejects_a_tls_connection_made_directly
    out = run_ruby(CERT_REQUIRED, <<~RUBY)
      abort "SKIP" unless vendored?
      Gem::PqTlsPolicy.install!
      port, cert, thread = serve(true)
      begin
        get(port, cert)
        puts "not rejected"
      rescue Gem::PqTlsPolicy::Violation => e
        puts e.message
      end
      thread.join
    RUBY

    assert_includes out, "certificate signature policy violation"
  end

  def test_vendored_hook_lets_plain_http_through_when_observing
    out = run_ruby(CERT_OBSERVE, <<~RUBY)
      abort "SKIP" unless vendored?
      Gem::PqTlsPolicy.install!
      port, cert, thread = serve(false)
      puts get(port, cert)
      thread.join
    RUBY

    assert_equal "ok\n", out
  end

  def test_trace_only_reports_a_real_tls_connection_and_lets_it_through
    env = { "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1" }
    err = run_ruby(env, <<~RUBY, stream: :err)
      abort "SKIP" unless vendored?
      Gem::PqTlsPolicy.install_if_enabled or abort "not installed"
      port, cert, thread = serve(true)
      abort "request failed" unless get(port, cert) == "ok"
      thread.join
    RUBY

    group = OpenSSL::SSL::SSLSocket.method_defined?(:group) ? 'group="' : "group=unobservable"
    assert_includes err, group
  end

  def test_invalid_policy_aborts_even_with_trace
    env = {
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pqc_only",
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1"
    }
    out = run_ruby(env, <<~RUBY)
      begin
        Gem::PqTlsPolicy.install_if_enabled_for_plugin!
      rescue SystemExit => e
        p e.success?
      end
    RUBY

    assert_equal "false\n", out
  end

  def test_https_pool_is_extended_without_vendored_net_http
    out = run_ruby(CERT_REQUIRED, <<~RUBY)
      had_vendored = !!vendored?
      policy_stub(:vendored_net_http) { nil }
      Gem::PqTlsPolicy.install!
      p [pool_patched?, had_vendored && checked?(Gem::Net::HTTP)]
    RUBY

    assert_equal "[true, false]\n", out
  end

  def test_gem_net_that_is_net_is_not_treated_as_vendored
    out = run_ruby(CERT_REQUIRED, <<~RUBY)
      require "net/http"
      Gem.send(:remove_const, :Net) if defined?(Gem::Net)
      Gem.const_set(:Net, ::Net)
      p Gem::PqTlsPolicy.send(:vendored_net_http)
    RUBY

    assert_equal "nil\n", out
  end

  def test_vendored_runtime_does_not_need_the_https_pool
    out = run_ruby(CERT_REQUIRED, <<~RUBY)
      fake = Class.new { private def connect; end }
      policy_stub(:vendored_net_http) { fake }
      Gem::Request.send(:remove_const, :HTTPSPool)
      p Gem::PqTlsPolicy.validate_runtime!
    RUBY

    assert_equal "true\n", out
  end

  def test_vendored_runtime_without_connect_fails_closed
    out = run_ruby(CERT_REQUIRED, <<~RUBY)
      fake = Class.new
      policy_stub(:vendored_net_http) { fake }
      begin
        Gem::PqTlsPolicy.install!
      rescue Gem::PqTlsPolicy::UnsupportedRuntime => e
        puts e.message
      end
      p Gem::PqTlsPolicy.installed?
    RUBY

    assert_includes out, "Gem::Net::HTTP#connect is unavailable"
    assert_includes out, "false\n"
  end

  def test_unsupported_hint_names_an_openssl_3_5_image
    message = unsupported_message("ruby")

    assert_includes message, "OpenSSL 3.5 or newer, such as ruby:4.1.0-trixie"
  end

  def test_unsupported_hint_on_jruby
    message = unsupported_message("jruby")

    assert_includes message, "JRuby-OpenSSL does not expose the negotiated TLS group"
    refute_includes message, "3.5"
    refute_includes message, "ruby:4"
  end

  def test_late_load_warns_once_when_bundler_is_already_fetching
    require_vendored_net_http
    err = load_plugin(<<~RUBY)
      module Bundler
        VERSION = "2.5.7"
        class Fetcher; end
      end
    RUBY

    assert_equal 1, err.scan("[rubygems:tls] warning:").size, err
    assert_includes err, "may not have been checked"
    assert_includes err, "RUBYOPT=-r#{File.join(LIB, 'rubygems_plugin.rb')}"
  end

  def test_no_late_load_warning_while_fetcher_is_not_loaded
    require_vendored_net_http
    err = load_plugin(<<~RUBY)
      module Bundler
        VERSION = "2.5.7"
        autoload :Fetcher, "/nonexistent/fetcher"
      end
    RUBY

    assert_equal "", err
  end

  def test_no_late_load_warning_without_bundler
    assert_equal "", load_plugin("")
  end

  def test_no_late_load_warning_when_policy_is_disabled
    err = load_plugin(<<~RUBY, {})
      module Bundler
        VERSION = "2.5.7"
        class Fetcher; end
      end
    RUBY

    assert_equal "", err
  end

  def test_old_bundler_warns_that_metadata_is_not_covered
    err = load_plugin(<<~RUBY)
      module Bundler
        VERSION = "2.4.22"
      end
    RUBY

    assert_equal 1, err.scan("Bundler metadata requests are not covered").size, err
  end

  def test_bundler_without_vendored_net_http_warns_that_metadata_is_not_covered
    err = load_plugin(<<~RUBY, CERT_REQUIRED)
      policy_stub(:vendored_net_http) { nil }
      module Bundler
        VERSION = "2.5.7"
      end
    RUBY

    assert_equal 1, err.scan("Bundler metadata requests are not covered").size, err
  end

  private

  # Without it, any loaded Bundler gets the "not covered" warning instead.
  def require_vendored_net_http
    return if run_ruby({}, "p !!vendored?") == "true\n"

    skip_without_vendored_net_http
  end

  # Set where Gem::Net::HTTP is expected, so that losing it cannot pass as a skip.
  def skip_without_vendored_net_http
    flunk "no vendored Gem::Net::HTTP" if ENV["REQUIRE_VENDORED_NET_HTTP"] == "1"

    skip "no vendored Gem::Net::HTTP"
  end

  def unsupported_message(engine)
    run_ruby(KEY_REQUIRED, <<~RUBY)
      if OpenSSL::SSL::SSLSocket.method_defined?(:group)
        OpenSSL::SSL::SSLSocket.send(:undef_method, :group)
      end
      policy_stub(:ruby_engine) { #{engine.inspect} }
      begin
        Gem::PqTlsPolicy.validate_runtime!
      rescue Gem::PqTlsPolicy::UnsupportedRuntime => e
        puts e.message
      end
    RUBY
  end

  # Loads the plugin entrypoint twice after `setup` and returns stderr.
  def load_plugin(setup, env = CERT_OBSERVE)
    script = <<~RUBY
      #{setup}
      require "rubygems_plugin"
      Gem::PqTlsPolicy.install_if_enabled_for_plugin!
    RUBY
    run_ruby(env, script, stream: :err)
  end

  def run_ruby(env, script, stream: :out)
    # Also drop what `bundle exec` sets (RUBYOPT, BUNDLER_SETUP, ...), which
    # would load Bundler into the child.
    clean = ENV.keys.grep(/\A(RUBYGEMS_GEM_SERVER_TLS_|BUNDLE|RUBY(OPT|LIB)\z)/)
      .map { |key| [key, nil] }.to_h

    Tempfile.create("stdout") do |out|
      Tempfile.create("stderr") do |err|
        success = system(clean.merge(env), RbConfig.ruby, "-I", LIB, "-e", PRELUDE + script,
          out: out.path, err: err.path)
        stderr = File.read(err.path)
        skip_without_vendored_net_http if !success && stderr.start_with?("SKIP")
        assert success, stderr
        stream == :out ? File.read(out.path) : stderr
      end
    end
  end
end
