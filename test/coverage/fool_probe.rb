#!/usr/bin/env ruby
# frozen_string_literal: true

# Usage: fool_probe.rb BUNDLER-4.1.4.gem POLICY.gem OUTDIR [VARIANT...]
# For each patched Bundler of patch_bundler.rb: what probe.rb says, and what
# `pq-bundle install` does with it under a required policy when it is let in by
# the override (FOOL_WITHOUT_OVERRIDE=1: as it would be in use). Run without network, fixture names mapped to loopback.

require "json"
require "tmpdir"
require "fileutils"
require_relative "launcher_scenarios"

source, policy_gem, out, *variants = ARGV
variants = %w[none net-http-metadata net-http-gemspec swallow swallow-fallback raw-tls raw-tls-later] if variants.empty?
out = File.expand_path(out)
override = "RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER"

variants.each do |variant|
  dir = "#{out}/#{variant}"
  gems = "#{dir}/gems"
  FileUtils.mkdir_p(gems)
  system(RbConfig.ruby, "#{__dir__}/patch_bundler.rb", source, variant, dir, out: "#{dir}/build.log", err: [:child, :out], exception: true)
  FileUtils.mv("#{dir}/bundler-4.1.5.gem", gems)
  probe = IO.popen([RbConfig.ruby, File.expand_path("../../lib/rubygems_pq_tls_policy/probe.rb", __dir__),
    "--dir", Dir.mktmpdir, "--bundler", "#{dir}/src/lib"], err: "#{dir}/probe.err", &:read)
  puts "#{variant} PROBE #{probe.lines.map { |line| line.chomp.tr("\t", '=') }.join(' | ')}"

  full = variant == "net-http-gemspec"
  CoverageScenarios.define("fool-#{variant}") do |c|
    c.env[override] = "4.1.5" unless ENV["FOOL_WITHOUT_OVERRIDE"]
    c.install_local("bundler-4.1.5")
    c.env["BUNDLER_VERSION"] = "4.1.5"
    c.gemfile('"pqfix_app"')
    c.bundle("install", *("--full-index" if full))
  end
  ENV["BUNDLER_GEMS_DIR"] = gems
  # FOOL_ENTRY=bundle is the plugin alone, without the launcher.
  CoverageScenarios.main(["--entry", ENV.fetch("FOOL_ENTRY", "pq-bundle"), "--policy", "enforce", "--policy-gem", policy_gem,
    "--work", "#{dir}/work", "fool-#{variant}"])
  %w[compliant noncompliant].each do |kind|
    work = "#{dir}/work/fool-#{variant}-#{kind}"
    events = File.readlines("#{work}/server.jsonl").map { |l| JSON.parse(l) }
    output = File.binread("#{work}/client.log").scrub
    result = CoverageCompare.compare(File.read("#{work}/server.jsonl"), output)
    classic = events.select { |e| e["event"] == "handshake" && e["group"].to_s.casecmp?("X25519") }.map { |e| e["conn"] }
    leaked = events.count { |e| e["path"] && classic.include?(e["conn"]) }
    puts "#{variant} #{kind}: failed=#{output.include?('TLS policy failure') || output.include?('violation')} " \
      "unreported=#{result['unreported_handshakes'].size}/#{result['handshakes']} classic_requests=#{leaked} " \
      "probed=#{output.include?('a probe of its') || output.include?('does not reach the policy')} installed=#{output.include?('Bundle complete')}"
  end
end
