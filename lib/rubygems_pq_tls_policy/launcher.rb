# frozen_string_literal: true

require_relative "../rubygems_pq_tls_policy"

module Gem
  module PqTlsPolicy
    # Runs Bundler with the policy in place before Bundler is loaded. Used by
    # the launcher file next to this one, which pq-bundle and the generated
    # binstub run. Nothing here takes effect until Launcher.start is called.
    module Launcher
      ENTRY = File.expand_path("launcher/bundle", __dir__)
      PREFIX = "[rubygems:tls]"
      # `bundle exec` hands the process to the application. See runtime_checked!
      EXEC_COMMANDS = %w[exec e ex exe].freeze

      # Keeps the policy read at launch for the life of the process, so a
      # Gemfile that changes ENV cannot switch it off.
      module PinnedConfig
        def config
          Launcher.config || super
        end
      end

      # Outermost wrapper of Gem::Net::HTTP. After the first policy failure
      # every further connection is refused before it is opened, and so is
      # every further request on a connection that was already open.
      module ConnectionGuard
        def request(*)
          Launcher.refuse_after_failure!("request")
          super
        end

        def connect
          Launcher.before_connect!(self)
          super
        rescue Gem::PqTlsPolicy::Error => e
          Launcher.record_failure(e)
          Gem::PqTlsPolicy.skip_bundler_issue_template
          raise
        end

        private :connect
      end

      # Wraps the whole check, so that nothing raised by it gets past the
      # record of the failure. An error the check did not foresee counts as a
      # failed check where the policy is required.
      module CheckGuard
        def check_net_http_connection!(http)
          super
        rescue Gem::PqTlsPolicy::Error => e
          Launcher.record_failure(e)
          raise
        rescue StandardError, ScriptError => e
          message = "connection could not be checked: #{e.class}: #{e.message}"
          unless Launcher.enforced?(config)
            say "#{PREFIX} warning: #{message}"
            return true
          end
          violation = Gem::PqTlsPolicy::Violation.new("RubyGems gem-server TLS policy violation: #{message}")
          Launcher.record_failure(violation)
          raise violation
        end
      end

      # Bundler hands its process over with Kernel.exec in a few places, where
      # at_exit does not run, or with Kernel.load. After a policy failure the
      # command stops there instead.
      module ExecGuard
        def exec(*)
          exit 1 if Launcher.failure
          super
        end

        # `bundle exec` runs a Ruby script with Kernel.load in this process.
        def load(*)
          exit 1 if Launcher.failure
          super
        end
      end

      class << self
        attr_reader :config, :failure

        def start(argv = ARGV)
          requirement = bundler_requirement!(argv)
          begin
            prepare(argv, requirement)
            check_loaded_bundler(requirement) if config
          rescue StandardError, ScriptError => e
            abort "#{PREFIX} cannot set up the TLS policy, so Bundler was not started: " \
              "#{e.message} (#{e.class})"
          end
          run_bundler(requirement)
        end

        # True when anything is enforced or reported, a trace variable alone included.
        def policy?(config)
          config.enabled?
        end

        def enforced?(config)
          config.required?
        end

        def before_connect!(http)
          refuse_after_failure!("connection")
          runtime_checked!
        end

        def refuse_after_failure!(what)
          return unless failure

          @refused[what] += 1
          raise Gem::PqTlsPolicy::Violation,
            "#{what} refused because the TLS policy already failed in this process: #{failure.message}"
        end

        def record_failure(error)
          @failure ||= error
        end

        # Needs OpenSSL. An application that locks another openssl version
        # cannot start in a process that already activated the default one, so
        # it is loaded at launch only under a required policy, and not for
        # `bundle exec`. Otherwise the check runs before the first connection.
        def runtime_checked!
          @runtime_checked ||= begin
            Gem::PqTlsPolicy.validate_runtime!(config)
          rescue Error => e
            # Tracing alone never stops a command.
            raise unless config.trace_only?

            warn_tracing_unavailable(e)
            true
          end
        end

        def report_failure
          return unless failure && !@reported

          @reported = true
          refused = @refused.map { |what, count| " #{count} later #{what} attempt(s) were refused." }.join
          Gem::PqTlsPolicy.say "#{PREFIX} TLS policy failure: #{failure.message} (#{failure.class}).#{refused}"
        end

        private

        def warn_tracing_unavailable(error)
          Gem::PqTlsPolicy.say "#{PREFIX} warning: tracing is not available: #{error.message} (#{error.class})"
        end

        # The same convention as the `bundle` stub generated by RubyGems.
        def bundler_requirement!(argv)
          version = argv.first.to_s.b[/\A_(.*)_\z/, 1]
          return ">= 0.a" unless version && Gem::Version.correct?(version)

          ENV["BUNDLER_VERSION"] = version
          argv.shift
          version
        end

        def prepare(argv, requirement)
          # `bundle exec bundle ...` loads this file again in the same process.
          return if @config

          config = Config.new
          return unless policy?(config)

          begin
            config.validate!
          rescue Error => e
            # As the plugin does: tracing alone never stops a command.
            raise unless config.trace_only?

            warn_tracing_unavailable(e)
            return
          end
          @config = config
          @refused = Hash.new(0)
          Gem::PqTlsPolicy.singleton_class.prepend(PinnedConfig, CheckGuard)
          at_exit { finish }

          Gem::PqTlsPolicy.install_hook!
          guard_connections(config)
          runtime_checked! if enforced?(config) && !EXEC_COMMANDS.include?(argv.first)
          selected = select_bundler(requirement)
          # A version that is probed is judged once it is loaded. RubyGems
          # reports a missing Bundler itself.
          check_bundler(selected.version, config) if selected && !BundlerSupport.needs_probe?(selected.version)
        end

        # The selected gem is not necessarily the Bundler that gets loaded:
        # the load path can put another one first, and Bundler can be loaded
        # before this file runs. So load it and judge what is there, before
        # its command line starts.
        def check_loaded_bundler(requirement)
          add_bundler_lib(activate_bundler(requirement))
          require "bundler"
          loaded = Gem::Version.new(::Bundler::VERSION)
          check_bundler(loaded, config) unless @checked_bundler == loaded
        end

        # What Bundler's own executable does before it requires "bundler": its
        # lib goes first, ahead of RUBYLIB. A default gem has none there.
        def add_bundler_lib(executable)
          lib = File.expand_path("../lib", File.dirname(File.realpath(executable)))
          $LOAD_PATH.unshift(lib) if File.exist?(lib)
        end

        def guard_connections(config)
          if (http = Gem::PqTlsPolicy.send(:vendored_net_http))
            http.prepend(ConnectionGuard)
            Kernel.singleton_class.prepend(ExecGuard)
          elsif enforced?(config)
            raise UnsupportedRuntime,
              "this RubyGems has no Gem::Net::HTTP, so Bundler requests cannot be checked"
          end
        end

        # The spec Gem.activate_and_load_bin_path will pick, without activating it.
        def select_bundler(requirement)
          dependency = Gem::Dependency.new("bundler", requirement)
          loaded = Gem.loaded_specs["bundler"]
          return loaded if loaded && dependency.matches_spec?(loaded)

          dependency.matching_specs(true).find { |spec| spec.executables.include?("bundle") }
        end

        def check_bundler(version, config)
          @checked_bundler = version
          if BundlerSupport.status(version) == :too_old || !Gem::PqTlsPolicy.send(:vendored_net_http)
            message = "Bundler #{version} fetches gem metadata outside this policy; " \
              "Bundler #{BundlerSupport.min} or newer on RubyGems 3.5 or newer is needed"
            if enforced?(config)
              raise UnsupportedRuntime, "#{message}; refusing to run Bundler #{version} under a required policy"
            end

            Gem::PqTlsPolicy.say "#{PREFIX} warning: #{message}. Its metadata connections are not reported."
            # Said, so the check at a connection does not repeat it.
            Gem::PqTlsPolicy.send(:once, :uncovered_bundler, true)
          else
            Gem::PqTlsPolicy.check_untested_bundler!(version, config)
          end
        end

        # After a policy failure Bundler's own error report is off, so an
        # error that ends Bundler arrives here. The summary is printed at exit.
        def run_bundler(requirement)
          load_bundler(requirement)
        rescue StandardError, ScriptError => e
          raise unless failure

          Gem::PqTlsPolicy.say "#{PREFIX} Bundler stopped with #{e.class}." unless e.is_a?(Gem::PqTlsPolicy::Error)
          exit bundler_exit_status(e)
        end

        def bundler_exit_status(error)
          status = ::Bundler::FriendlyErrors.exit_status(error) if defined?(::Bundler::FriendlyErrors)
          status.is_a?(Integer) && status.nonzero? ? status : 1
        rescue StandardError
          1
        end

        # The same calls as the `bundle` stub of each RubyGems generation.
        def load_bundler(requirement)
          if Gem.respond_to?(:activate_and_load_bin_path)
            Gem.activate_and_load_bin_path("bundler", "bundle", requirement)
          else
            load activate_bundler(requirement)
          end
        end

        def activate_bundler(requirement)
          return Gem.activate_bin_path("bundler", "bundle", requirement) if Gem.respond_to?(:activate_bin_path)

          gem "bundler", requirement
          Gem.bin_path("bundler", "bundle", requirement)
        end

        # Registered before Bundler is loaded, so it runs after Bundler's own
        # handlers. Keeps an existing failure status and replaces a success.
        def finish
          return unless failure

          report_failure
          error = $!
          exit 1 if error.nil? || (error.is_a?(SystemExit) && error.success?)
        end
      end
    end
  end
end
