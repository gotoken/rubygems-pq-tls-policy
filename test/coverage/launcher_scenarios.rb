# frozen_string_literal: true

# Scenarios for what only pq-bundle and the generated binstub promise: the
# policy read at launch stays, and a policy failure Bundler recovers from
# still fails the command and is reported without Bundler's issue template.

require_relative "scenarios"

module CoverageScenarios
  TEMPLATE = "ERROR REPORT TEMPLATE"
  # Counts as a success, which fails a noncompliant run, if Bundler's issue
  # template was printed.
  PLAIN_REPORT = ->(statuses, output) { statuses.all?(&:zero?) || output.include?(TEMPLATE) }
  APP_RAN = ->(statuses, output) { statuses.all?(&:zero?) && output.include?("app_ran") }

  def self.drop_policy_in_gemfile(context)
    path = "#{context.app}/Gemfile"
    drop = ENV.keys.grep(/\ARUBYGEMS_GEM_SERVER_TLS_/).push("RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY")
      .uniq.map { |name| "ENV.delete(#{name.dump})\n" }.join
    File.write(path, drop + File.read(path))
  end

  define("launcher-policy-removed-by-gemfile") do |c|
    c.gemfile('"pqfix_app"')
    drop_policy_in_gemfile(c)
    c.bundle("install")
  end

  define("launcher-policy-removed-then-version-switch") do |c|
    c.gemfile('"pqfix_base"')
    drop_policy_in_gemfile(c)
    c.lockfile({ "pqfix_base" => "1.0.0" }, bundled_with: "4.1.3")
    c.bundle("install")
  end

  # Bundler gives up on the locked version and needs nothing else from a
  # server, so it would exit 0.
  define("launcher-recovered-violation-fails", variants: %w[noncompliant], noncompliant: RUBYGEMS_ORG) do |c|
    c.install_local("pqfix_base-1.0.0")
    locked_to(c, "4.1.3")
  end

  # Bundler 2.5 and 2.6 resolve `update --bundler` from the Gemfile's source
  # and never ask rubygems.org, so there is no noncompliant connection to
  # reject; what they do connect to is still checked.
  define("launcher-update-bundler", noncompliant: RUBYGEMS_ORG, unreached_before: "2.7") do |c|
    c.install_local("pqfix_base-1.0.0")
    c.gemfile('"pqfix_base"')
    c.lockfile({ "pqfix_base" => "1.0.0" })
    c.bundle("update", "--bundler", "4.1.3")
  end

  define("launcher-plain-report", variants: %w[noncompliant], succeeded: PLAIN_REPORT) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("launcher-plain-report-after-recovery", variants: %w[noncompliant], noncompliant: RUBYGEMS_ORG,
    succeeded: PLAIN_REPORT) do |c|
    c.gemfile('"pqfix_base"')
    c.lockfile({ "pqfix_base" => "1.0.0" }, bundled_with: "4.1.3")
    c.bundle("install")
  end

  # auto_install fetches the locked Bundler and the gems before the command runs.
  define("launcher-exec-auto-install", succeeded: APP_RAN) do |c|
    c.env["BUNDLE_AUTO_INSTALL"] = "true"
    c.gemfile('"pqfix_app"')
    c.lockfile({ "pqfix_app" => "1.0.0", "pqfix_base" => "1.0.0" }, dependencies: ["pqfix_app"], bundled_with: "4.1.3")
    c.bundle("exec", "ruby", "-e", "puts :app_ran")
  end

  define("launcher-exec-auto-install-bundler-source", variants: %w[noncompliant], noncompliant: RUBYGEMS_ORG,
    succeeded: APP_RAN) do |c|
    c.env["BUNDLE_AUTO_INSTALL"] = "true"
    c.gemfile('"pqfix_app"')
    c.lockfile({ "pqfix_app" => "1.0.0", "pqfix_base" => "1.0.0" }, dependencies: ["pqfix_app"], bundled_with: "4.1.3")
    c.bundle("exec", "ruby", "-e", "puts :app_ran")
  end
end

module CoverageScenarios
  # An older supported Bundler, which fetches through net-http-persistent.
  define("launcher-bundler-2.7", succeeded: PLAIN_REPORT) do |c|
    c.install_local("bundler-2.7.2")
    c.env["BUNDLER_VERSION"] = "2.7.2"
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end
end

module CoverageScenarios
  # The selected Bundler is supported, but an older one is first on the load path.
  define("old-bundler-on-load-path", noncompliant: HOSTS.keys, old_bundler_gap: OLD_BUNDLER_GAP) do |c|
    c.install_local("bundler-2.4.22")
    c.env["RUBYLIB"] = "#{c.env['GEM_HOME']}/gems/bundler-2.4.22/lib"
    c.gemfile('"pqfix_base"')
    c.bundle("lock")
  end

  # Two Bundlers in one process: plain `bundle` fails too unless the newer one
  # is a default gem.
  define("old-bundler-preloaded", noncompliant: HOSTS.keys, old_bundler_gap: OLD_BUNDLER_GAP,
    matches_plain: true) do |c|
    c.install_local("bundler-2.4.22")
    c.env["RUBYOPT"] = "-I#{c.env['GEM_HOME']}/gems/bundler-2.4.22/lib -rbundler"
    c.gemfile('"pqfix_base"')
    c.bundle("lock")
  end
end

module CoverageScenarios
  # `bundle exec` loads a Ruby script in its own process. After a policy
  # failure Bundler recovered from, the script must not run.
  define("launcher-exec-script-after-recovery", variants: %w[noncompliant], noncompliant: RUBYGEMS_ORG,
    succeeded: ->(_statuses, output) { output.include?("app_ran") }) do |c|
    c.env["BUNDLE_AUTO_INSTALL"] = "true"
    c.gemfile('"pqfix_base"')
    c.lockfile({ "pqfix_base" => "1.0.0" }, bundled_with: "4.1.3")
    FileUtils.mkdir_p("#{c.app}/vendor/cache")
    FileUtils.cp("#{c.repo}/gems/pqfix_base-1.0.0.gem", "#{c.app}/vendor/cache")
    File.write("#{c.app}/script.rb", "#!/usr/bin/env ruby\nputs :app_ran\n")
    File.chmod(0o755, "#{c.app}/script.rb")
    c.bundle("exec", "./script.rb")
  end
end
