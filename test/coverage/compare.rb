# frozen_string_literal: true

# Cross-checks the fixture server's log against the client's trace output.
# Usage: ruby compare.rb SERVER_LOG CLIENT_OUTPUT [options]; see --help.

require "json"
require "optparse"

module CoverageCompare
  TRACE = /\[rubygems:tls\] host=(\S+) version=\S+ cipher=\S+ group=(nil|"[^"]*")/.freeze

  # Every successful server handshake needs exactly one client report with the
  # same host and group, and the reverse. A listener is named after its host. Requests must not reach a forbidden
  # listener or a connection whose group is outside allowed_groups.
  def self.compare(server_log, client_output, forbidden_listeners: [], allowed_groups: [])
    events = server_log.each_line.map { |line| JSON.parse(line) }
    handshakes = events.select { |e| e["event"] == "handshake" && !e["failure"] }
    reports = client_output.scrub.scan(TRACE).map do |host, group|
      { "host" => host, "group" => group == "nil" ? nil : group[1..-2] }
    end

    unmatched = reports.dup
    unreported = handshakes.reject do |handshake|
      host = handshake["sni"] || handshake["listener"]
      index = unmatched.index do |r|
        r["host"].casecmp?(host) && r["group"] && r["group"].casecmp?(handshake["group"].to_s)
      end
      index && unmatched.delete_at(index)
    end

    bad_conns = handshakes.reject { |h| allowed_groups.empty? || allowed_groups.any? { |g| g.casecmp?(h["group"].to_s) } }
      .map { |h| h["conn"] }
    requests = events.select { |e| e["event"] == "request" }
    forbidden = requests.select { |r| forbidden_listeners.include?(r["listener"]) || bad_conns.include?(r["conn"]) }

    {
      "ok" => unreported.empty? && unmatched.empty? && forbidden.empty?,
      "handshakes" => handshakes.size,
      "failed_handshakes" => events.count { |e| e["event"] == "handshake" && e["failure"] },
      "reports" => reports.size,
      "requests" => requests.size,
      "unreported_handshakes" => unreported.map { |h| h.slice("conn", "listener", "sni", "group") },
      "unmatched_reports" => unmatched,
      "forbidden_requests" => forbidden.map { |r| r.slice("conn", "listener", "method", "path") }
    }
  end

  def self.summary(result)
    lines = ["compare: #{result['ok'] ? 'OK' : 'FAIL'} handshakes=#{result['handshakes']} " \
      "reports=#{result['reports']} requests=#{result['requests']} failed_handshakes=#{result['failed_handshakes']}"]
    %w[unreported_handshakes unmatched_reports forbidden_requests].each do |key|
      result[key].each { |item| lines << "  #{key.chomp('s')}: #{item.map { |k, v| "#{k}=#{v}" }.join(' ')}" }
    end
    lines.join("\n")
  end
end

if $PROGRAM_NAME == __FILE__
  options = { forbidden_listeners: [], allowed_groups: [] }
  OptionParser.new do |o|
    o.banner = "usage: compare.rb SERVER_LOG CLIENT_OUTPUT [options]"
    o.on("--expect-no-requests LISTENER") { |v| options[:forbidden_listeners] << v }
    o.on("--allowed-groups LIST", "no requests on connections using other groups") do |v|
      options[:allowed_groups] = v.split(/[,:]/)
    end
  end.parse!
  abort "usage: compare.rb SERVER_LOG CLIENT_OUTPUT [options]" unless ARGV.size == 2

  result = CoverageCompare.compare(File.read(ARGV[0]), File.binread(ARGV[1]).force_encoding("UTF-8"), **options)
  warn CoverageCompare.summary(result)
  puts JSON.generate(result)
  exit(result["ok"] ? 0 : 1)
end
