# frozen_string_literal: true

require "rbconfig"

module Gem
  module PqTlsPolicy
    # Runs probe.rb in a separate process for the RubyGems and Bundler loaded
    # here, and judges what it reports.
    module RuntimeProbe
      SCRIPT = File.expand_path("probe.rb", __dir__)
      TIMEOUT = 60
      MUTEX = Mutex.new

      class << self
        # Nil when every known request path reached the hook, else why that is
        # not established. Run once per Bundler in a process.
        def problem(bundler_lib = loaded_bundler_lib)
          MUTEX.synchronize do
            @problems ||= {}
            @problems.fetch(bundler_lib) { @problems[bundler_lib] = judge(run(bundler_lib), bundler_lib) }
          end
        end

        def judge(report, bundler_lib, rubygems: Gem::VERSION, bundler: loaded_bundler_version)
          expected = ["rubygems_fetch"]
          expected += %w[bundler_metadata bundler_download] if bundler_lib
          paths = report.is_a?(Hash) && report["paths"]
          return "the probe of its request paths failed" unless paths
          unless report["rubygems"] == rubygems && (!bundler_lib || report["bundler"] == bundler)
            return "the probe did not load the same versions"
          end

          missed = expected.reject { |path| paths[path] == "reached" }
          "the probe did not see #{missed.join(', ')} reach the policy" unless missed.empty?
        end

        private

        def loaded_bundler_lib
          file = $LOADED_FEATURES.find { |feature| feature.end_with?("/bundler.rb") }
          file && File.dirname(file)
        end

        def loaded_bundler_version
          ::Bundler::VERSION if defined?(::Bundler::VERSION)
        end

        def run(bundler_lib)
          require "json"
          # The same RubyGems as here, even if it was put on the load path.
          command = [RbConfig.ruby, "-I", File.dirname(Gem.method(:ruby).source_location.first), SCRIPT]
          command.push("--bundler", bundler_lib) if bundler_lib
          output = capture({ "RUBYOPT" => nil, "RUBYLIB" => nil }, command)
          output && JSON.parse(output.lines.last.to_s)
        rescue JSON::ParserError, SystemCallError, IOError
          nil
        end

        def capture(env, command)
          reader, writer = IO.pipe
          pid = Process.spawn(env, *command, in: File::NULL, out: writer, err: File::NULL)
          writer.close
          reading = Thread.new { reader.read }
          Process.kill(:KILL, pid) unless reading.join(TIMEOUT)
          Process.wait2(pid).last.success? ? reading.value : nil
        ensure
          writer&.close
          reader&.close
        end
      end
    end
  end
end
