# frozen_string_literal: true

require_relative "helper"
require "bundler"
require "bundler/fetcher"

# Bundler's own metadata pools and Bundler::Fetcher, which builds both clients.
class TestBundlerPools < Minitest::Test
  include PoCHelper

  def pools(policy = nil, **options)
    Bundler::Fetcher::ConnectionPools.new(size: 4, timeout: 5, tls_policy: policy, **options)
  end

  def get(pools, url)
    pools.request(Gem::URI(url)).body
  end

  def test_allow_reject_and_reuse
    s = server(groups: CLASSIC_GROUP)
    relaxed = pools(group_policy(CLASSIC_GROUP, on_unavailable: "report"))
    strict = pools(group_policy)
    2.times { assert_equal "ok", get(relaxed, s.url("/ok")) }
    assert_raises(Gem::TLSPolicy::ViolationError) { get(strict, s.url("/ok")) }
    assert_equal "ok", get(pools, s.url("/ok"))
    sleep 0.1
    # A pool of 4 opens a second connection before it reuses the first.
    assert_equal 4, s.accepts
    assert_equal 3, s.requests.size
    assert_equal 2, relaxed.tls_results.size
    assert_equal ["reject"], strict.tls_results.to_a.map {|r| r["decision"] }
  end

  def test_reconnect_to_a_downgraded_server_is_rejected
    skip_without_pq
    s = server(keep_alive: false, groups: [nil, CLASSIC_GROUP])
    p = pools(group_policy)
    assert_equal "ok", get(p, s.url("/ok"))
    assert_raises(Gem::TLSPolicy::ViolationError) { get(p, s.url("/ok")) }
    sleep 0.1
    assert_equal 1, s.requests.size
  end

  def test_parallel_requests_share_one_results_list
    s = server
    results = Gem::TLSPolicy::Results.new
    p = pools(signature_policy(RSA_SHA256), tls_results: results)
    bodies = 12.times.map { Thread.new { get(p, s.url("/ok")) } }.map(&:value)
    assert_equal ["ok"], bodies.uniq
    assert_equal 12, s.requests.size
    assert_equal s.handshakes.size, results.size
    assert_operator results.size, :<=, 4
  end

  def test_pool_key_includes_the_policy
    p = pools(group_policy)
    p.pool_for(Gem::URI("https://localhost:1/"))
    assert_includes p.instance_variable_get(:@pools).keys.first, group_policy
  end

  def test_fetcher_passes_the_policy_to_both_clients
    s = server(groups: CLASSIC_GROUP)
    results = Gem::TLSPolicy::Results.new
    remote = Bundler::Source::Rubygems::Remote.new(Gem::URI(s.url("/")))
    f = Bundler::Fetcher.new(remote, tls_policy: group_policy, tls_results: results)
    assert_equal group_policy, f.send(:connection).tls_policy
    assert_equal group_policy, f.gem_remote_fetcher.tls_policy

    assert_raises(Gem::TLSPolicy::ViolationError) { f.send(:downloader).fetch(Gem::URI(s.url("/ok"))) }
    assert_raises(Gem::TLSPolicy::ViolationError) { f.gem_remote_fetcher.fetch_path(s.url("/ok")) }
    sleep 0.1
    assert_empty s.requests
    assert_equal 2, results.size
  end

  # A violation is final: Bundler::Retry rescues StandardError, which the
  # error is not, so there is one handshake and no second attempt.
  def test_metadata_fetch_is_not_retried
    s = server(groups: CLASSIC_GROUP)
    results = Gem::TLSPolicy::Results.new
    remote = Bundler::Source::Rubygems::Remote.new(Gem::URI(s.url("/")))
    f = Bundler::Fetcher.new(remote, tls_policy: group_policy, tls_results: results)
    assert_operator Bundler.settings[:retry], :>, 0
    assert_raises(Gem::TLSPolicy::ViolationError) { f.specs_with_retry(["rack"], Object.new) }
    sleep 0.1
    assert_empty s.requests
    assert_equal 1, s.accepts
    assert_equal 1, results.size
  end

  def test_no_policy_adds_nothing_to_a_connection
    s = server
    p = pools
    uri = Gem::URI(s.url("/ok"))
    connection = p.pool_for(uri).checkout
    assert_empty connection.singleton_class.included_modules - Gem::Net::HTTP.included_modules
    assert_nil p.tls_results
  ensure
    connection&.finish
  end
end
