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
end
