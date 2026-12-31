# frozen_string_literal: true

# Runs named scenarios against the fixture server. Meant for a container with
# --network none and the fixture names mapped to loopback (see
# script/coverage-docker). One JSON result per scenario is printed to stdout.

require "json"
require "optparse"
require "rbconfig"
require "shellwords"
require "tmpdir"
require_relative "certs"
require_relative "compare"
require_relative "repo"

module CoverageScenarios
  COMPLIANT = "X25519MLKEM768"
  NONCOMPLIANT = "X25519"
  # listener name => loopback address. Distinct addresses let every name use port 443.
  HOSTS = {
    "rubygems.org" => "127.0.0.1", "index.rubygems.org" => "127.0.0.2",
    "gems.test" => "127.0.0.3", "other.test" => "127.0.0.4", "downloads.test" => "127.0.0.5"
  }.freeze
  RUBYGEMS_ORG = ["rubygems.org", "index.rubygems.org"].freeze
  SOURCE = "https://gems.test"
  VIOLATION = /policy violation/i.freeze
  REFUSAL = /unsupported|not supported|not covered|cannot be enforced|refus|policy violation/i.freeze

  # noncompliant: listeners that offer only the classic group in that variant.
  # succeeded: receives exit statuses and client output.
  Scenario = Struct.new(:name, :variants, :listeners, :noncompliant, :succeeded, :run, keyword_init: true)
  EXIT_ZERO = ->(statuses, _output) { statuses.all?(&:zero?) }
  # `bundle outdated` exits 1 when it finds something.
  OUTDATED = ->(statuses, output) { statuses == [1] && output.match?(/pqfix_multi\s+1\.0\.0\s+2\.0\.0/) }

  def self.define(name, noncompliant: ["gems.test"], variants: %w[compliant noncompliant], listeners: {},
    succeeded: EXIT_ZERO, &run)
    (@scenarios ||= {})[name] = Scenario.new(name: name, variants: variants, listeners: listeners,
      noncompliant: noncompliant, succeeded: succeeded, run: run)
  end

  class << self
    attr_reader :scenarios
  end

  # One run of one scenario: its directory, environment and command results.
  class Context
    attr_reader :dir, :app, :env, :repo, :output, :statuses, :options

    def initialize(dir, repo, env, options)
      @dir = dir
      @repo = repo
      @env = env
      @options = options
      @app = "#{dir}/app"
      @output = "#{dir}/client.log"
      @statuses = []
      FileUtils.mkdir_p(@app)
      File.write(@output, "")
    end

    def gemfile(*gems, source: SOURCE)
      File.write("#{app}/Gemfile", "source \"#{source}\"\n" + gems.map { |g| "gem #{g}\n" }.join)
    end

    def lockfile(specs, dependencies: specs.keys, bundled_with: nil, source: SOURCE)
      listed = specs.map { |name, version| "    #{name} (#{version})\n" }.join
      File.write("#{app}/Gemfile.lock",
        "GEM\n  remote: #{source}/\n  specs:\n#{listed}\nPLATFORMS\n  ruby\n  x86_64-linux\n\n" \
        "DEPENDENCIES\n#{dependencies.map { |d| "  #{d}\n" }.join}" +
        (bundled_with ? "\nBUNDLED WITH\n   #{bundled_with}\n" : ""))
    end

    # Setup without the server or the policy.
    def install_local(*files)
      paths = files.map { |f| "#{repo}/gems/#{f}.gem" }
      ok = system(env.merge("RUBYOPT" => nil), "gem", "install", "--local", "--no-document", *paths,
        out: "#{dir}/setup.log", err: [:child, :out], chdir: app, unsetenv_others: true)
      raise "setup failed: #{File.read("#{dir}/setup.log")}" unless ok
    end

    def bundle(*args)
      command(options[:entry], args)
    end

    def gem(*args)
      command(options[:gem_entry], args)
    end

    def command(entry, args)
      argv = Shellwords.split(entry) + args
      File.write(output, "$ #{argv.join(' ')}\n", mode: "a")
      pid = spawn(env, *argv, chdir: app, unsetenv_others: true, pgroup: true,
        out: [output, "a"], err: [:child, :out])
      @statuses << wait(pid)
    rescue SystemCallError => e
      File.write(output, "#{e.class}: #{e.message}\n", mode: "a")
      @statuses << 127
    end

    private

    def wait(pid)
      deadline = Time.now + options[:timeout]
      until (done = Process.wait2(pid, Process::WNOHANG))
        if Time.now > deadline
          Process.kill(:KILL, -pid)
          Process.wait(pid)
          return 124
        end
        sleep 0.05
      end
      done[1].exitstatus || 128 + done[1].termsig
    end
  end

  define("install") do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("install-custom-path") do |c|
    c.env["BUNDLE_PATH"] = "#{c.app}/vendor/bundle"
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("install-lockfile") do |c|
    c.gemfile('"pqfix_app"')
    c.lockfile({ "pqfix_app" => "1.0.0", "pqfix_base" => "1.0.0" }, dependencies: ["pqfix_app"])
    c.bundle("install")
  end

  define("update") do |c|
    c.install_local("pqfix_multi-1.0.0")
    c.gemfile('"pqfix_multi"')
    c.lockfile({ "pqfix_multi" => "1.0.0" })
    c.bundle("update")
  end

  define("lock") do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("lock")
  end

  define("outdated", succeeded: OUTDATED) do |c|
    c.install_local("pqfix_multi-1.0.0")
    c.gemfile('"pqfix_multi"')
    c.lockfile({ "pqfix_multi" => "1.0.0" })
    c.bundle("outdated")
  end

  def self.locked_to(context, version)
    context.gemfile('"pqfix_base"')
    context.lockfile({ "pqfix_base" => "1.0.0" }, bundled_with: version)
    context.bundle("install")
  end

  define("version-switch", noncompliant: HOSTS.keys) { |c| locked_to(c, "4.1.3") }

  define("old-bundler-lockfile", noncompliant: HOSTS.keys) { |c| locked_to(c, "2.4.22") }

  define("old-bundler-installed", noncompliant: HOSTS.keys) do |c|
    c.install_local("bundler-2.4.22")
    locked_to(c, "2.4.22")
  end

  define("reconnect", listeners: { "gems.test" => { "close_after_response" => true } }) do |c|
    c.gemfile('"pqfix_app"', '"pqfix_multi"')
    c.bundle("install")
  end

  # Noncompliant variant: only connections after the first one are classic.
  define("reconnect-downgrade", variants: %w[noncompliant], noncompliant: [],
    listeners: { "gems.test" => { "close_after_response" => true,
      "groups_after" => { "n" => 1, "groups" => NONCOMPLIANT } } }) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("retry", listeners: { "gems.test" => { "drop_once" => true } }) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("redirect-to-compliant", variants: %w[compliant],
    listeners: { "gems.test" => { "redirect" => { "to" => "https://other.test" } } }) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("redirect-to-noncompliant", variants: %w[noncompliant], noncompliant: ["other.test"],
    listeners: { "gems.test" => { "redirect" => { "to" => "https://other.test" } } }) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("noncompliant-metadata", variants: %w[noncompliant]) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("lock")
  end

  define("noncompliant-downloads-only", variants: %w[noncompliant], noncompliant: ["downloads.test"],
    listeners: { "gems.test" => { "redirect" => { "match" => "^/gems/", "to" => "https://downloads.test" } } }) do |c|
    c.gemfile('"pqfix_app"')
    c.bundle("install")
  end

  define("noncompliant-rubygems-org-but-compliant-source", variants: %w[noncompliant],
    noncompliant: RUBYGEMS_ORG) { |c| locked_to(c, "4.1.3") }

  define("native-extension") do |c|
    c.gemfile('"pqfix_native"')
    c.bundle("install")
  end

  define("gem-install") do |c|
    c.gem("install", "pqfix_app", "--clear-sources", "--source", SOURCE, "--no-document")
  end

  define("gem-push") do |c|
    c.env["GEM_HOST_API_KEY"] = "fixture-key"
    c.gem("push", "#{c.repo}/gems/pqfix_base-1.0.0.gem", "--host", SOURCE)
  end

  def self.main(argv)
    options = parse(argv)
    names = argv.empty? || argv == ["all"] ? scenarios.keys : argv
    unknown = names - scenarios.keys
    abort "unknown scenario: #{unknown.join(', ')}; known: #{scenarios.keys.join(' ')}" unless unknown.empty?

    Dir.mktmpdir("coverage") do |tmp|
      work = options[:work] || tmp
      FileUtils.mkdir_p(work)
      certs = CoverageCerts.generate("#{work}/certs", options[:cert])
      repo = CoverageRepo.build("#{work}/repo", bundler_gems_dir: ENV["BUNDLER_GEMS_DIR"])
      results = names.flat_map do |name|
        scenario = scenarios.fetch(name)
        (scenario.variants & options[:variants]).map do |variant|
          result = run_one(scenario, variant, "#{work}/#{name}-#{variant}", repo, certs, options)
          puts JSON.generate(result)
          $stdout.flush
          warn table_line(result)
          result
        end
      end
      warn "#{results.count { |r| r['pass'] }}/#{results.size} passed (entry: #{options[:entry]})"
      results.all? { |r| r["pass"] } ? 0 : 1
    end
  end

  def self.parse(argv)
    options = { entry: "bundle", gem_entry: "gem", variants: %w[compliant noncompliant], policy: "pq_required",
      cert: "EC", timeout: 90, preload: nil, policy_gem: nil, work: nil, verbose: false }
    OptionParser.new do |o|
      o.banner = "usage: test/coverage/run [options] [SCENARIO...|all]"
      o.on("--entry CMD", "replaces `bundle`") { |v| options[:entry] = v }
      o.on("--gem-entry CMD", "replaces `gem`") { |v| options[:gem_entry] = v }
      o.on("--preload FILE", "add -rFILE to the client's RUBYOPT") { |v| options[:preload] = File.expand_path(v) }
      o.on("--policy-gem FILE", "install this .gem into the client's GEM_HOME") { |v| options[:policy_gem] = File.expand_path(v) }
      o.on("--variant NAME", "compliant or noncompliant (default: both)") { |v| options[:variants] = [v] }
      o.on("--policy NAME", "pq_required (default), default or off; trace stays on") { |v| options[:policy] = v }
      o.on("--cert ALG", "EC (default) or ML-DSA-44 etc.") { |v| options[:cert] = v }
      o.on("--timeout SEC", Integer) { |v| options[:timeout] = v }
      o.on("--work DIR", "keep logs here") { |v| options[:work] = File.expand_path(v) }
      o.on("--verbose", "print client output of failed scenarios") { options[:verbose] = true }
    end.parse!(argv)
    options
  end

  def self.run_one(scenario, variant, dir, repo, certs, options)
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    started = Time.now
    noncompliant = variant == "noncompliant" ? scenario.noncompliant : []
    log = "#{dir}/server.jsonl"
    server = start_server(dir, log, repo, certs, scenario, noncompliant)
    context = Context.new(dir, repo, client_env(dir, certs, options), options)
    install_policy_gem(context, options[:policy_gem]) if options[:policy_gem]
    scenario.run.call(context)
    stop(server)
    server = nil
    judge(scenario, variant, noncompliant, context, log, options).merge("seconds" => (Time.now - started).round(1))
  rescue StandardError => e
    { "scenario" => scenario.name, "variant" => variant, "pass" => false, "error" => "#{e.class}: #{e.message}" }
  ensure
    stop(server) if server
  end

  def self.start_server(dir, log, repo, certs, scenario, noncompliant)
    listeners = HOSTS.map do |name, address|
      { "name" => name, "bind" => address, "port" => 443, "root" => repo, "cert" => certs["cert"],
        "key" => certs["key"], "groups" => noncompliant.include?(name) ? NONCOMPLIANT : COMPLIANT }
        .merge(scenario.listeners.fetch(name, {}))
    end
    File.write("#{dir}/server.json", JSON.generate("log" => log, "listeners" => listeners))
    pid = spawn({ "RUBYOPT" => nil }, RbConfig.ruby, "#{__dir__}/server.rb", "#{dir}/server.json",
      out: "#{dir}/server.err", err: [:child, :out])
    100.times do
      return pid if File.exist?(log) && File.read(log).include?('"ready"')
      break if Process.wait(pid, Process::WNOHANG)

      sleep 0.1
    end
    raise "server did not start: #{File.read("#{dir}/server.err")}"
  end

  # Lets connections finish so that their events are logged.
  def self.stop(pid)
    sleep 0.3
    Process.kill(:TERM, pid)
    Process.wait(pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  end

  # Cold caches: nothing is inherited from the calling environment.
  def self.client_env(dir, certs, options)
    home = "#{dir}/home"
    FileUtils.mkdir_p(home)
    env = {
      "HOME" => home, "GEM_HOME" => "#{dir}/gem_home", "BUNDLE_USER_HOME" => "#{dir}/bundle_user_home",
      "PATH" => "#{dir}/gem_home/bin:#{RbConfig::CONFIG['bindir']}:/usr/bin:/bin",
      "LANG" => "C.UTF-8", "SSL_CERT_FILE" => certs["ca"],
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => options[:policy],
      "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE" => "1"
    }
    env["RUBYOPT"] = "-r#{options[:preload]}" if options[:preload]
    env
  end

  def self.install_policy_gem(context, gem_file)
    ok = system(context.env.reject { |k, _| k.start_with?("RUBYGEMS_GEM") || k == "RUBYOPT" },
      "gem", "install", "--local", "--ignore-dependencies", "--no-document", gem_file,
      out: "#{context.dir}/policy-gem.log", err: [:child, :out], unsetenv_others: true)
    raise "policy gem install failed: #{File.read("#{context.dir}/policy-gem.log")}" unless ok
  end

  def self.judge(scenario, variant, noncompliant, context, log, options)
    output = File.binread(context.output).force_encoding("UTF-8").scrub
    comparison = CoverageCompare.compare(File.read(log), output,
      forbidden_listeners: noncompliant,
      allowed_groups: options[:policy] == "pq_required" ? [COMPLIANT] : [])
    succeeded = scenario.succeeded.call(context.statuses, output)
    checks = { "compare" => comparison["ok"] }
    if scenario.name.start_with?("old-bundler")
      # Either covered like any other run, or refused without unchecked requests.
      outcome = succeeded ? "covered" : "refused"
      checks["refusal_message"] = output.match?(REFUSAL) unless succeeded
      checks["failed_as_expected"] = !succeeded if variant == "noncompliant"
    elsif variant == "noncompliant"
      outcome = succeeded ? "succeeded" : "rejected"
      checks["failed_as_expected"] = !succeeded
      checks["violation_message"] = output.match?(VIOLATION)
    else
      outcome = succeeded ? "succeeded" : "failed"
      checks["succeeded"] = succeeded
    end
    if comparison["handshakes"].zero? && comparison["failed_handshakes"].zero? && !(outcome == "refused")
      checks["server_contacted"] = false
    end
    pass = checks.values.all?
    if !pass && options[:verbose]
      warn output.lines.last(30).join
      warn CoverageCompare.summary(comparison)
    end
    { "scenario" => scenario.name, "variant" => variant, "pass" => pass, "outcome" => outcome,
      "exit_statuses" => context.statuses, "checks" => checks, "compare" => comparison }
  end

  def self.table_line(result)
    c = result["compare"]
    return "ERROR #{result['scenario']} #{result['variant']}: #{result['error']}" unless c

    format("%-4s %-46s %-12s %-9s hs=%d rep=%d unreported=%d extra=%d forbidden=%d exit=%s",
      result["pass"] ? "PASS" : "FAIL", result["scenario"], result["variant"], result["outcome"],
      c["handshakes"], c["reports"], c["unreported_handshakes"].size, c["unmatched_reports"].size,
      c["forbidden_requests"].size, result["exit_statuses"].join(","))
  end
end
