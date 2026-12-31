# frozen_string_literal: true

# Runs inside a container, on one Ruby installation ("tree").
#   ruby measure.rb setup DIR GEM_FILE     prepare gem homes and the app
#   ruby measure.rb features DIR           what each case loads, as JSON
#   ruby measure.rb time DIR ROUND         one timing of every case, as JSON
# STARTUP_ENTRIES selects entries; STARTUP_POC names a copy of
# poc/entry-points for the poc-* entries.

require "json"
require "fileutils"
require "rbconfig"
require_relative "measure_flags"

module StartupCost
  POLICY = "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY"
  CASES = {
    "true" => ["true"], # cost of the harness's own spawn and wait
    "ruby-disable-gems" => ["ruby", "--disable-gems", "-e", ""],
    "ruby" => ["ruby", "-e", ""],
    "require-local" => ["ruby", "-I.", "-e", "require 'local'"],
    "activate-gem" => ["ruby", "-e", "gem 'pqfix_base'; require 'pqfix_base'"],
    "require-rubygems" => ["ruby", "-e", "require 'rubygems'"],
    "gem-version" => ["gem", "--version"],
    "gem-list" => ["gem", "list"],
    "bundle-version" => ["bundle", "--version"],
    "bundle-exec" => ["bundle", "exec", "ruby", "-e", ""]
  }.freeze

  class << self
    def setup(dir, gem_file)
      require_relative "../coverage/repo"
      repo = CoverageRepo.build("#{dir}/repo")
      app = "#{dir}/app"
      FileUtils.mkdir_p([app, "#{dir}/home"])
      File.write("#{app}/local.rb", "module Local; end\n")
      File.write("#{app}/Gemfile", "source \"https://gems.test\"\ngem \"pqfix_base\"\n")
      File.write("#{app}/Gemfile.lock",
        "GEM\n  remote: https://gems.test/\n  specs:\n    pqfix_base (1.0.0)\n\n" \
        "PLATFORMS\n  ruby\n  x86_64-linux\n\nDEPENDENCIES\n  pqfix_base\n")
      { "gem_home" => ["#{repo}/gems/pqfix_base-1.0.0.gem"],
        "gem_home_plugin" => ["#{repo}/gems/pqfix_base-1.0.0.gem", gem_file] }.each do |home, gems|
        gems.each do |file|
          system(environment(dir, home), "gem", "install", "--local", "--ignore-dependencies", "--no-document", file,
            out: File::NULL, unsetenv_others: true) || abort("cannot install #{file}")
        end
      end
      # Only present once the policy gem ships a binstub generator.
      generator = "#{dir}/gem_home_plugin/bin/pq-bundle-binstub"
      return unless File.exist?(generator)

      FileUtils.mkdir_p("#{dir}/binstub")
      system(environment(dir, "gem_home_plugin"), generator, "#{dir}/binstub",
        out: File::NULL, unsetenv_others: true) || abort("cannot generate the binstub")
    end

    def environment(dir, home)
      { "HOME" => "#{dir}/home", "GEM_HOME" => "#{dir}/#{home}", "BUNDLE_USER_HOME" => "#{dir}/home/bundle",
        "PATH" => "#{dir}/#{home}/bin:#{RbConfig::CONFIG['bindir']}:/usr/bin:/bin", "LANG" => "C.UTF-8" }
    end

    # [environment, command] or nil when the entry does not apply to the case.
    def invocation(dir, entry, name)
      command = CASES.fetch(name)
      enforce = entry.end_with?("enforce") || entry == "pq-bundle" || entry == "binstub"
      home = entry.start_with?("plugin", "preload") || %w[pq-bundle binstub].include?(entry) ? "gem_home_plugin" : "gem_home"
      env = environment(dir, home)
      env[POLICY] = "pq_required" if enforce && !entry.start_with?("poc")
      case entry
      when "preload-enforce"
        plugin = Dir["#{dir}/gem_home_plugin/gems/rubygems-pq-tls-policy-*/lib/rubygems_plugin.rb"].fetch(0)
        env["RUBYOPT"] = "-r#{plugin}"
      when "pq-bundle", "binstub"
        return unless command.first == "bundle"

        launcher = entry == "pq-bundle" ? "#{dir}/gem_home_plugin/bin/pq-bundle" : "#{dir}/binstub/bundle"
        return unless File.exist?(launcher)

        command = [launcher, *command.drop(1)]
      when "poc-unset", "poc-enforce"
        poc = ENV.fetch("STARTUP_POC")
        env["RUBYOPT"] = "-r#{poc}/lib/poc_entry/boot.rb"
        env["RUBYGEMS_TLS_POLICY"] = "#{poc}/examples/policies/require-pq-group.json" if entry == "poc-enforce"
      end
      [env, command]
    end

    def run(dir, env, command)
      system(env, *command, chdir: "#{dir}/app", unsetenv_others: true, out: File::NULL, err: "#{dir}/stderr")
    end

    def entries
      ENV.fetch("STARTUP_ENTRIES", "stock").split(",")
    end

    def features(dir)
      observer = File.expand_path("observer.rb", __dir__)
      results = entries.product(CASES.keys - ["true"]).filter_map do |entry, name|
        env, command = invocation(dir, entry, name)
        next unless env

        env = env.merge("STARTUP_OBSERVER" => "#{dir}/observed",
          "RUBYOPT" => ["-r#{observer}", env["RUBYOPT"]].compact.join(" "))
        samples = Array.new(StartupFlags::FEATURE_REPEATS) do
          FileUtils.rm_f("#{dir}/observed")
          ok = run(dir, env, command)
          [ok, parse(dir, File.exist?("#{dir}/observed") ? File.read("#{dir}/observed") : "")]
        end
        ok, processes = samples.first
        processes.each_with_index do |process, i|
          process["rss_kb"] = samples.filter_map { |_, s| s.dig(i, "rss_kb") }.sort[StartupFlags::FEATURE_REPEATS / 2]
        end
        result = { "entry" => entry, "case" => name, "ok" => ok ? true : false, "processes" => processes,
          "stable" => samples.map { |_, s| s.map { |p| p.values_at("features", "specs", "load_path") } }.uniq.size == 1 }
        result["error"] = normalize(dir, File.read("#{dir}/stderr")).lines.first(3).join unless ok
        result
      end
      puts JSON.generate(results)
    end

    def parse(dir, text)
      processes = []
      text.each_line(chomp: true) do |line|
        kind, value, extra = line.split("\t", 3)
        case kind
        when "process"
          processes << { "program" => extra, "ends_by" => value, "features" => [], "specs" => [], "load_path" => [] }
        when "feature" then processes.last["features"] << normalize(dir, value)
        when "path" then processes.last["load_path"] << normalize(dir, value)
        when "spec" then processes.last["specs"] << value
        when "rss" then processes.last["rss_kb"] = value.to_i
        end
      end
      processes
    end

    # So that trees and gem homes compare. setup.rb installs RubyGems into
    # site_ruby; it is the same library as the one shipped in rubylibdir.
    def normalize(dir, path)
      path.sub(%r{#{Regexp.escape(dir)}/gem_home(_plugin)?}, "$GEM_HOME")
        .sub(dir, "$WORK")
        .sub(ENV.fetch("STARTUP_POC", "$POC"), "$POC")
        .sub(%r{#{Regexp.escape(RbConfig::CONFIG['prefix'])}/lib/ruby/(site_ruby/)?#{RbConfig::CONFIG['ruby_version']}}, "$RUBYLIB")
    end

    def time(dir, round)
      pairs = entries.product(CASES.keys).shuffle(random: Random.new(Integer(round)))
      pairs.each do |entry, name|
        env, command = invocation(dir, entry, name)
        next unless env

        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        ok = run(dir, env, command)
        seconds = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
        puts JSON.generate("round" => Integer(round), "entry" => entry, "case" => name, "ms" => (seconds * 1000).round(3), "ok" => ok ? true : false)
      end
    end

    def versions
      puts JSON.generate("ruby" => RUBY_DESCRIPTION, "rubygems" => Gem::VERSION,
        "bundler" => `bundle --version`.strip)
    end
  end
end

command, dir, argument = ARGV
case command
when "setup" then StartupCost.setup(dir, argument)
when "features" then StartupCost.features(dir)
when "time" then StartupCost.time(dir, argument)
when "versions" then StartupCost.versions
else abort "usage: measure.rb setup|features|time|versions DIR [ARG]"
end
