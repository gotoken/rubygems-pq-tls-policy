# frozen_string_literal: true

# Cross-checks the fixture server's log against the client's trace output.
# Usage: ruby compare.rb SERVER_LOG CLIENT_OUTPUT [options]; see --help.

require "json"
require "optparse"

module CoverageCompare
  # Further "key=value" fields may follow on a line; local_port is used.
  TRACE = /\[rubygems:tls\] host=(\S+) version=\S+ cipher=\S+ group=(nil|"[^"]*")((?: \w+=[^\s\[]+)*)/.freeze
  CERT_TRACE = /\[rubygems:tls\] host=(\S+) cert_signature_scope=\S+ cert_signature_algorithms=(\[[^\]]*\]) cert_pq=(true|false)((?: \w+=[^\s\[]+)*)/.freeze

  # Every successful server handshake needs exactly one client report for the
  # same host and, for kind :group, the same group, and the reverse. A listener
  # is named after its host. Reports with local_port are matched to the accept
  # with that peer port, in log order when a port is reused; reports without it
  # are matched by counts. Requests must not reach a forbidden listener or a
  # connection whose group is outside allowed_groups.
  # Handshakes on unrelated listeners need no report; a report naming one of
  # them is unmatched.
  def self.compare(server_log, client_output, kind: :group, forbidden_listeners: [], allowed_groups: [],
    unrelated_listeners: [])
    events = server_log.each_line.map { |line| JSON.parse(line) }
    events.reject! { |e| unrelated_listeners.include?(e["listener"]) }
    ports = events.select { |e| e["event"] == "accept" }.to_h { |e| [e["conn"], e["peer_port"]] }
    handshakes = events.select { |e| e["event"] == "handshake" && !e["failure"] }
    reports = parse(client_output, kind)
    with_port, without_port = reports.partition { |r| r["local_port"] }

    unreported = handshakes.dup
    unmatched = (with_port + without_port).reject do |report|
      index = unreported.index do |h|
        report["host"].casecmp?(h["sni"] || h["listener"]) &&
          (!report["local_port"] || report["local_port"] == ports[h["conn"]]) &&
          (kind == :cert || report["group"]&.casecmp?(h["group"].to_s))
      end
      index && unreported.delete_at(index)
    end

    bad_conns = handshakes.reject { |h| allowed_groups.empty? || allowed_groups.any? { |g| g.casecmp?(h["group"].to_s) } }
      .map { |h| h["conn"] }
    requests = events.select { |e| e["event"] == "request" }
    forbidden = requests.select { |r| forbidden_listeners.include?(r["listener"]) || bad_conns.include?(r["conn"]) }

    {
      "ok" => unreported.empty? && unmatched.empty? && forbidden.empty?,
      "matching" => matching(with_port, without_port),
      "handshakes" => handshakes.size,
      "failed_handshakes" => events.count { |e| e["event"] == "handshake" && e["failure"] },
      "reports" => reports.size,
      "requests" => requests.size,
      "requests_per_handshake" => handshakes.map { |h| requests.count { |r| r["conn"] == h["conn"] } },
      "unreported_handshakes" => unreported.map do |h|
        h.slice("conn", "listener", "sni", "group").merge("peer_port" => ports[h["conn"]],
          "paths" => requests.filter_map { |r| r["path"] if r["conn"] == h["conn"] })
      end,
      "unmatched_reports" => unmatched,
      "forbidden_requests" => forbidden.map { |r| r.slice("conn", "listener", "method", "path") }
    }
  end

  def self.parse(output, kind)
    output.scrub.scan(kind == :cert ? CERT_TRACE : TRACE).map do |match|
      report = { "host" => match.first }
      if kind == :cert
        report.merge!("algorithms" => match[1], "cert_pq" => match[2] == "true")
      else
        report["group"] = match[1] == "nil" ? nil : match[1][1..-2]
      end
      port = match.last.to_s[/ local_port=(\d+)/, 1]
      report["local_port"] = port.to_i if port
      report
    end
  end

  def self.matching(with_port, without_port)
    return "counts" if with_port.empty?

    without_port.empty? ? "local_port" : "mixed"
  end

  def self.summary(result)
    lines = ["compare: #{result['ok'] ? 'OK' : 'FAIL'} matching=#{result['matching']} " \
      "handshakes=#{result['handshakes']} reports=#{result['reports']} requests=#{result['requests']} " \
      "failed_handshakes=#{result['failed_handshakes']}"]
    %w[unreported_handshakes unmatched_reports forbidden_requests].each do |key|
      result[key].each { |item| lines << "  #{key.chomp('s')}: #{item.map { |k, v| "#{k}=#{v}" }.join(' ')}" }
    end
    lines.join("\n")
  end
  private_class_method :parse, :matching
end

if $PROGRAM_NAME == __FILE__
  options = { forbidden_listeners: [], allowed_groups: [] }
  OptionParser.new do |o|
    o.banner = "usage: compare.rb SERVER_LOG CLIENT_OUTPUT [options]"
    o.on("--expect-no-requests LISTENER") { |v| options[:forbidden_listeners] << v }
    o.on("--allowed-groups LIST", "no requests on connections using other groups") do |v|
      options[:allowed_groups] = v.split(/[,:]/)
    end
    o.on("--certificate", "match certificate signature reports") { options[:kind] = :cert }
  end.parse!
  abort "usage: compare.rb SERVER_LOG CLIENT_OUTPUT [options]" unless ARGV.size == 2

  result = CoverageCompare.compare(File.read(ARGV[0]), File.binread(ARGV[1]).force_encoding("UTF-8"), **options)
  warn CoverageCompare.summary(result)
  puts JSON.generate(result)
  exit(result["ok"] ? 0 : 1)
end
