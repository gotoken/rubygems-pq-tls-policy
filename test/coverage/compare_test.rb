# frozen_string_literal: true

require "json"
require "minitest/autorun"
require_relative "compare"

class CoverageCompareTest < Minitest::Test
  GROUP = "X25519MLKEM768"

  def server_log(*events)
    events.map { |e| "#{JSON.generate(e)}\n" }.join
  end

  def handshake(conn, group: GROUP, host: "gems.test", **extra)
    { "event" => "handshake", "conn" => conn, "listener" => host, "sni" => host, "group" => group }.merge(extra)
  end

  def request(conn, listener: "gems.test")
    { "event" => "request", "conn" => conn, "listener" => listener, "method" => "GET", "path" => "/versions" }
  end

  def report(group: GROUP, host: "gems.test")
    "[rubygems:tls] host=#{host} version=TLSv1.3 cipher=TLS_AES_256_GCM_SHA384 group=#{group.inspect}\n"
  end

  def compare(log, output, **options)
    CoverageCompare.compare(log, output, **options)
  end

  def test_matching_handshakes_and_reports
    result = compare(server_log(handshake(1), handshake(2), request(1)),
      report + report(group: GROUP.downcase), allowed_groups: [GROUP])
    assert result["ok"], result.inspect
  end

  def test_missing_report
    result = compare(server_log(handshake(1), handshake(2)), report)
    refute result["ok"]
    assert_equal [2], result["unreported_handshakes"].map { |h| h["conn"] }
  end

  def test_unreported_handshake_lists_its_requests
    result = compare(server_log(handshake(1), request(1)), "")
    assert_equal [["/versions"]], result["unreported_handshakes"].map { |h| h["paths"] }
  end

  def test_extra_report
    result = compare(server_log(handshake(1)), report + report)
    refute result["ok"]
    assert_equal 1, result["unmatched_reports"].size
  end

  def test_wrong_group_or_host_or_unobserved_group
    [report(group: "X25519"), report(host: "other.test"), report(group: nil)].each do |output|
      result = compare(server_log(handshake(1)), output)
      refute result["ok"], output
      assert_equal 1, result["unreported_handshakes"].size
      assert_equal 1, result["unmatched_reports"].size
    end
  end

  def test_failed_handshakes_need_no_report
    failed = { "event" => "handshake", "conn" => 1, "listener" => "gems.test", "failure" => "SSLError" }
    assert compare(server_log(failed), "")["ok"]
  end

  def test_request_on_forbidden_listener
    result = compare(server_log(handshake(1), request(1)), report, forbidden_listeners: ["gems.test"])
    refute result["ok"]
    assert_equal 1, result["forbidden_requests"].size
  end

  def test_request_on_connection_with_disallowed_group
    log = server_log(handshake(1, group: "X25519"), request(1))
    result = compare(log, report(group: "X25519"), allowed_groups: [GROUP])
    refute result["ok"]
    assert_equal 1, result["forbidden_requests"].size
  end

  def accept(conn, port)
    { "event" => "accept", "conn" => conn, "listener" => "gems.test", "peer_port" => port }
  end

  def ported(port, **options)
    "#{report(**options).chomp} local_port=#{port}\n"
  end

  def two_connections
    server_log(accept(1, 5001), handshake(1), accept(2, 5002), handshake(2))
  end

  def test_local_port_matching
    result = compare(two_connections, ported(5002) + ported(5001))
    assert result["ok"], result.inspect
    assert_equal "local_port", result["matching"]
  end

  def test_one_missing_and_one_duplicate
    by_count = compare(two_connections, report + report)
    assert by_count["ok"]
    assert_equal "counts", by_count["matching"]

    result = compare(two_connections, ported(5002) + ported(5002))
    refute result["ok"]
    assert_equal [1], result["unreported_handshakes"].map { |h| h["conn"] }
    assert_equal [5002], result["unmatched_reports"].map { |r| r["local_port"] }
  end

  def test_reused_port_is_matched_in_order
    log = server_log(accept(1, 5001), handshake(1, group: "X25519"), accept(2, 5001), handshake(2))
    assert compare(log, ported(5001, group: "X25519") + ported(5001))["ok"]
    refute compare(log, ported(5001) + ported(5001))["ok"]
    refute compare(log, ported(5001))["ok"]
  end

  def test_certificate_reports
    line = "[rubygems:tls] host=gems.test cert_signature_scope=leaf " \
      "cert_signature_algorithms=[\"ecdsa-with-SHA256\"] cert_pq=false"
    result = compare(server_log(accept(1, 5001), handshake(1)), "#{line} port=443 local_port=5001\n", kind: :cert)
    assert result["ok"], result.inspect
    refute compare(server_log(handshake(1)), "", kind: :cert)["ok"]
  end
end
