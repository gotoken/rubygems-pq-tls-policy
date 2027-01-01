#!/usr/bin/env ruby
# frozen_string_literal: true

# What a user of a RubyGems this policy refuses, or probes, can still do. Run
# with --policy-gem and --work DIR on a Ruby whose Gem::VERSION was edited,
# then read DIR/*/client.log. Only the exit statuses are interesting here.

require_relative "scenarios"

module CoverageScenarios
  REMOTE = ["--clear-sources", "--source", SOURCE, "--no-document"].freeze
  ANY = ->(_statuses, _output) { true }

  def self.note(context, text)
    File.write(context.output, "## #{text} (exit statuses so far: #{context.statuses.join(',')})\n", mode: "a")
  end

  define("rubygems-escape", variants: %w[compliant], via: :gem, succeeded: ANY) do |c|
    note(c, "offline commands")
    c.gem("--version")
    c.gem("list", "pq-tls")
    note(c, "remote install and update, policy set")
    c.gem("install", "pqfix_base", *REMOTE)
    c.gem("update", "rubygems-pq-tls-policy", *REMOTE)
    note(c, "local file")
    c.gem("install", "--local", "--no-document", "--ignore-dependencies", "#{c.repo}/gems/pqfix_base-1.0.0.gem")
    note(c, "override")
    c.env["RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_RUBYGEMS"] = ::Gem::VERSION
    c.gem("install", "pqfix_app", *REMOTE)
    c.env.delete("RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_RUBYGEMS")
    note(c, "policy variable unset")
    c.env.delete(POLICY_ENV)
    c.gem("update", "rubygems-pq-tls-policy", *REMOTE)
  end

  define("bundle-plugin", variants: %w[compliant], succeeded: ANY) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("--version")
    c.bundle("install")
  end
end

exit(CoverageScenarios.main(ARGV)) if $PROGRAM_NAME == __FILE__
