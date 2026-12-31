# frozen_string_literal: true

require_relative "helper"

# Gem::RemoteFetcher against real TLS servers on localhost.
class TestRemoteFetcherTLS < Minitest::Test
  include PoCHelper

  def test_allowed_connection_is_reported_and_reused
    skip_without_pq
    s = server
    f = fetcher(group_policy)
    2.times { assert_equal "ok", f.fetch_path(s.url("/ok")) }
    assert_equal 1, s.handshakes.size
    assert_equal 2, s.requests.size
    assert_equal 1, f.tls_results.size, "one result per handshake, not per request"
    result = f.tls_results.to_a.first
    assert_equal "allow", result["decision"]
    assert_equal({ "key_exchange" => "match" }, statuses(result))
    assert_equal ["localhost", s.port, "TLSv1.3", false], result["connection"].values_at("host", "port", "tls_version", "resumed")
    assert_equal s.handshakes.first[:group], check(result, "key_exchange")["observed"][0], "client and server agree on the group"
    assert_equal "verified", result["connection"]["authenticated"]
    assert_equal %w[match allow this_handshake], check(result, "authentication").values_at("status", "action", "observed_in")
  end

  def test_rejected_connection_carries_no_request_and_is_not_retried
    s = server(groups: CLASSIC_GROUP)
    f = fetcher(group_policy)
    error = assert_raises(Gem::TLSPolicy::ViolationError) { f.fetch_path(s.url("/ok")) }
    sleep 0.1
    assert_empty s.requests
    assert_equal 1, s.accepts
    assert_equal "reject", error.result["decision"]
    assert_same error.result, f.tls_results.to_a.last
    expected = PoCHelper.pq_available? ? "mismatch" : "unavailable"
    assert_equal({ "key_exchange" => expected }, statuses(error.result))
    assert_match(/localhost:#{s.port}/, error.message)

    # The pool is still usable and still checked.
    assert_raises(Gem::TLSPolicy::ViolationError) { f.fetch_path(s.url("/ok")) }
    sleep 0.1
    assert_empty s.requests
    assert_equal 2, f.tls_results.size
  end

  def test_report_only_lets_the_request_through
    s = server(groups: CLASSIC_GROUP)
    f = fetcher(group_policy(on_mismatch: "report", on_unavailable: "report"))
    assert_equal "ok", f.fetch_path(s.url("/ok"))
    assert_equal "report", check(f.tls_results.to_a.first, "key_exchange")["action"]
    assert_equal "allow", f.tls_results.to_a.first["decision"]
  end

  def test_certificate_signature_rule
    s = server
    f = fetcher(signature_policy(ML_DSA_44))
    error = assert_raises(Gem::TLSPolicy::ViolationError) { f.fetch_path(s.url("/ok")) }
    assert_equal [RSA_SHA256], check(error.result, "certificate_signature")["observed"]
    sleep 0.1
    assert_empty s.requests

    ok = fetcher(signature_policy(RSA_SHA256))
    assert_equal "ok", ok.fetch_path(s.url("/ok"))
    assert_equal({ "certificate_signature" => "match" }, statuses(ok.tls_results.to_a.first))
  end

  # The rule is about the issuer's signature on the leaf, not about the
  # leaf's own key and not about the rest of what the peer sent.
  def test_only_the_issuer_signature_on_the_leaf_counts
    skip_without_pq
    { { intermediate_alg: "ML-DSA-44" } => "allow", { leaf_alg: "ML-DSA-44" } => "reject",
      { root_alg: "ML-DSA-44" } => "reject" }.each do |algorithms, decision|
      pki = PoCPKI.chain(**algorithms)
      Gem.configuration.ssl_ca_cert = File.join(CA_DIR, "mldsa.pem").tap {|path| File.write(path, pki.root.to_pem) }
      s = PoCTLSServer.new(chain: pki, routes: ROUTES).tap {|x| @servers << x }
      f = fetcher(signature_policy(ML_DSA_44))
      begin
        f.fetch_path(s.url("/ok"))
      rescue Gem::TLSPolicy::ViolationError
        nil
      end
      assert_equal decision, f.tls_results.to_a.first["decision"], algorithms.inspect
    end
  end

  # Gem::Net::HTTP#request reconnects by itself when the server closed the
  # connection after the previous response.
  def test_every_reconnect_is_checked
    skip_without_pq
    s = server(keep_alive: false)
    f = fetcher(group_policy)
    3.times { assert_equal "ok", f.fetch_path(s.url("/ok")) }
    assert_equal 3, s.handshakes.size
    assert_equal 3, f.tls_results.size
  end

  def test_reconnect_to_a_downgraded_server_is_rejected
    skip_without_pq
    s = server(keep_alive: false, groups: [nil, CLASSIC_GROUP])
    f = fetcher(group_policy)
    assert_equal "ok", f.fetch_path(s.url("/ok"))
    assert_raises(Gem::TLSPolicy::ViolationError) { f.fetch_path(s.url("/ok")) }
    sleep 0.1
    assert_equal 1, s.requests.size, "the second handshake carried no request"
    assert_equal %w[allow reject], f.tls_results.to_a.map {|r| r["decision"] }
  end

  # Gem::Request#reset: finish and start on the same connection object.
  def test_reset_path_is_checked
    skip_without_pq
    s = server(groups: [nil, CLASSIC_GROUP])
    f = fetcher(group_policy)
    uri = Gem::URI(s.url("/ok"))
    pool = f.send(:pools_for, Gem::Request.proxy_uri(:no_proxy)).pool_for(uri)
    request = Gem::Request.new(uri, Gem::Net::HTTP::Get, nil, pool)
    connection = request.connection_for(uri)
    assert_raises(Gem::TLSPolicy::ViolationError) { request.reset(connection) }
    sleep 0.1
    assert_empty s.requests
    assert_equal %w[allow reject], f.tls_results.to_a.map {|r| r["decision"] }
  end

  def test_resumed_sessions_are_checked
    skip_without_pq
    { nil => "TLSv1.3", :TLS1_2 => "TLSv1.2" }.each do |max, version|
      s = server(keep_alive: false, max_version: max)
      policy = Gem::TLSPolicy.new("version" => 1,
        "key_exchange" => { "allowed_groups" => [PQ_GROUP, CLASSIC_GROUP], "on_mismatch" => "reject", "on_unavailable" => "reject" },
        "certificate_signature" => { "allowed_algorithms" => [RSA_SHA256], "on_mismatch" => "reject", "on_unavailable" => "reject" })
      f = fetcher(policy)
      2.times { assert_equal "ok", f.fetch_path(s.url("/ok")) }
      first, second = f.tls_results.to_a
      assert_equal [version, false], first["connection"].values_at("tls_version", "resumed")
      assert_equal [version, true], second["connection"].values_at("tls_version", "resumed")
      assert_equal true, s.handshakes.last[:resumed]
      strip = ->(r) { r["checks"].map {|c| c.except("observed_in") } }
      assert_equal strip[first], strip[second], "group, certificate and verification are still reported on resumption"
      assert_equal "verified", second["connection"]["authenticated"]
      assert_equal %w[this_handshake] * 3, first["checks"].map {|c| c["observed_in"] }
      group_from = version == "TLSv1.3" ? "this_handshake" : "original_handshake"
      assert_equal ["original_handshake", group_from, "original_handshake"], second["checks"].map {|c| c["observed_in"] }
    end
  end

  def test_two_callers_with_different_policies
    s = server(groups: CLASSIC_GROUP)
    strict = fetcher(group_policy)
    relaxed = fetcher(group_policy(CLASSIC_GROUP, on_unavailable: "report"))
    plain = fetcher

    assert_equal "ok", relaxed.fetch_path(s.url("/ok"))
    assert_equal "ok", plain.fetch_path(s.url("/ok"))
    # Open, idle connections to the same host exist now in the other pools.
    assert_raises(Gem::TLSPolicy::ViolationError) { strict.fetch_path(s.url("/ok")) }
    assert_equal "ok", relaxed.fetch_path(s.url("/ok"))
    sleep 0.1
    assert_equal 3, s.accepts
    assert_equal 3, s.requests.size
    assert_equal ["allow"], relaxed.tls_results.to_a.map {|r| r["decision"] }
    assert_equal ["reject"], strict.tls_results.to_a.map {|r| r["decision"] }
    assert_nil plain.tls_results
  end

  def test_pool_key_includes_the_policy
    uri = Gem::URI("https://localhost:1/")
    key_of = lambda do |policy|
      pools = Gem::Request::ConnectionPools.new(nil, [], 1, tls_policy: policy)
      pools.pool_for(uri)
      pools.instance_variable_get(:@pools).keys.first
    end
    refute_equal key_of.call(group_policy), key_of.call(group_policy("other"))
    refute_equal key_of.call(group_policy), key_of.call(nil)
    assert_equal key_of.call(group_policy), key_of.call(group_policy)
  end

  def test_redirect_to_another_host_is_checked
    skip_without_pq
    target = server(groups: CLASSIC_GROUP)
    first = PoCTLSServer.new(chain: PKI, routes: {
      "/go" => [302, { "Location" => "https://127.0.0.1:#{target.port}/ok" }, ""],
    }).tap {|x| @servers << x }
    f = fetcher(group_policy)
    error = assert_raises(Gem::TLSPolicy::ViolationError) { f.fetch_path(first.url("/go")) }
    sleep 0.1
    assert_equal ["127.0.0.1", target.port], error.result["connection"].values_at("host", "port")
    assert_equal 1, first.requests.size
    assert_empty target.requests
    assert_equal %w[allow reject], f.tls_results.to_a.map {|r| r["decision"] }
  end

  def test_connect_proxy
    saved = ENV.to_h.slice("no_proxy", "NO_PROXY")
    saved.each_key {|k| ENV.delete(k) }
    proxy = PoCConnectProxy.new
    s = server(groups: CLASSIC_GROUP)
    f = fetcher(group_policy, proxy: "http://127.0.0.1:#{proxy.port}")
    error = assert_raises(Gem::TLSPolicy::ViolationError) { f.fetch_path(s.url("/ok")) }
    sleep 0.1
    assert_equal ["localhost:#{s.port}"], proxy.connects
    assert_equal ["localhost", s.port], error.result["connection"].values_at("host", "port")
    assert_empty s.requests

    ok = fetcher(group_policy(on_mismatch: "report", on_unavailable: "report"), proxy: "http://127.0.0.1:#{proxy.port}")
    assert_equal "ok", ok.fetch_path(s.url("/ok"))
    assert_equal s.handshakes.last[:group].to_s.downcase, check(ok.tls_results.to_a.first, "key_exchange")["observed"][0].to_s.downcase if PoCHelper.pq_available?
  ensure
    ENV.update(saved)
    proxy&.close
  end

  # A policy never turns a failed baseline check into success, and it is
  # not consulted for a handshake that failed verification.
  def test_verification_failure_is_not_masked
    Gem.configuration.ssl_ca_cert = File.join(CA_DIR, "other.pem").tap {|path| File.write(path, PoCPKI.chain.root.to_pem) }
    s = server
    errors = [fetcher, fetcher(group_policy(on_mismatch: "report", on_unavailable: "report"))].map do |f|
      _out, err = capture_io do
        Gem::DefaultUserInteraction.use_ui(Gem::StreamUI.new($stdin, $stdout, $stderr, false)) do
          e = assert_raises(Gem::RemoteFetcher::FetchError) { f.fetch_path(s.url("/ok")) }
          assert_match(/certificate verify failed/, e.message)
          assert_empty f.tls_results.to_a if f.tls_results
        end
      end
      err
    end
    assert_equal errors[0], errors[1], "same diagnostics with and without a policy"
    assert_empty s.requests
  end

  def test_host_name_mismatch_is_not_masked
    pki = PoCPKI.chain(san: "DNS:other.example")
    Gem.configuration.ssl_ca_cert = File.join(CA_DIR, "san.pem").tap {|path| File.write(path, pki.root.to_pem) }
    s = PoCTLSServer.new(chain: pki, routes: ROUTES).tap {|x| @servers << x }
    f = fetcher(group_policy(on_mismatch: "report", on_unavailable: "report"))
    e = assert_raises(Gem::RemoteFetcher::FetchError) { capture_io { f.fetch_path(s.url("/ok")) } }
    assert_match(/certificate verify failed.*hostname mismatch|does not match the server certificate/i, e.message)
    assert_empty f.tls_results.to_a
    assert_empty s.requests
  end

  def test_plain_http_is_out_of_scope
    http = TCPServer.new("127.0.0.1", 0)
    thread = Thread.new do
      c = http.accept
      nil while (line = c.gets) && line != "\r\n"
      c.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
      c.close
    end
    f = fetcher(group_policy)
    assert_equal "ok", f.fetch_path("http://127.0.0.1:#{http.addr[1]}/ok")
    assert_empty f.tls_results.to_a
  ensure
    thread&.kill
    http&.close
  end

  def test_results_from_threads
    s = server
    results = Gem::TLSPolicy::Results.new
    policy = signature_policy(RSA_SHA256)
    threads = 8.times.map do
      Thread.new { fetcher(policy, tls_results: results).fetch_path(s.url("/ok")) }
    end
    assert_equal ["ok"], threads.map(&:value).uniq
    assert_equal 8, results.size
    assert_equal 8, s.handshakes.size
  end
end
