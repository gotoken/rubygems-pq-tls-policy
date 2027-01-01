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
              "the probe of #{expected.join(', ')} failed: #{failure}"
          end

          missed = expected.reject { |path| report[path] == "reached" }
          return if missed.empty?

          "is incompatible with this policy: " +
            missed.map { |path| "#{path} does not reach the policy: #{report[path]}" }.join("; ")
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
          with_temp_dir do |dir|
            # The same RubyGems as here, even if it was put on the load path.
            command = [RbConfig.ruby, "-I", Gem::RUBYGEMS_DIR, script, "--dir", dir]
            command.push("--bundler", bundler_lib) if bundler_lib
            env = ENV.keys.grep(NOT_INHERITED).to_h { |name| [name, nil] }
            capture(env, command, timeout)
          end
        rescue SystemCallError, IOError => e
          [nil, e.class.name]
        end

        # Made and removed here, so a killed probe leaves nothing. tmpdir is not
        # required, as that activates gems an application may lock.
        def with_temp_dir
          base = [ENV["TMPDIR"], ENV["TMP"], ENV["TEMP"], "/tmp"].compact.find { |path| usable?(path) }
          return [nil, "no writable temporary directory"] unless base

          dir = File.join(File.expand_path(base), "pq-tls-probe-#{Process.pid}-#{::Random.rand(1 << 48)}")
          Dir.mkdir(dir, 0o700)
          begin
            yield dir
          ensure
            remove(dir)
          end
        end

        def usable?(path)
          stat = File.stat(path)
          stat.directory? && stat.writable? && (!stat.world_writable? || stat.sticky?)
        rescue SystemCallError
          false
        end

        def remove(path)
          return File.delete(path) if File.symlink?(path) || !File.directory?(path)

          Dir.each_child(path) { |name| remove(File.join(path, name)) }
          Dir.rmdir(path)
        rescue SystemCallError
          nil
        end

        def capture(env, command, timeout)
          reader, writer = IO.pipe
          options = { in: File::NULL, out: writer, err: File::NULL }
          # Its own process group, so that its children can be stopped with it.
          options[:pgroup] = true unless Gem.win_platform?
          pid = Process.spawn(env, *command, **options)
          writer.close
          reading = Thread.new { [reader.read, Process.wait2(pid).last] }
          return [nil, "no answer in #{timeout} seconds"] unless reading.join(timeout)

          output, status = reading.value
          return [nil, "it exited with #{status.exitstatus || 'a signal'}"] unless status.success?

          [output, nil]
        ensure
          stop(pid, reading) if reading&.alive?
          writer&.close
          reader&.close
        end

        def stop(pid, reading)
          Process.kill(:KILL, Gem.win_platform? ? pid : -pid)
        rescue Errno::ESRCH
          nil
        ensure
          reading.join(5) || reading.kill
        end
      end
    end
  end
end
