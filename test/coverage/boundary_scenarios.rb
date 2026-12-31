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

  %w[2.5.0 2.5.23 2.6.9 4.0.26].each do |version|
    define("bundler-#{version}") do |c|
      c.install_local("bundler-#{version}")
      c.env["BUNDLER_VERSION"] = version
      c.gemfile('"pqfix_app"')
      c.bundle("install")
    end
  end

  # --- a Bundler newer than tested: this Ruby's own, renumbered, first on the load path

  NEWER = "4.99.0"

  def self.newer_bundler(context)
    lib = "#{context.dir}/newer-bundler"
    FileUtils.mkdir_p(lib)
    source = RbConfig::CONFIG["rubylibdir"]
    FileUtils.cp_r(["#{source}/bundler.rb", "#{source}/bundler"], lib)
    version = "#{lib}/bundler/version.rb"
    File.write(version, File.read(version).sub(/VERSION = "[^"]+"/, "VERSION = \"#{NEWER}\""))
    context.env["RUBYLIB"] = lib
    context.gemfile('"pqfix_app"')
  end

  NEWER_WARNING = "warning: Bundler #{NEWER} is newer than the versions tested with this policy"

  define("untested-bundler", refused: true, warning: { observe: NEWER_WARNING }) do |c|
    newer_bundler(c)
    c.bundle("install")
  end

  define("untested-bundler-allowed", warning: { observe: NEWER_WARNING,
    enforce: "because RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER=#{NEWER} is set" }) do |c|
    newer_bundler(c)
    c.env["RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER"] = NEWER
    c.bundle("install")
  end
end
