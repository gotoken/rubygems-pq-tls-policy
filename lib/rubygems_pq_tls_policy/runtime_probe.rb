# frozen_string_literal: true

require "rbconfig"

module Gem
  module PqTlsPolicy
    # Runs probe.rb in a separate process for the RubyGems and Bundler loaded
    # here, and judges what it reports. Nothing here loads another gem, which
    # could clash with the versions an application locks.
    module RuntimeProbe
      SCRIPT = File.expand_path("probe.rb", __dir__)
      TIMEOUT = 60
      MUTEX = Mutex.new
      # Not for the probe: preloads, load paths, this policy, RubyGems and
      # Bundler settings, and proxies.
      NOT_INHERITED = /\A(BUNDLE|RUBYGEMS_|RUBYOPT\z|RUBYLIB\z|GEMRC\z)|_proxy\z/i

      class << self
        # Nil when every known request path reached the hook, else why not.
        # Run once per Bundler in a process.
        def problem(bundler_lib = loaded_bundler_lib)
          MUTEX.synchronize do
            @problems ||= {}
            @problems.fetch(bundler_lib) { @problems[bundler_lib] = check(bundler_lib) }
          end
        end

        def check(bundler_lib, script: SCRIPT, timeout: TIMEOUT)
          output, failure = run(bundler_lib, script, timeout)
          judge(output, bundler_lib, failure: failure)
        end

        # output: "name<TAB>value" lines of probe.rb, or nil with the failure.
        def judge(output, bundler_lib, failure: nil, rubygems: Gem::VERSION, bundler: loaded_bundler_version)
          expected = ["rubygems_fetch"]
          expected += %w[bundler_metadata bundler_download] if bundler_lib
          report = output.to_s.scrub.lines.map { |line| line.chomp.split("\t", 2) }
            .select { |field| field.size == 2 }.to_h
          failure ||= "unreadable output" unless expected.all? { |path| report[path] }
          unless failure || (report["rubygems"] == rubygems &&
              (!bundler_lib || report.values_at("bundler", "bundler_lib") == [bundler, real(bundler_lib)]))
            failure = "it did not load the same versions"
          end
          if failure
            return "is not tested with this policy and could not be checked: " \
              "the probe of #{expected.join(', ')} failed (#{failure})"
          end

          missed = expected.reject { |path| report[path] == "reached" }
          return if missed.empty?

          "is incompatible with this policy: " +
            missed.map { |path| "#{path} does not reach the policy (#{report[path]})" }.join(", ")
        end

        # The lib directory of the Bundler that is loaded, or nil.
        def loaded_bundler_lib
          return unless defined?(::Bundler::VERSION)

          file, = ::Bundler.const_source_location(:VERSION)
          return unless file

          file.end_with?("/bundler/version.rb") ? File.dirname(File.dirname(file)) : File.dirname(file)
        end

        private

        def loaded_bundler_version
          ::Bundler::VERSION if defined?(::Bundler::VERSION)
        end

        def real(path)
          File.exist?(path) ? File.realpath(path) : path
        end

        # Returns [output, nil] or [nil, why there is none].
        def run(bundler_lib, script, timeout)
          # The same RubyGems as here, even if it was put on the load path.
          command = [RbConfig.ruby, "-I", File.dirname(Gem.method(:ruby).source_location.first), script]
          command.push("--bundler", bundler_lib) if bundler_lib
          env = ENV.keys.grep(NOT_INHERITED).to_h { |name| [name, nil] }
          capture(env, command, timeout)
        rescue SystemCallError, IOError => e
          [nil, e.class.name]
        end

        def capture(env, command, timeout)
          reader, writer = IO.pipe
          pid = Process.spawn(env, *command, in: File::NULL, out: writer, err: File::NULL)
          writer.close
          reading = Thread.new { reader.read }
          timed_out = !reading.join(timeout)
          Process.kill(:KILL, pid) if timed_out
          status = Process.wait2(pid).last
          return [nil, "no answer in #{timeout} seconds"] if timed_out
          return [nil, "it exited with #{status.exitstatus || 'a signal'}"] unless status.success?

          [reading.value, nil]
        ensure
          writer&.close
          reading&.kill
          reader&.close
        end
      end
    end
  end
end
