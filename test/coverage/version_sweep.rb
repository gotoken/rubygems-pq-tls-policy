#!/usr/bin/env ruby
# frozen_string_literal: true

# Reality check for lib/rubygems_pq_tls_policy/probe.rb: `bundle install` with
# each Bundler of BUNDLER_GEMS_DIR (SWEEP_VERSIONS limits them), comparing the
# server's handshakes with the client's reports. Use --entry pq-bundle,
# --policy observe, --variant compliant and --work DIR; SCENARIO is "sweep".

require_relative "launcher_scenarios"

module CoverageScenarios
  SWEEP = ENV.fetch("SWEEP_VERSIONS") do
    Dir["#{ENV.fetch('BUNDLER_GEMS_DIR')}/bundler-*.gem"].map { |f| f[/bundler-([\d.]+)\.gem\z/, 1] }.join(" ")
  end.split

  SWEEP.each do |version|
    define("sweep-#{version}", variants: %w[compliant]) do |c|
      c.install_local("bundler-#{version}")
      c.env["BUNDLER_VERSION"] = version
      c.gemfile('"pqfix_app"')
      c.bundle("--version")
      c.bundle("install")
    end
  end
end

if $PROGRAM_NAME == __FILE__
  work = ARGV[ARGV.index("--work") + 1]
  names = CoverageScenarios::SWEEP.map { |v| "sweep-#{v}" }
  CoverageScenarios.main(ARGV + names)
  CoverageScenarios::SWEEP.each do |version|
    dir = "#{work}/sweep-#{version}-compliant"
    next puts("REALITY #{version} no-run") unless File.exist?("#{dir}/client.log")

    log = File.read("#{dir}/server.jsonl")
    output = File.binread("#{dir}/client.log").scrub
    result = CoverageCompare.compare(log, output)
    paths = log.lines.map { |l| JSON.parse(l) }.filter_map { |e| e["path"] }
    unreported = result["unreported_handshakes"].flat_map { |h| h["paths"] }
    state = lambda do |downloads|
      pick = ->(list) { list.select { |p| p.start_with?("/gems/") == downloads } }
      next "not requested" if pick.call(paths).empty?

      pick.call(unreported).empty? ? "reached" : "NOT reached"
    end
    ran = output[/^(?:Bundler version )?(\d+\.\d+\.\d+)/, 1]
    puts "REALITY #{version} ran=#{ran} metadata=#{state.call(false)} downloads=#{state.call(true)} " \
      "unreported=#{result['unreported_handshakes'].size} reports=#{result['reports']} " \
      "handshakes=#{result['handshakes']} bad_response=#{output.include?('Bad response')}"
  end
end
