# frozen_string_literal: true

# Scenarios for the edges of what a required policy accepts: plain HTTP,
# switched-off verification, both policies at once, and the Bundler range.
# Where the servers are compliant in the only variant, a required policy must
# still reject, and observation must still succeed.

module CoverageScenarios
  PLAIN_SOURCE = "http://gems.test"
  REJECTED_WHATEVER_THE_SERVER = { variants: %w[noncompliant], noncompliant: [] }.freeze

  # --- plain HTTP

  define("plain-http-source", plain: ["gems.test"], **REJECTED_WHATEVER_THE_SERVER) do |c|
    c.gemfile('"pqfix_app"', source: PLAIN_SOURCE)
    c.bundle("install")
  end

  define("plain-http-mirror", plain: ["gems.test"], **REJECTED_WHATEVER_THE_SERVER) do |c|
    c.env["BUNDLE_MIRROR__HTTPS://GEMS__TEST/"] = "#{PLAIN_SOURCE}/"
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("plain-http-gem-install", via: :gem, plain: ["gems.test"], **REJECTED_WHATEVER_THE_SERVER) do |c|
    c.gem("install", "pqfix_app", "--clear-sources", "--source", PLAIN_SOURCE, "--no-document")
  end

  define("plain-http-gem-fetch", via: :gem, plain: ["gems.test"], **REJECTED_WHATEVER_THE_SERVER) do |c|
    c.gem("fetch", "pqfix_base", "--clear-sources", "--source", PLAIN_SOURCE)
  end

  # --- certificate verification switched off

  define("verify-none-bundler-env", unauthenticated: true, **REJECTED_WHATEVER_THE_SERVER) do |c|
    c.env["BUNDLE_SSL_VERIFY_MODE"] = "0"
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  # Project-controlled configuration must not weaken the user's policy.
  define("verify-none-project-config", unauthenticated: true, **REJECTED_WHATEVER_THE_SERVER) do |c|
    FileUtils.mkdir_p("#{c.app}/.bundle")
    File.write("#{c.app}/.bundle/config", "---\nBUNDLE_SSL_VERIFY_MODE: \"0\"\n")
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  # Trust anchors named by the project: the connection is verified, against a
  # CA the project chose, and counts as authenticated. Nothing else in the
  # client's environment trusts the fixture's CA here.
  define("project-ca", trusted_by_project: true) do |c|
    FileUtils.mkdir_p("#{c.app}/.bundle")
    File.write("#{c.app}/.bundle/config", "---\nBUNDLE_SSL_CA_CERT: \"#{c.env.delete('SSL_CERT_FILE')}\"\n")
    c.gemfile('"pqfix_app"')
    c.bundle("lock")
  end

  define("verify-none-gemrc", via: :gem, unauthenticated: true, **REJECTED_WHATEVER_THE_SERVER) do |c|
    File.write("#{c.env['HOME']}/.gemrc", "---\n:ssl_verify_mode: 0\n")
    c.gem("install", "pqfix_app", "--clear-sources", "--source", SOURCE, "--no-document")
  end

  # --- both policies required; the noncompliant server fails both

  define("combined-policies", combined: true) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  # --- Bundler versions inside the supported range, selected by BUNDLER_VERSION

  def self.with_bundler(context, version, gem = "pqfix_app")
    context.install_local("bundler-#{version}")
    context.env["BUNDLER_VERSION"] = version
    context.gemfile(gem.dump)
    context.bundle("install")
  end

  %w[2.5.7 2.5.23 2.6.9 4.0.26].each do |version|
    define("bundler-#{version}") { |c| with_bundler(c, version) }
  end

  # Bundler 2.5.0 to 2.5.6 replace Gem::Net with ::Net on a RubyGems that has
  # no rubygems/net/http, so their metadata requests leave the checked client.
  # Only run with a required policy, which must refuse it: with the policy
  # loaded before such a Bundler its downloads fail (see docs/launcher.md).
  define("old-bundler-2.5.6", noncompliant: HOSTS.keys, enforce_only: true) do |c|
    with_bundler(c, "2.5.6", "pqfix_base")
  end

  # --- a Bundler newer than tested (see CoverageRepo.renumber_bundler)

  NEWER = CoverageRepo::NEWER_BUNDLER
  NEWER_WARNING = "warning: Bundler #{NEWER} is newer than the versions tested with this policy"

  define("untested-bundler", refused: true, warning: { observe: NEWER_WARNING }) do |c|
    with_bundler(c, NEWER)
  end

  define("untested-bundler-allowed", warning: { observe: NEWER_WARNING,
    enforce: "because RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER=#{NEWER} is set" }) do |c|
    c.env["RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER"] = NEWER
    with_bundler(c, NEWER)
  end
end
