# frozen_string_literal: true

require "json"

# Orders what one run did, from the probe, the server log and the times at which
# the client's trace lines were read. Times are milliseconds from the first
# client command. Only the first event of each kind is kept, except process
# starts and execs.
module CoverageTimeline
  EVERY = %w[process exec].freeze

  def self.build(started, probe_log, server_log, report_times)
    events = []
    if File.exist?(probe_log)
      File.foreach(probe_log) do |line|
        time, pid, event, detail = line.chomp.split("\t", 4)
        events << [time.to_f, event, { "pid" => pid.to_i, "detail" => detail }]
      end
    end
    File.foreach(server_log) do |line|
      entry = JSON.parse(line)
      name = { "accept" => "first_connection", "handshake" => "handshake", "request" => "origin_request" }[entry["event"]]
      events << [entry["t"], name, { "detail" => entry.values_at("listener", "group", "path").compact.join(" ") }] if name
    end
    report_times.each { |time| events << [time, "report", {}] }

    seen = {}
    events.sort_by(&:first).filter_map do |time, event, extra|
      next if seen[event] && !EVERY.include?(event)

      seen[event] = true
      { "ms" => ((time - started) * 1000).round, "event" => event }
        .merge(extra.reject { |_, v| v.nil? || v.to_s.empty? })
    end
  end
end
