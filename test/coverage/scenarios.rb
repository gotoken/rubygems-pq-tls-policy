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
require_relative "timeline"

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
  # --entry values that run Bundler through the gem's launcher.
  LAUNCHERS = %w[pq-bundle binstub].freeze
  # A line this gem printed.
  OURS = /\[rubygems:tls\]|pq-bundle:|pq-bundle binstub|PqTlsPolicy/.freeze
  NOTICE = "[rubygems:tls] pq-bundle: no TLS policy is configured; running Bundler without one."
  # What a client says when an older Bundler fetches metadata outside the hook.
  OLD_BUNDLER_WARNING = {
    launcher: /\[rubygems:tls\] warning: Bundler 2\.\d+\.\d+ fetches gem metadata outside this policy \(Bundler 2\.5\.7 or newer on RubyGems 3\.5 or newer is needed\); its metadata connections are not reported\.\z/,
    plugin: /\[rubygems:tls\] warning: Bundler metadata requests are not covered by this policy with this RubyGems\/Bundler version\.\z/
  }.freeze
  # The only handshake that may go unreported then: [SNI, requests on it].
  OLD_BUNDLER_GAP = [["gems.test", ["/versions", "/info/pqfix_base"]]].freeze

  # noncompliant: listeners that offer only the classic group in that variant.
  POLICY_ENV = "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY"
  TRACE_ENV = "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE"
  CERT_ENV = "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY"
  CERT_TRACE_ENV = "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE"
  MODES = {
    "enforce" => { POLICY_ENV => "pq_required", TRACE_ENV => "1" },
    "observe" => { TRACE_ENV => "1" },
    "none" => {},
    "trace-cert" => { CERT_TRACE_ENV => "1" }
  }.freeze

  # succeeded: receives exit statuses and client output.
  # cert: the scenario is about certificate signatures: :required or :observe.
  # offline: no connection may be made. reuse: connections must be reused.
  # unrelated: listeners for the application's own traffic. secret: a password
  # that must not show up in any output. via: the command the client runs
  # (:bundle, :gem or :ruby); --entry only replaces :bundle. old_bundler_gap:
  # the handshakes an older Bundler leaves unreported when only observing.
  # plain: hosts that also listen without TLS on port 80; a required policy
  # must not connect to them. unauthenticated: the client switches
  # verification off. trusted_by_project: the project's configuration names
  # the CA. enforce_only: runs only with a required policy. combined: both
  # policies are required, and the noncompliant server fails both. refused: a
  # required policy must stop the command before any connection. warning: a
  # line a policy must print once, by :enforce and :observe. any_entry: runs
  # under pq-bundle and binstub too, though it does not go through them.
  # matches_plain: plain `bundle` with no policy runs first; where that fails,
  # a run that does not enforce must fail the same way. unreached_before: a
  # Bundler older than this never contacts the noncompliant hosts, so that run
  # succeeds.
  Scenario = Struct.new(:name, :variants, :listeners, :noncompliant, :succeeded, :cert, :offline, :reuse,
    :unrelated, :secret, :via, :old_bundler_gap, :plain, :unauthenticated, :combined, :refused, :warning,
    :enforce_only, :any_entry, :trusted_by_project, :matches_plain, :unreached_before,
    :run, keyword_init: true)
  EXIT_ZERO = ->(statuses, _output) { statuses.all?(&:zero?) }
  # `bundle outdated` exits 1 when it finds something.
  OUTDATED = ->(statuses, output) { statuses == [1] && output.match?(/pqfix_multi\s+1\.0\.0\s+2\.0\.0/) }

  def self.define(name, noncompliant: ["gems.test"], variants: %w[compliant noncompliant], listeners: {},
    succeeded: EXIT_ZERO, via: :bundle, **traits, &run)
    (@scenarios ||= {})[name] = Scenario.new(name: name, variants: variants, listeners: listeners,
      noncompliant: noncompliant, succeeded: succeeded, via: via, run: run, **traits)
  end

  class << self
    attr_reader :scenarios

    # What `bundle` runs in the client: the newest Bundler of this image.
    def bundler_version
      @bundler_version ||= Gem::Specification.find_all_by_name("bundler").map(&:version).max
    end
  end

  # As in repo.rb. Bundler 2.5 rejects a lockfile that leaves them out.
  LOCKED_DEPENDENCIES = { "pqfix_app" => ["pqfix_base (~> 1.0)"] }.freeze

  # One run of one scenario: its directory, environment and command results.
  class Context
    attr_reader :dir, :app, :env, :repo, :output, :statuses, :options, :report_times, :started, :commands

    def initialize(dir, repo, env, options)
      @dir = dir
      @repo = repo
      @env = env
      @options = options
      @app = "#{dir}/app"
      @output = "#{dir}/client.log"
      @statuses = []
      @commands = []
      @report_times = []
      FileUtils.mkdir_p(@app)
      File.write(@output, "")
    end

    def gemfile(*gems, source: SOURCE)
      File.write("#{app}/Gemfile", "source \"#{source}\"\n" + gems.map { |g| "gem #{g}\n" }.join)
    end

    def lockfile(specs, dependencies: specs.keys, bundled_with: nil, source: SOURCE)
      listed = specs.map do |name, version|
        "    #{name} (#{version})\n" + LOCKED_DEPENDENCIES.fetch(name, []).map { |d| "      #{d}\n" }.join
      end.join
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
      @commands << :bundle
      command(@entry || options[:entry], args)
    end

    def gem(*args)
      @commands << :gem
      command(options[:gem_entry], args)
    end

    def ruby_script(source)
      File.write("#{app}/app.rb", source)
      @commands << :ruby
      command(options[:ruby_entry], ["app.rb"])
    end

    # Writes a binstub with the installed gem, into a path with a space.
    def use_binstub
      bin = "#{dir}/pq bin"
      FileUtils.mkdir_p(bin)
      ok = system(env.reject { |k, _| k.start_with?("RUBYGEMS_GEM") || k == "RUBYOPT" },
        "pq-bundle-binstub", bin, out: "#{dir}/binstub.log", err: [:child, :out], unsetenv_others: true)
      raise "binstub generation failed: #{File.read("#{dir}/binstub.log")}" unless ok

      @entry = Shellwords.escape("#{bin}/bundle")
    end

    def command(entry, args)
      argv = Shellwords.split(entry) + args
      File.write(output, "$ #{argv.join(' ')}\n", mode: "a")
      @started ||= Process.clock_gettime(Process::CLOCK_REALTIME)
      reader, writer = IO.pipe
      pid = spawn(env, *argv, chdir: app, unsetenv_others: true, pgroup: true, out: writer, err: writer)
      writer.close
      copier = Thread.new { copy(reader) }
      @statuses << wait(pid)
      copier.join(5) || copier.kill
      reader.close
    rescue SystemCallError => e
      File.write(output, "#{e.class}: #{e.message}\n", mode: "a")
      @statuses << 127
    end

    private

    def copy(reader)
      File.open(output, "a") do |log|
        log.sync = true
        while (line = reader.gets)
          report_times << Process.clock_gettime(Process::CLOCK_REALTIME) if line.include?("[rubygems:tls] host=")
          log.write(line)
        end
      end
    end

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

  define("old-bundler-lockfile", noncompliant: HOSTS.keys, old_bundler_gap: OLD_BUNDLER_GAP) do |c|
    locked_to(c, "2.4.22")
  end

  define("old-bundler-installed", noncompliant: HOSTS.keys, old_bundler_gap: OLD_BUNDLER_GAP) do |c|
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

  define("gem-install", via: :gem) do |c|
    c.gem("install", "pqfix_app", "--clear-sources", "--source", SOURCE, "--no-document")
  end

  define("gem-push", via: :gem) do |c|
    c.env["GEM_HOST_API_KEY"] = "fixture-key"
    c.gem("push", "#{c.repo}/gems/pqfix_base-1.0.0.gem", "--host", SOURCE)
  end

  # Compliant: gems.test serves an ML-DSA certificate; noncompliant: a classic
  # one. The group is compliant in both.
  { "cert-required" => :required, "cert-observe" => :observe }.each do |name, cert|
    define(name, cert: cert) do |c|
      c.gemfile('"pqfix_app"')
      c.bundle("install")
    end
  end

  require_relative "embedded"
  require_relative "boundary_scenarios"

  def self.main(argv)
    options = parse(argv)
    names = argv.empty? || argv == ["all"] ? scenarios.keys : argv
    unknown = names - scenarios.keys
    abort "unknown scenario: #{unknown.join(', ')}; known: #{scenarios.keys.join(' ')}" unless unknown.empty?

    Dir.mktmpdir("coverage") do |tmp|
      work = options[:work] || tmp
      FileUtils.mkdir_p(work)
      certs = generate_certs("#{work}/certs", options[:cert])
      repo = CoverageRepo.build("#{work}/repo", bundler_gems_dir: ENV["BUNDLER_GEMS_DIR"])
      selected = (names - options[:skip]).map { |name| scenarios.fetch(name) }
      # Certificate scenarios set their own policy, so they run once.
      selected.reject! { |s| s.cert || s.combined || s.enforce_only } unless options[:policy] == "enforce"
      results = selected.flat_map do |scenario|
        name = scenario.name
        (scenario.variants & options[:variants]).map do |variant|
          result = if LAUNCHERS.include?(options[:entry]) && scenario.via != :bundle && !scenario.any_entry
            not_applicable(scenario, variant, options)
          else
            run_one(scenario, variant, "#{work}/#{name}-#{variant}", repo, certs, options)
          end
          puts JSON.generate(result)
          $stdout.flush
          warn table_line(result)
          result
        end
      end
      counts = results.group_by { |r| r["status"] }.map { |status, list| "#{list.size} #{status}" }
      warn "#{counts.join(', ')} of #{results.size} (entry: #{options[:entry]})"
      results.none? { |r| r["status"] == "fail" } ? 0 : 1
    end
  end

  def self.not_applicable(scenario, variant, options)
    { "scenario" => scenario.name, "variant" => variant, "policy" => options[:policy], "status" => "n/a",
      "outcome" => "does not use this entry (runs `#{scenario.via}`)" }
  end

  def self.parse(argv)
    options = { entry: "bundle", gem_entry: "gem", ruby_entry: "ruby", timeline: false, variants: %w[compliant noncompliant], policy: "enforce",
      cert: "EC", timeout: 90, skip: [], preload: nil, policy_gem: nil, work: nil, verbose: false }
    OptionParser.new do |o|
      o.banner = "usage: test/coverage/run [options] [SCENARIO...|all]"
      o.on("--entry CMD", "replaces `bundle`; `binstub` writes and runs one") { |v| options[:entry] = v }
      o.on("--gem-entry CMD", "replaces `gem`") { |v| options[:gem_entry] = v }
      o.on("--ruby-entry CMD", "replaces `ruby` in embedded scenarios") { |v| options[:ruby_entry] = v }
      o.on("--timeline", "preload probe.rb and add an event timeline") { options[:timeline] = true }
      o.on("--preload FILE", "add -rFILE to the client's RUBYOPT") { |v| options[:preload] = File.expand_path(v) }
      o.on("--policy-gem FILE", "install this .gem into the client's GEM_HOME") { |v| options[:policy_gem] = File.expand_path(v) }
      o.on("--variant NAME", "compliant or noncompliant (default: both)") { |v| options[:variants] = [v] }
      o.on("--policy MODE", MODES.keys, "#{MODES.keys.join(', ')} (default: enforce)") { |v| options[:policy] = v }
      o.on("--cert ALG", "EC (default) or ML-DSA-44 etc.") { |v| options[:cert] = v }
      o.on("--skip LIST", "comma separated scenario names to leave out") { |v| options[:skip] = v.split(",") }
      o.on("--timeout SEC", Integer) { |v| options[:timeout] = v }
      o.on("--work DIR", "keep logs here") { |v| options[:work] = File.expand_path(v) }
      o.on("--verbose", "print client output of failed scenarios") { options[:verbose] = true }
    end.parse!(argv)
    options
  end

  # Server certificates by kind, and one CA file that trusts both.
  def self.generate_certs(dir, default)
    certs = { "default" => CoverageCerts.generate("#{dir}/default", default),
      "classic" => CoverageCerts.generate("#{dir}/classic"),
      "mldsa" => CoverageCerts.generate("#{dir}/mldsa", "ML-DSA-44") }
    File.write("#{dir}/ca.crt", certs.values.map { |c| File.read(c["ca"]) }.join)
    certs.merge("ca" => "#{dir}/ca.crt")
  end

  def self.run_one(scenario, variant, dir, repo, certs, options)
    started = Time.now
    noncompliant = variant == "noncompliant" ? scenario.noncompliant : []
    plain = plain_run(scenario, noncompliant, "#{dir}-plain", repo, certs, options) if scenario.matches_plain
    context, log = execute(scenario, noncompliant, dir, repo, certs, options)
    judge(scenario, variant, noncompliant, context, log, options, plain).merge("seconds" => (Time.now - started).round(1))
  rescue StandardError => e
    { "scenario" => scenario.name, "variant" => variant, "pass" => false, "status" => "fail",
      "error" => "#{e.class}: #{e.message}" }
  end

  def self.execute(scenario, noncompliant, dir, repo, certs, options)
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    log = "#{dir}/server.jsonl"
    server = start_server(dir, log, repo, certs, scenario, noncompliant)
    context = Context.new(dir, repo, client_env(dir, certs, scenario, options), options)
    install_policy_gem(context, options[:policy_gem]) if options[:policy_gem]
    context.use_binstub if options[:entry] == "binstub" && scenario.via == :bundle
    scenario.run.call(context)
    stop(server)
    server = nil
    [context, log]
  ensure
    stop(server) if server
  end

  # The same commands as stock: `bundle`, no policy, no policy gem.
  def self.plain_run(scenario, noncompliant, dir, repo, certs, options)
    stock = options.merge(entry: "bundle", policy: "none", policy_gem: nil, preload: nil)
    context, log = execute(scenario, noncompliant, dir, repo, certs, stock)
    { statuses: context.statuses, error: first_error(context),
      handshakes: File.read(log).scan('"event":"handshake"').size }
  end

  # The first uncaught error a client printed, without the run's own directory.
  def self.first_error(context)
    line = File.binread(context.output).scrub.lines.find { |l| l.match?(/\([A-Z][\w:]*(Error|Exception)\)$/) }
    line&.chomp&.gsub(context.dir, "RUN")
  end

  def self.start_server(dir, log, repo, certs, scenario, noncompliant)
    listeners = HOSTS.map do |name, address|
      classic = noncompliant.include?(name)
      cert = certs[scenario.cert || scenario.combined ? (classic ? "classic" : "mldsa") : "default"]
      { "name" => name, "bind" => address, "port" => 443, "root" => repo, "cert" => cert["cert"],
        "key" => cert["key"], "groups" => classic && !scenario.cert ? NONCOMPLIANT : COMPLIANT }
        .merge(scenario.listeners.fetch(name, {}))
    end
    listeners += Array(scenario.plain).map do |name|
      { "name" => "plain:#{name}", "bind" => HOSTS.fetch(name), "port" => 80, "root" => repo, "plain" => true }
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
  def self.client_env(dir, certs, scenario, options)
    home = "#{dir}/home"
    FileUtils.mkdir_p(home)
    env = {
      "HOME" => home, "GEM_HOME" => "#{dir}/gem_home", "BUNDLE_USER_HOME" => "#{dir}/bundle_user_home",
      "PATH" => "#{dir}/gem_home/bin:#{RbConfig::CONFIG['bindir']}:/usr/bin:/bin",
      "LANG" => "C.UTF-8", "SSL_CERT_FILE" => certs["ca"]
    }
    env.merge!(MODES.fetch(options[:policy]))
    env[CERT_ENV] = "pq_#{scenario.cert}" if scenario.cert
    env[CERT_ENV] = "pq_required" if scenario.combined
    env[CERT_TRACE_ENV] = "1" if scenario.cert || scenario.combined
    preloads = [options[:preload]]
    if options[:timeline]
      env["COVERAGE_PROBE"] = "#{dir}/probe.log"
      preloads.unshift("#{__dir__}/probe.rb")
    end
    env["RUBYOPT"] = preloads.compact.map { |file| "-r#{file}" }.join(" ") if preloads.any?
    env
  end

  def self.install_policy_gem(context, gem_file)
    ok = system(context.env.reject { |k, _| k.start_with?("RUBYGEMS_GEM") || k == "RUBYOPT" },
      "gem", "install", "--local", "--ignore-dependencies", "--no-document", gem_file,
      out: "#{context.dir}/policy-gem.log", err: [:child, :out], unsetenv_others: true)
    raise "policy gem install failed: #{File.read("#{context.dir}/policy-gem.log")}" unless ok
  end

  def self.judge(scenario, variant, noncompliant, context, log, options, plain = nil)
    output = File.binread(context.output).force_encoding("UTF-8").scrub
    server_log = File.read(log)
    mode = options[:policy]
    enforce = mode == "enforce" && scenario.cert != :observe
    forbidden = enforce ? { forbidden_listeners: noncompliant } : {}
    forbidden[:allowed_groups] = [COMPLIANT] if enforce
    comparison = CoverageCompare.compare(server_log, output,
      kind: mode == "trace-cert" ? :cert : :group, unrelated_listeners: scenario.unrelated || [], **forbidden)
    succeeded = scenario.succeeded.call(context.statuses, output)
    checks = {}
    checks["compare"] = comparison["ok"] unless mode == "none"
    if scenario.cert
      certs = CoverageCompare.compare(server_log, output, kind: :cert)
      expected = variant == "compliant"
      checks["certificate_reports"] = certs["ok"] && certs["reports"].positive?
      checks["certificate_verdict"] = output.scan(/cert_pq=(true|false)/).flatten.uniq == [expected.to_s]
    end

    # Only observing never stops an older Bundler.
    observing = %w[observe trace-cert].include?(mode)
    unreached = scenario.unreached_before && bundler_version < Gem::Version.new(scenario.unreached_before)
    if unreached
      checks["noncompliant_not_contacted"] = noncompliant.none? { |name| server_log.include?("\"listener\":\"#{name}\"") }
    end
    as_plain = plain && !enforce && !plain[:statuses].all?(&:zero?)
    if as_plain
      outcome = "failed as plain bundle does"
      checks["same_exit_as_plain"] = context.statuses == plain[:statuses]
      checks["same_error_as_plain"] = !plain[:error].nil? && first_error(context) == plain[:error]
      checks["same_handshakes_as_plain"] = comparison["handshakes"] == plain[:handshakes]
    elsif scenario.refused && enforce
      outcome = succeeded ? "succeeded" : "refused"
      checks["refused"] = !succeeded && output.match?(REFUSAL)
      checks["no_connection"] = !server_log.include?('"accept"')
    elsif scenario.name.start_with?("old-bundler") && mode != "none" && !observing
      # Either covered like any other run, or refused without unchecked requests.
      outcome = succeeded ? "covered" : "refused"
      checks["refusal_message"] = output.match?(REFUSAL) unless succeeded
      checks["failed_as_expected"] = !succeeded if variant == "noncompliant" && enforce
    elsif variant == "noncompliant" && enforce && !unreached
      outcome = succeeded ? "succeeded" : "rejected"
      checks["failed_as_expected"] = !succeeded
      checks["violation_message"] = output.match?(VIOLATION)
    else
      outcome = succeeded ? "succeeded" : "failed"
      checks["succeeded"] = succeeded
    end
    checks["messages"] = our_lines(output) == expected_lines(context, options) if mode == "none"
    checks["declared_command"] = context.commands.uniq == [scenario.via]
    traits_checks(scenario, variant, server_log, output, context, comparison, checks)
    boundary_checks(scenario, variant, enforce, mode, server_log, output, comparison, checks)
    if !scenario.offline && !scenario.plain && !as_plain && comparison["handshakes"].zero? && comparison["failed_handshakes"].zero? && outcome != "refused"
      checks["server_contacted"] = false
    end
    pass = checks.values.all?
    known_gap = !pass && known_gap?(scenario, mode, checks, comparison, output, context, options)
    outcome = "ran with unreported metadata" if known_gap
    status = if pass
      "pass"
    else
      known_gap ? "known gap" : "fail"
    end
    if status == "fail" && options[:verbose]
      warn output.lines.last(30).join
      warn CoverageCompare.summary(comparison)
    end
    result = { "scenario" => scenario.name, "variant" => variant, "policy" => mode, "status" => status, "pass" => pass,
      "outcome" => outcome, "exit_statuses" => context.statuses, "checks" => checks, "compare" => comparison }
    result["plain"] = plain.transform_keys(&:to_s) if plain
    if options[:timeline]
      result["timeline"] = CoverageTimeline.build(context.started, "#{context.dir}/probe.log", log,
        context.report_times)
    end
    result
  end

  def self.our_lines(output)
    output.lines.reject { |line| line.start_with?("$ ") }.grep(OURS).map(&:chomp)
  end

  # With no policy only pq-bundle says anything: its notice, once per command.
  def self.expected_lines(context, options)
    options[:entry] == "pq-bundle" ? [NOTICE] * context.commands.count(:bundle) : []
  end

  # An older Bundler observed, not enforced: the command succeeds, the client
  # says once that metadata is not reported, and exactly the expected handshake
  # has no report.
  def self.known_gap?(scenario, mode, checks, comparison, output, context, options)
    return false unless scenario.old_bundler_gap && %w[observe trace-cert].include?(mode)
    return false unless context.statuses.all?(&:zero?) && checks.reject { |name, _| name == "compare" }.values.all?
    return false unless comparison["unmatched_reports"].empty? && comparison["forbidden_requests"].empty?

    warning = OLD_BUNDLER_WARNING[LAUNCHERS.include?(options[:entry]) ? :launcher : :plugin]
    warnings = output.lines.grep(/\[rubygems:tls\] warning: Bundler /).map(&:chomp)
    unreported = comparison["unreported_handshakes"].map { |h| [h["sni"], h["paths"]] }
    warnings.size == 1 && warnings.first.match?(warning) && unreported == scenario.old_bundler_gap
  end

  def self.traits_checks(scenario, variant, server_log, output, context, comparison, checks)
    if scenario.offline
      checks["no_connection"] = !server_log.include?('"accept"')
    end
    if scenario.reuse && variant == "compliant"
      checks["connection_reused"] = comparison["requests_per_handshake"].any? { |n| n > 1 }
    end
    if scenario.unrelated
      expected = 2
      checks["application_traffic"] = output.scan("application traffic ok").size == expected &&
        scenario.unrelated.all? { |name| server_log.include?("\"listener\":\"#{name}\",\"method\"") }
    end
    checks["secret_absent"] = leaks(context.dir, scenario.secret).empty? if scenario.secret
  end

  # What the scenarios about plain HTTP, authentication, combined policies
  # and warnings add to the ordinary checks.
  def self.boundary_checks(scenario, variant, enforce, mode, server_log, output, comparison, checks)
    reporting = mode != "none"
    if scenario.plain
      plain = server_log.lines.grep(/"listener":"plain:/)
      if enforce
        checks["no_plain_connection"] = plain.empty?
        checks["plain_http_message"] = output.include?("would be contacted without TLS")
      else
        checks["plain_request_served"] = plain.any? { |line| line.include?('"request"') }
        warnings = output.lines.grep(/is not TLS; the TLS policy does not apply/)
        checks["plain_warning_once_per_host"] = warnings.size == (reporting ? scenario.plain.size : 0)
      end
    end
    if scenario.unauthenticated && reporting
      # Bundler's setting leaves RubyGems' own downloads verified, so only
      # the presence of an unverified connection is checked here.
      checks["unverified_connection_reported"] = output.include?("authenticated=false")
      if enforce
        checks["no_authenticated_connection"] = !output.include?("authenticated=true")
        checks["authentication_message"] = output.include?("TLS authentication policy violation")
        checks["no_request"] = comparison["requests"].zero?
      end
    end
    if scenario.combined && variant == "noncompliant"
      checks["both_checks_named"] = output.match?(/failed 2 checks: \(1\) .*key exchange policy violation.* \(2\) .*certificate signature policy violation/)
      checks["both_traces"] = output.match?(/group="X25519" authenticated=true/i) && output.include?("cert_pq=false")
    end
    if scenario.trusted_by_project && reporting && variant == "compliant"
      checks["authenticated_by_project_ca"] = output.include?("authenticated=true") &&
        !output.include?("authenticated=false")
    end
    expected = scenario.warning && scenario.warning[enforce ? :enforce : :observe]
    checks["warning_once"] = output.scan(expected).size == 1 if expected && reporting
  end

  # Files other than the Gemfile and lockfile, which hold the source URL by
  # construction.
  def self.leaks(dir, secret)
    Dir.glob("#{dir}/**/*", File::FNM_DOTMATCH).select do |file|
      next false if !File.file?(file) || File.basename(file).match?(/\AGemfile(\.lock)?\z|\Aserver\.json\z/)

      File.binread(file).include?(secret.b)
    end
  end

  def self.table_line(result)
    c = result["compare"]
    return "ERROR #{result['scenario']} #{result['variant']}: #{result['error']}" if result["error"]
    return format("%-9s %-46s %-12s %s", "N/A", result["scenario"], result["variant"], result["outcome"]) unless c

    format("%-9s %-46s %-12s %-9s hs=%d rep=%d unreported=%d extra=%d forbidden=%d exit=%s",
      result["status"].upcase, result["scenario"], result["variant"], result["outcome"],
      c["handshakes"], c["reports"], c["unreported_handshakes"].size, c["unmatched_reports"].size,
      c["forbidden_requests"].size, result["exit_statuses"].join(","))
  end
end
