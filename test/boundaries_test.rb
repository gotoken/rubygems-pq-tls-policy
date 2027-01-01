# frozen_string_literal: true

require_relative "test_helper"

# Loads Gem::Net::HTTP where RubyGems has it, as before any real connection.
require "rubygems/request"

# Plain HTTP, authentication, chain scopes and combined policies, on stand-in
# connection objects. Real connections are in test/enforcement_test.rb.
class BoundariesTest < Minitest::Test
  include EnvHelper

  PREFIX = "RUBYGEMS_GEM_SERVER_TLS_"
  Context = Struct.new(:verify_mode, :verify_hostname, :verify_callback)
  Cert = Struct.new(:signature_algorithm)
  BufferedIO = Struct.new(:io) do
    def close; end
  end

  class Socket
    attr_reader :context, :verify_result, :peer_cert, :peer_cert_chain, :group

    def initialize(group: "X25519MLKEM768", leaf: "ML-DSA-44", sent: nil, verify_mode: 1, verify_hostname: true,
      verify_callback: nil, verify_result: 0)
      @group = group
      @peer_cert = Cert.new(leaf)
      @peer_cert_chain = sent ? sent.map { |name| Cert.new(name) } : [@peer_cert]
      @context = Context.new(verify_mode, verify_hostname, verify_callback)
      @verify_result = verify_result
    end

    def ssl_version
      "TLSv1.3"
    end

    def cipher
      ["TLS_AES_256_GCM_SHA384"]
    end
  end

  class HTTP
    attr_reader :connects
    attr_accessor :verify_hostname

    def initialize(socket, tls: true, address: "gems.test")
      @pending = socket
      @tls = tls
      @address = address
      @connects = 0
    end

    attr_reader :address

    def use_ssl?
      @tls
    end

    def connect
      @connects += 1
      @socket = BufferedIO.new(@pending)
    end
    private :connect
  end

  BOTH_REQUIRED = { "KEY_EXCHANGE_POLICY" => "pq_required", "CERT_SIGNATURE_POLICY" => "pq_required" }.freeze
  BOTH_TRACED = { "KEY_EXCHANGE_TRACE" => "1", "CERT_SIGNATURE_TRACE" => "1" }.freeze

  # As in a process started with ENV: permissions are read only then.
  def started_with(env)
    @start_env ||= Gem::PqTlsPolicy::START_ENV
    Gem::PqTlsPolicy.send(:remove_const, :START_ENV)
    Gem::PqTlsPolicy.const_set(:START_ENV, env)
  end

  def teardown
    started_with(@start_env) if @start_env
    super
  end

  # Returns [error or nil, stderr, http].
  def connect(values, socket = Socket.new, **options)
    env = %w[KEY_EXCHANGE_POLICY KEY_EXCHANGE_TRACE ALLOWED_GROUPS CERT_SIGNATURE_POLICY CERT_SIGNATURE_SCOPE
             CERT_SIGNATURE_TRACE ALLOWED_CERT_SIGNATURE_ALGORITHMS ALLOW_UNTESTED_BUNDLER
             ALLOW_UNTESTED_RUBYGEMS]
      .to_h { |name| [PREFIX + name, values[name]] }
    with_env(env) do
      started_with(ENV.to_h)
      http = Gem::PqTlsPolicy.extend_net_http_connection!(HTTP.new(socket, **options))
      yield http if block_given?
      error = nil
      _out, err = capture_io do
        http.send(:connect)
      rescue Gem::PqTlsPolicy::Error => e
        error = e
      end
      [error, err, http]
    end
  end

  # --- plain HTTP

  def test_plain_http_is_refused_before_connecting_under_either_required_policy
    [{ "KEY_EXCHANGE_POLICY" => "pq_required" }, { "CERT_SIGNATURE_POLICY" => "pq_required" }].each do |values|
      error, _err, http = connect(values, tls: false, address: "plain.test")

      assert_instance_of Gem::PqTlsPolicy::Violation, error
      assert_includes error.message, 'host="plain.test" would be contacted without TLS'
      assert_equal 0, http.connects, "the connection must not be opened"
    end
  end

  def test_plain_http_is_reported_once_per_host_when_observing
    [{ "KEY_EXCHANGE_TRACE" => "1" }, { "CERT_SIGNATURE_POLICY" => "pq_observe" }].each_with_index do |values, i|
      host = "observed#{i}.test"
      first = connect(values, tls: false, address: host)
      second = connect(values, tls: false, address: host)
      other = connect(values, tls: false, address: "other#{i}.test")

      assert_nil first[0]
      assert_equal 1, first[2].connects
      assert_equal 1, first[1].scan("host=#{host} is not TLS").size
      assert_empty second[1]
      assert_includes other[1], "host=other#{i}.test is not TLS"
    end
  end

  def test_plain_http_is_untouched_without_a_policy
    error, err, http = connect({}, tls: false)

    assert_nil error
    assert_empty err
    assert_equal 1, http.connects
  end

  def test_plain_http_message_names_only_the_host
    error, = connect({ "KEY_EXCHANGE_POLICY" => "pq_required" }, tls: false, address: "plain.test") do |http|
      def http.port; 8080; end
      def http.proxy_user; "user"; end
      def http.proxy_pass; "secret"; end
    end

    refute_match(/8080|user|secret/, error.message)
  end

  # --- authentication

  def test_authenticated_connection_is_traced_as_such
    _error, err, = connect(BOTH_TRACED)

    assert_equal 2, err.scan(" authenticated=true").size
  end

  def test_rubygems_own_verify_callback_counts_as_verification
    callback = proc { |ok, _context| ok }
    def callback.source_location
      ["/usr/lib/ruby/4.1.0/rubygems/request.rb", 80]
    end
    error, err, = connect(BOTH_REQUIRED.merge(BOTH_TRACED), Socket.new(verify_callback: callback))

    assert_nil error
    assert_equal 2, err.scan(" authenticated=true").size
  end

  UNAUTHENTICATED = {
    "certificate verification is switched off" => { verify_mode: 0 },
    "certificate verification is switched off " => { verify_mode: nil },
    "certificate verification failed, verify_result=18" => { verify_result: 18 }
  }.freeze

  def test_unauthenticated_connection_is_a_violation_under_either_required_policy
    UNAUTHENTICATED.each do |reason, options|
      [{ "KEY_EXCHANGE_POLICY" => "pq_required" }, { "CERT_SIGNATURE_POLICY" => "pq_required" }].each do |values|
        error, = connect(values, Socket.new(**options))

        assert_instance_of Gem::PqTlsPolicy::Violation, error, reason
        assert_includes error.message, "TLS authentication policy violation"
        assert_includes error.message, "authenticated=false: #{reason.strip}"
        refute_includes error.message, "key exchange policy violation", "a compliant group is not reported as a failure"
      end
    end
  end

  def test_hostname_verification_switched_off_is_unauthenticated
    error, = connect({ "KEY_EXCHANGE_POLICY" => "pq_required" }) { |http| http.verify_hostname = false }

    assert_includes error.message, "authenticated=false: hostname verification is switched off"
  end

  # net-http clears the context's flag for an IP address and still verifies.
  def test_context_flag_alone_does_not_mean_hostname_verification_is_off
    error, err, = connect({ "KEY_EXCHANGE_POLICY" => "pq_required", "KEY_EXCHANGE_TRACE" => "1" },
      Socket.new(verify_hostname: false), address: "127.0.0.1")

    assert_nil error
    assert_includes err, " authenticated=true"
  end

  def test_foreign_verify_callback_is_unknown_and_rejected_when_required
    error, err, = connect({ "KEY_EXCHANGE_POLICY" => "pq_required", "KEY_EXCHANGE_TRACE" => "1" },
      Socket.new(verify_callback: proc { true }))

    assert_includes err, " authenticated=unknown"
    assert_includes error.message, "authenticated=unknown: a verify_callback that is not RubyGems' own"
  end

  def test_unavailable_verification_state_is_unknown
    socket = Socket.new
    def socket.verify_result
      raise NotImplementedError
    end
    error, err, = connect({ "CERT_SIGNATURE_POLICY" => "pq_required", "CERT_SIGNATURE_TRACE" => "1" }, socket)

    assert_includes err, " authenticated=unknown"
    assert_includes error.message, "the verification state is not available: NotImplementedError"
  end

  def test_observation_continues_and_never_claims_authentication
    UNAUTHENTICATED.each_value do |options|
      error, err, http = connect(BOTH_TRACED, Socket.new(**options))

      assert_nil error
      assert_equal 1, http.connects
      assert_equal 2, err.scan(" authenticated=false").size
      refute_includes err, "authenticated=true"
    end
  end

  # --- chain scopes

  def test_required_policy_with_a_chain_scope_is_an_invalid_configuration
    %w[chain_any chain_all].each do |scope|
      error, _err, http = connect({ "CERT_SIGNATURE_POLICY" => "pq_required", "CERT_SIGNATURE_SCOPE" => scope })

      assert_instance_of Gem::PqTlsPolicy::InvalidConfiguration, error
      assert_includes error.message, "not the chain that was verified"
      assert_includes error.message, "Use the leaf scope"
      assert_equal 0, http.connects
    end
  end

  def test_chain_scopes_observe_and_say_the_set_was_sent_by_the_peer
    sent = %w[ML-DSA-44 sha256WithRSAEncryption]
    { "chain_any" => true, "chain_all" => false }.each do |scope, verdict|
      error, err, = connect({ "CERT_SIGNATURE_POLICY" => "pq_observe", "CERT_SIGNATURE_SCOPE" => scope },
        Socket.new(sent: sent))

      assert_nil error
      assert_includes err, "cert_signature_scope=#{scope} cert_signature_algorithms=#{sent.inspect} " \
        "cert_pq=#{verdict} cert_signature_source=peer_sent"
    end
  end

  def test_leaf_scope_judges_the_peer_certificate_not_the_first_sent_one
    socket = Socket.new(leaf: "sha256WithRSAEncryption", sent: %w[ML-DSA-44 ML-DSA-44])
    error, err, = connect({ "CERT_SIGNATURE_POLICY" => "pq_required", "CERT_SIGNATURE_TRACE" => "1" }, socket)

    assert_includes error.message, "scope=leaf observed=sha256WithRSAEncryption"
    assert_includes err, 'cert_signature_algorithms=["sha256WithRSAEncryption"] cert_pq=false ' \
      "cert_signature_source=peer_cert"
  end

  # --- combined policies

  def test_both_failed_checks_are_traced_and_named_in_one_violation
    socket = Socket.new(group: "x25519", leaf: "sha256WithRSAEncryption")
    error, err, = connect(BOTH_REQUIRED.merge(BOTH_TRACED), socket)

    assert_includes err, 'group="x25519"'
    assert_includes err, "cert_pq=false"
    assert_includes error.message, "failed 2 checks"
    assert_includes error.message, '[1] RubyGems gem-server TLS key exchange policy violation: host="gems.test" used group="x25519"'
    assert_includes error.message, "[2] RubyGems gem-server TLS certificate signature policy violation"
  end

  def test_one_failed_check_keeps_its_own_message_and_both_traces
    key_exchange, err1, = connect(BOTH_REQUIRED.merge(BOTH_TRACED), Socket.new(group: "x25519"))
    certificate, err2, = connect(BOTH_REQUIRED.merge(BOTH_TRACED), Socket.new(leaf: "sha256WithRSAEncryption"))

    assert key_exchange.message.start_with?("RubyGems gem-server TLS key exchange policy violation")
    assert certificate.message.start_with?("RubyGems gem-server TLS certificate signature policy violation")
    [err1, err2].each do |err|
      assert_includes err, "group="
      assert_includes err, "cert_pq="
    end
  end

  def test_unauthenticated_and_both_checks_failing_are_all_named
    socket = Socket.new(group: "x25519", leaf: "sha256WithRSAEncryption", verify_mode: 0)
    error, err, = connect(BOTH_REQUIRED.merge(BOTH_TRACED), socket)

    assert_includes error.message, "failed 3 checks"
    assert_includes error.message, "[1] RubyGems gem-server TLS authentication policy violation"
    assert_equal 2, err.scan(" authenticated=false").size
  end

  def test_failed_observation_in_one_check_does_not_hide_the_other
    broken_group = Socket.new(leaf: "sha256WithRSAEncryption")
    def broken_group.group
      raise IOError, "no group"
    end
    broken_cert = Socket.new(group: "x25519")
    def broken_cert.peer_cert
      raise IOError, "no certificate"
    end

    first, err1, = connect(BOTH_REQUIRED.merge(BOTH_TRACED), broken_group)
    second, err2, = connect(BOTH_REQUIRED.merge(BOTH_TRACED), broken_cert)

    assert_includes first.message, "[1] RubyGems gem-server TLS policy violation: host=\"gems.test\" could not be checked: IOError: no group"
    assert_includes first.message, "[2] RubyGems gem-server TLS certificate signature policy violation"
    assert_includes err1, "cert_pq=false"
    assert_includes second.message, "[1] RubyGems gem-server TLS key exchange policy violation"
    assert_includes second.message, "could not be checked: IOError: no certificate"
    assert_includes err2, 'group="x25519"'
  end

  def test_unobservable_group_under_a_required_certificate_policy_still_checks_the_certificate
    socket = Socket.new(leaf: "sha256WithRSAEncryption")
    socket.singleton_class.send(:undef_method, :group)
    values = { "KEY_EXCHANGE_TRACE" => "1", "CERT_SIGNATURE_POLICY" => "pq_required" }
    error, err, = connect(values, socket)

    assert_includes err, "group=unobservable"
    assert error.message.start_with?("RubyGems gem-server TLS certificate signature policy violation")
  end

  # --- Bundler newer than tested, seen by the hook

  def with_bundler(version)
    Object.const_set(:Bundler, Module.new)
    ::Bundler.const_set(:VERSION, version)
    yield
  ensure
    Object.send(:remove_const, :Bundler)
  end

  def test_newer_bundler_is_refused_before_connecting_when_required
    skip "Bundler is loaded" if defined?(::Bundler)

    with_bundler("99.0.1") do
      error, _err, http = connect({ "KEY_EXCHANGE_POLICY" => "pq_required" })

      assert_instance_of Gem::PqTlsPolicy::UnsupportedRuntime, error
      assert_includes error.message, "Bundler 99.0.1 is not tested with this policy"
      assert_includes error.message, "RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER=99.0.1"
      assert_equal 0, http.connects
    end
  end

  def test_newer_bundler_runs_with_one_warning_when_the_exact_version_is_allowed
    skip "Bundler is loaded" if defined?(::Bundler)

    with_probe(nil) { assert_allowed_bundler_warns_once }
  end

  def assert_allowed_bundler_warns_once
    with_bundler("99.0.2") do
      values = { "KEY_EXCHANGE_POLICY" => "pq_required", "ALLOW_UNTESTED_BUNDLER" => "99.0.2" }
      first = connect(values)
      second = connect(values)
      wrong = connect(values.merge("ALLOW_UNTESTED_BUNDLER" => "99.0"))

      assert_nil first[0]
      assert_includes first[1], "some requests may not be checked"
      assert_includes first[1], "may already have gone unchecked"
      assert_empty second[1]
      assert_instance_of Gem::PqTlsPolicy::UnsupportedRuntime, wrong[0]
    end
  end

  def test_newer_bundler_is_reported_once_when_observing
    skip "Bundler is loaded" if defined?(::Bundler)

    with_bundler("99.0.3") do
      first = connect({ "KEY_EXCHANGE_TRACE" => "1" })
      second = connect({ "KEY_EXCHANGE_TRACE" => "1" })

      assert_nil first[0]
      assert_equal 1, first[1].scan("Bundler 99.0.3 is not tested with this policy").size
      refute_includes second[1], "not tested"
    end
  end

  def test_tested_bundler_is_silent
    skip "Bundler is loaded" if defined?(::Bundler)

    with_bundler("4.1.4") do
      error, err, = connect({ "KEY_EXCHANGE_POLICY" => "pq_required" })

      assert_nil error
      assert_empty err
    end
  end

  # --- the probe and the versions the hook judges

  def with_probe(result)
    probe = Gem::PqTlsPolicy::RuntimeProbe
    original = probe.method(:problem)
    replace_problem(probe) { |*| result.respond_to?(:call) ? result.call : result }
    yield
  ensure
    replace_problem(probe, &original)
  end

  def replace_problem(probe, &body)
    verbose, $VERBOSE = $VERBOSE, nil
    probe.define_singleton_method(:problem, &body)
  ensure
    $VERBOSE = verbose
  end

  def with_rubygems(version)
    original = Gem::VERSION
    Gem.send(:remove_const, :VERSION)
    Gem.const_set(:VERSION, version)
    yield
  ensure
    Gem.send(:remove_const, :VERSION)
    Gem.const_set(:VERSION, original)
  end

  REQUIRED = { "KEY_EXCHANGE_POLICY" => "pq_required" }.freeze

  def test_an_old_bundler_is_refused_by_the_hook_and_cannot_be_allowed
    skip "Bundler is loaded" if defined?(::Bundler)
    skip "this RubyGems has no Gem::Net::HTTP" unless defined?(Gem::Net::HTTP)

    with_bundler("2.5.6") do
      error, _err, http = connect(REQUIRED.merge("ALLOW_UNTESTED_BUNDLER" => "2.5.6"))

      assert_includes error.message, "Bundler 2.5.6 is incompatible with this policy"
      assert_equal 0, http.connects
      assert_empty connect({ "KEY_EXCHANGE_TRACE" => "1" })[1].lines.grep(/incompatible/)
    end
  end

  def test_a_newer_rubygems_patch_is_refused_before_connecting_when_the_probe_fails
    skip "this RubyGems has no Gem::Net::HTTP" unless defined?(Gem::Net::HTTP)

    with_probe("is incompatible with this policy: rubygems_fetch does not reach") do
      with_rubygems("4.1.5") do
        error, _err, http = connect(REQUIRED.merge("ALLOW_UNTESTED_RUBYGEMS" => "4.1.5"))

        assert_instance_of Gem::PqTlsPolicy::UnsupportedRuntime, error
        assert_includes error.message, "RubyGems 4.1.5 is incompatible with this policy"
        assert_includes error.message, "gem install --local FILE"
        assert_equal 0, http.connects
      end
    end
  end

  def test_permission_for_another_rubygems_version_does_not_apply
    skip "this RubyGems has no Gem::Net::HTTP" unless defined?(Gem::Net::HTTP)

    with_rubygems("4.2.0") do
      with_probe(-> { flunk "probed" }) do
        error, = connect(REQUIRED.merge("ALLOW_UNTESTED_RUBYGEMS" => "4.2.1"))

        assert_includes error.message, "RubyGems 4.2.0 is not tested with this policy"
      end
    end
  end

  def test_observing_never_probes
    skip "this RubyGems has no Gem::Net::HTTP" unless defined?(Gem::Net::HTTP)

    with_probe(-> { flunk "probed" }) do
      with_rubygems("4.1.6") do
        error, err, = connect({ "KEY_EXCHANGE_TRACE" => "1" })

        assert_nil error
        assert_includes err, "RubyGems 4.1.6 is not tested with this policy"
      end
    end
  end
end
