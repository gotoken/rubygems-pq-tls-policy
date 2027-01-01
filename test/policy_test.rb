# frozen_string_literal: true

require_relative "test_helper"

class PolicyTest < Minitest::Test
  include EnvHelper

  class FakeBufferedIO
    attr_reader :io
    attr_reader :closed

    def initialize(io)
      @io = io
      @closed = false
    end

    def close
      @closed = true
    end
  end

  class FakeCert
    attr_reader :signature_algorithm

    def initialize(signature_algorithm)
      @signature_algorithm = signature_algorithm
    end
  end

  FakeContext = Struct.new(:verify_mode, :verify_hostname, :verify_callback)

  # What a connection with certificate and hostname verification reports.
  module Verified
    def context
      @context ||= FakeContext.new(1, true, nil)
    end

    def verify_result
      0
    end
  end

  class FakeSocket
    include Verified

    def initialize(group, peer_cert_chain: nil)
      @group = group
      @peer_cert_chain = peer_cert_chain
    end

    def group
      @group
    end

    def peer_cert
      @peer_cert_chain&.first
    end

    def peer_cert_chain
      @peer_cert_chain
    end

    def ssl_version
      "TLSv1.3"
    end

    def cipher
      ["TLS_AES_256_GCM_SHA384"]
    end
  end

  class FakeHTTP
    attr_reader :connect_calls
    attr_reader :last_socket

    def initialize(socket)
      @socket = @last_socket = FakeBufferedIO.new(socket)
      @connect_calls = 0
    end

    def address
      "localhost"
    end

    def connect
      @connect_calls += 1
      true
    end

    private :connect
  end

  def test_a_missing_openssl_is_reported_as_an_unsupported_runtime
    policy = Gem::PqTlsPolicy
    policy.define_singleton_method(:require) { |name| raise ::LoadError, "cannot load such file -- #{name}" }
    error = assert_raises(Gem::PqTlsPolicy::UnsupportedRuntime) { policy.validate_runtime! }
    assert_match(/OpenSSL is unavailable/, error.message)
  ensure
    policy.singleton_class.send(:remove_method, :require)
  end

  def test_allowed_group_passes
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS" => "X25519MLKEM768"
    ) do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(FakeSocket.new("X25519MLKEM768")))

      assert_equal true, http.send(:connect)
      assert_equal 1, http.connect_calls
    end
  end

  def test_disallowed_group_fails
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS" => "X25519MLKEM768"
    ) do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(FakeSocket.new("X25519")))

      error = assert_raises(Gem::PqTlsPolicy::Violation) do
        http.send(:connect)
      end
      assert_includes error.message, "X25519"
      assert http.last_socket.closed
      assert_nil http.instance_variable_get(:@socket)
    end
  end

  def test_disabled_policy_does_not_check_group
    with_env("RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => nil) do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(FakeSocket.new("X25519")))

      assert_equal true, http.send(:connect)
      assert_equal 1, http.connect_calls
    end
  end

  def test_extend_net_http_connection_is_idempotent
    http = FakeHTTP.new(FakeSocket.new("X25519MLKEM768"))

    assert_same http, Gem::PqTlsPolicy.extend_net_http_connection!(http)
    assert_same http, Gem::PqTlsPolicy.extend_net_http_connection!(http)
    assert http.is_a?(Gem::PqTlsPolicy::PerConnectionCheck)
  end

  def test_cert_signature_required_passes_for_allowed_leaf_signature
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => nil,
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE" => "leaf"
    ) do
      socket = FakeSocket.new("X25519", peer_cert_chain: [FakeCert.new("ML-DSA-44")])
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(socket))

      assert_equal true, http.send(:connect)
      assert_equal 1, http.connect_calls
    end
  end

  def test_cert_signature_required_fails_for_disallowed_leaf_signature
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => nil,
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE" => "leaf"
    ) do
      socket = FakeSocket.new("X25519", peer_cert_chain: [FakeCert.new("sha256WithRSAEncryption")])
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(socket))

      error = assert_raises(Gem::PqTlsPolicy::Violation) do
        http.send(:connect)
      end
      assert_includes error.message, "certificate signature policy violation"
      assert_includes error.message, "sha256WithRSAEncryption"
      assert http.last_socket.closed
      assert_nil http.instance_variable_get(:@socket)
    end
  end

  def test_cert_signature_observe_does_not_fail_closed
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => nil,
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_observe",
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE" => "chain_all"
    ) do
      socket = FakeSocket.new("X25519", peer_cert_chain: [FakeCert.new("sha256WithRSAEncryption")])
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(socket))

      _out, err = capture_io do
        assert_equal true, http.send(:connect)
      end

      assert_equal 1, http.connect_calls
      assert_includes err, "cert_signature_scope=chain_all"
      assert_includes err, "cert_pq=false"
    end
  end

  def test_cert_signature_required_traces_with_cert_signature_trace
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => nil,
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE" => "leaf",
      "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE" => "1"
    ) do
      socket = FakeSocket.new("X25519", peer_cert_chain: [FakeCert.new("ML-DSA-44")])
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(socket))

      _out, err = capture_io do
        assert_equal true, http.send(:connect)
      end

      assert_includes err, "cert_signature_scope=leaf"
      assert_includes err, "cert_pq=true"
    end
  end

  def test_prepended_then_extended_connection_is_checked_once
    base = Class.new(FakeHTTP)
    base.prepend(Gem::PqTlsPolicy::PerConnectionCheck)
    http = base.new(FakeSocket.new("X25519MLKEM768"))
    Gem::PqTlsPolicy.extend_net_http_connection!(http)
    http.extend(Gem::PqTlsPolicy::PerConnectionCheck)

    assert_checked_once_per_connect(http)
  end

  def test_extended_then_prepended_connection_is_checked_once
    # The library never does this, and TruffleRuby's `super` recurses forever
    # when one module is extended first and prepended afterwards.
    skip "TruffleRuby cannot run this module order" if RUBY_ENGINE == "truffleruby"

    base = Class.new(FakeHTTP)
    http = base.new(FakeSocket.new("X25519MLKEM768"))
    http.extend(Gem::PqTlsPolicy::PerConnectionCheck)
    base.prepend(Gem::PqTlsPolicy::PerConnectionCheck)

    assert_checked_once_per_connect(http)
  end

  def assert_checked_once_per_connect(http)
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1"
    ) do
      _out, err = capture_io do
        http.send(:connect)
        http.send(:connect)
      end

      assert_equal 2, err.scan("[rubygems:tls] host=").size
      assert_equal 2, http.connect_calls
    end
  end
  private :assert_checked_once_per_connect

  def test_allowed_group_is_matched_case_insensitively
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS" => "X25519"
    ) do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(FakeSocket.new("x25519")))

      assert_equal true, http.send(:connect)
      refute http.last_socket.closed
    end
  end

  def test_rejection_and_trace_keep_the_observed_spelling
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS" => "x25519mlkem768",
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1"
    ) do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(FakeSocket.new("x25519")))

      error = nil
      _out, err = capture_io do
        error = assert_raises(Gem::PqTlsPolicy::Violation) { http.send(:connect) }
      end

      assert_includes error.message, 'used group="x25519"'
      assert_includes err, 'group="x25519"'
    end
  end

  def test_trace_is_printed_when_warnings_are_off
    verbose = $VERBOSE
    with_env("RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1") do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(FakeSocket.new("x25519")))

      _out, err = capture_io do
        $VERBOSE = nil
        http.send(:connect)
      end

      assert_includes err, 'group="x25519"'
    end
  ensure
    $VERBOSE = verbose
  end

  def test_unknown_group_is_rejected
    with_env(
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required",
      "RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS" => "X25519"
    ) do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(FakeSocket.new(nil)))

      assert_raises(Gem::PqTlsPolicy::Violation) { http.send(:connect) }
    end
  end

  ENV_PREFIX = "RUBYGEMS_GEM_SERVER_TLS_"

  class NoGroupSocket
    include Verified

    def ssl_version
      "TLSv1.3"
    end

    def cipher
      ["TLS_AES_256_GCM_SHA384"]
    end

    def peer_cert_chain
      [FakeCert.new("sha256WithRSAEncryption")]
    end

    def peer_cert
      peer_cert_chain.first
    end
  end

  class BrokenSocket < NoGroupSocket
    def initialize(error = RuntimeError)
      @error = error
    end

    def group
      raise @error, "broken group"
    end
  end

  def test_key_exchange_trace_alone_observes_without_enforcing
    err = observe({ "KEY_EXCHANGE_TRACE" => "1" }, FakeSocket.new("x25519"))

    assert_includes err, 'group="x25519"'
    refute_includes err, "cert_signature"
  end

  def test_certificate_trace_alone_observes_without_enforcing
    socket = FakeSocket.new("x25519", peer_cert_chain: [FakeCert.new("sha256WithRSAEncryption")])
    err = observe({ "CERT_SIGNATURE_TRACE" => "1" }, socket)

    assert_includes err, "cert_pq=false"
    refute_includes err, "group="
  end

  def test_trace_with_the_policy_switched_off_observes
    err = observe({ "KEY_EXCHANGE_POLICY" => "off", "KEY_EXCHANGE_TRACE" => "1" }, FakeSocket.new("x25519"))

    assert_includes err, 'group="x25519"'
  end

  def test_trace_tells_an_unobservable_group_from_no_group
    env = { "KEY_EXCHANGE_TRACE" => "1" }

    assert_includes observe(env, NoGroupSocket.new), "group=unobservable"
    assert_includes observe(env, FakeSocket.new(nil)), "group=nil"
  end

  def test_key_exchange_trace_with_required_certificate_policy
    env = { "KEY_EXCHANGE_TRACE" => "1", "CERT_SIGNATURE_POLICY" => "pq_required" }

    error, err = reject(env, NoGroupSocket.new)

    assert_includes error.message, "certificate signature policy violation"
    assert_includes err, "group=unobservable"
  end

  def test_certificate_trace_with_required_key_exchange_policy
    env = { "KEY_EXCHANGE_POLICY" => "pq_required", "CERT_SIGNATURE_TRACE" => "1" }
    socket = FakeSocket.new("X25519MLKEM768", peer_cert_chain: [FakeCert.new("sha256WithRSAEncryption")])

    assert_includes observe(env, socket), "cert_pq=false"
  end

  def test_observation_failure_does_not_break_the_request
    [RuntimeError, IOError, NotImplementedError].each do |type|
      err = observe({ "KEY_EXCHANGE_TRACE" => "1", "CERT_SIGNATURE_TRACE" => "1" }, BrokenSocket.new(type))

      assert_includes err, "could not be checked: #{type}: broken group"
      # The other observation still happens.
      assert_includes err, "cert_pq=false"
    end
  end

  def test_observation_failure_is_a_violation_under_pq_required
    error, = reject({ "KEY_EXCHANGE_POLICY" => "pq_required" }, BrokenSocket.new(IOError))

    assert_includes error.message, "could not be checked: IOError: broken group"
  end

  def test_group_failure_under_certificate_only_requirement_keeps_the_certificate_check
    env = { "KEY_EXCHANGE_TRACE" => "1", "CERT_SIGNATURE_POLICY" => "pq_required" }

    error, = reject(env, BrokenSocket.new)

    assert_includes error.message, "certificate signature policy violation"
  end

  private

  def tls_env(values)
    %w[KEY_EXCHANGE_POLICY KEY_EXCHANGE_TRACE ALLOWED_GROUPS CERT_SIGNATURE_POLICY CERT_SIGNATURE_SCOPE
       CERT_SIGNATURE_TRACE ALLOWED_CERT_SIGNATURE_ALGORITHMS].map do |name|
      [ENV_PREFIX + name, values[name]]
    end.to_h
  end

  # Connects once, expecting success, and returns stderr.
  def observe(values, socket)
    with_env(tls_env(values)) do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(socket))
      _out, err = capture_io { assert_equal true, http.send(:connect) }
      refute http.last_socket.closed
      err
    end
  end

  def reject(values, socket)
    with_env(tls_env(values)) do
      http = Gem::PqTlsPolicy.extend_net_http_connection!(FakeHTTP.new(socket))
      error = nil
      _out, err = capture_io { error = assert_raises(Gem::PqTlsPolicy::Violation) { http.send(:connect) } }
      assert http.last_socket.closed
      [error, err]
    end
  end
end
