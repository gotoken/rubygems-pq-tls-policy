# frozen_string_literal: true

require_relative "helper"

# What a policy does when the normal verification was weakened. The policy
# never changes verification; it only refuses to vouch for such a peer.
class TestAuthentication < Minitest::Test
  include PoCHelper

  REPORT_ONLY = { on_mismatch: "report", on_unavailable: "report" }.freeze

  def with_verify_mode(mode)
    saved = Gem.configuration.ssl_verify_mode
    Gem.configuration.instance_variable_set(:@ssl_verify_mode, mode)
    yield
  ensure
    Gem.configuration.instance_variable_set(:@ssl_verify_mode, saved)
  end

  def untrusted!
    Gem.configuration.ssl_ca_cert = File.join(CA_DIR, "other.pem").tap {|path| File.write(path, PoCPKI.chain.root.to_pem) }
  end

  # A Gem::Net::HTTP configured by hand, for settings RubyGems has no option for.
  def connection(server, results, policy)
    http = Gem::Net::HTTP.new("localhost", server.port, nil, nil)
    http.use_ssl = true
    http.cert_store = OpenSSL::X509::Store.new.tap {|store| store.add_file(Gem.configuration.ssl_ca_cert) }
    yield http
    Gem::TLSPolicy::Connection.attach(http, policy, results)
    http
  end

  def test_ssl_verify_mode_none_with_a_rule_that_can_reject
    untrusted!
    s = server
    with_verify_mode(OpenSSL::SSL::VERIFY_NONE) do
      # The group matches where it can be observed; the peer is still unverified.
      f = fetcher(group_policy(PoCHelper.pq_available? ? PQ_GROUP : CLASSIC_GROUP, on_unavailable: "report"))
      error = assert_raises(Gem::TLSPolicy::ViolationError) { f.fetch_path(s.url("/ok")) }
      sleep 0.1
      assert_empty s.requests
      assert_equal "unverified", error.result["connection"]["authenticated"]
      assert_equal %w[mismatch reject], check(error.result, "authentication").values_at("status", "action")
      assert_match(/verification is disabled/, error.message)
    end
  end

  def test_ssl_verify_mode_none_with_a_trusted_chain_is_still_unverified
    s = server
    with_verify_mode(OpenSSL::SSL::VERIFY_NONE) do
      f = fetcher(Gem::TLSPolicy.new("version" => 1, "require_authenticated" => true))
      assert_raises(Gem::TLSPolicy::ViolationError) { f.fetch_path(s.url("/ok")) }
      sleep 0.1
      assert_empty s.requests
    end
  end

  def test_report_only_policy_observes_an_unverified_peer
    untrusted!
    s = server
    with_verify_mode(OpenSSL::SSL::VERIFY_NONE) do
      f = fetcher(group_policy(**REPORT_ONLY))
      assert_equal "ok", f.fetch_path(s.url("/ok"))
      result = f.tls_results.to_a.first
      assert_equal "unverified", result["connection"]["authenticated"]
      assert_equal %w[mismatch report], check(result, "authentication").values_at("status", "action")
      assert_equal "allow", result["decision"]
    end
  end

  def test_a_policy_does_not_enable_or_disable_verification
    untrusted!
    s = server
    f = fetcher(Gem::TLSPolicy.new("version" => 1, "require_authenticated" => true))
    capture_io { assert_raises(Gem::RemoteFetcher::FetchError) { f.fetch_path(s.url("/ok")) } }
    assert_empty f.tls_results.to_a, "the handshake failed before the policy"
  end

  def test_verify_callback_that_accepts_everything
    s = server
    results = Gem::TLSPolicy::Results.new
    untrusted!
    http = connection(s, results, Gem::TLSPolicy.new("version" => 1, "require_authenticated" => true)) do |h|
      h.verify_callback = proc { true }
    end
    error = assert_raises(Gem::TLSPolicy::ViolationError) { http.start }
    refute http.started?
    assert_match(/does not verify without the verify callback/, check(error.result, "authentication")["reason"])
    sleep 0.1
    assert_empty s.requests
    assert_equal 1, s.handshakes.size, "the handshake itself succeeded"
  end

  def test_verify_hostname_false
    pki = PoCPKI.chain(san: "DNS:other.example")
    Gem.configuration.ssl_ca_cert = File.join(CA_DIR, "san.pem").tap {|path| File.write(path, pki.root.to_pem) }
    s = PoCTLSServer.new(chain: pki, routes: ROUTES).tap {|x| @servers << x }
    results = Gem::TLSPolicy::Results.new
    http = connection(s, results, group_policy(**REPORT_ONLY)) {|h| h.verify_hostname = false }
    http.start
    http.finish
    assert_equal "unverified", results.to_a.first["connection"]["authenticated"]
    assert_match(/does not name localhost/, check(results.to_a.first, "authentication")["reason"])
  end

  def test_pass_through_verify_callback_of_rubygems_is_verified
    s = server
    f = fetcher(Gem::TLSPolicy.new("version" => 1, "require_authenticated" => true))
    assert_equal "ok", f.fetch_path(s.url("/ok"))
    assert_equal "verified", f.tls_results.to_a.first["connection"]["authenticated"]
  end

  def test_ip_address_host_is_verified
    s = server
    f = fetcher(Gem::TLSPolicy.new("version" => 1, "require_authenticated" => true))
    assert_equal "ok", f.fetch_path("https://127.0.0.1:#{s.port}/ok")
    assert_equal "verified", f.tls_results.to_a.first["connection"]["authenticated"]
  end

  def test_a_rejected_connection_is_closed
    s = server
    results = Gem::TLSPolicy::Results.new
    http = connection(s, results, signature_policy(ML_DSA_44)) {|h| nil }
    assert_raises(Gem::TLSPolicy::ViolationError) { http.start }
    assert http.instance_variable_get(:@socket).closed?
  end
end
