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
      # Bundler 2.5.0 is the first version whose metadata requests use
      # Gem::Net::HTTP, which is where the policy is checked.
      MIN_BUNDLER = Gem::Version.new("2.5.0")
      # First Bundler release line that has not been tested with this policy.
      UNTESTED_BUNDLER = Gem::Version.new("4.2")
      # `bundle exec` hands the process to the application. See runtime_checked!
      EXEC_COMMANDS = %w[exec e ex exe].freeze

      # Keeps the policy read at launch for the life of the process, so a
      # Gemfile that changes ENV cannot switch it off.
      module PinnedConfig
        def config
          Launcher.config || super
        end
      end

      # Outermost wrapper of Gem::Net::HTTP#connect. After the first policy
      # failure every further connection is refused before it is opened.
      module ConnectionGuard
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
          message = "connection could not be checked: #{e.message} (#{e.class})"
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
          config.pq_required? || config.cert_signature_pq_required?
        end

        def before_connect!(http)
          if failure
            @refused += 1
            raise Gem::PqTlsPolicy::Violation,
              "connection refused because the TLS policy already failed in this process: #{failure.message}"
          end
          runtime_checked!
          plain_http(http) unless http.use_ssl?
        end

        # A plain HTTP connection has nothing the policy can check. It is
        # reported once per host and allowed; raise a Violation here instead
        # to refuse it. Only the host is printed.
        def plain_http(http)
          host = http.address.to_s
          first = @plain_http_mutex.synchronize { !@plain_http_hosts.include?(host) && @plain_http_hosts.push(host) }
          return unless first

          Gem::PqTlsPolicy.say "#{PREFIX} warning: the connection to host=#{host} is not TLS; the TLS policy does not apply to it."
        end

        def record_failure(error)
          @failure ||= error
        end

        # Needs OpenSSL, which is loaded at launch except for `bundle exec`:
        # an application that locks another openssl version could not start
        # in a process that already activated the default one. There the
        # check runs before the first connection instead.
        def runtime_checked!
          @runtime_checked ||= begin
            Gem::PqTlsPolicy.validate_runtime!(config)
          rescue Error => e
            # Tracing alone never stops a command.
            raise unless config.trace_only?

            Gem::PqTlsPolicy.say "#{PREFIX} warning: tracing is not available: #{e.message} (#{e.class})"
            true
          end
        end

        def report_failure
          return unless failure && !@reported

          @reported = true
          refused = @refused.zero? ? "" : " #{@refused} later connection attempt(s) were refused."
          Gem::PqTlsPolicy.say "#{PREFIX} TLS policy failure: #{failure.message} (#{failure.class}).#{refused}"
        end

        private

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

          config.validate!
          @config = config
          @refused = 0
          @plain_http_hosts = []
          @plain_http_mutex = Mutex.new
          Gem::PqTlsPolicy.singleton_class.prepend(PinnedConfig, CheckGuard)
          at_exit { finish }

          Gem::PqTlsPolicy.install_hook!
          guard_connections(config)
          runtime_checked! unless EXEC_COMMANDS.include?(argv.first)
          selected = select_bundler(requirement)
          check_bundler(selected.version, config) if selected # RubyGems reports a missing Bundler itself.
        end

        # The selected gem is not necessarily the Bundler that gets loaded:
        # the load path can put another one first, and Bundler can be loaded
        # before this file runs. So load it and judge what is there, before
        # its command line starts.
        def check_loaded_bundler(requirement)
          activate_bundler(requirement)
          require "bundler"
          loaded = Gem::Version.new(::Bundler::VERSION)
          check_bundler(loaded, config) unless @checked_bundler == loaded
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
          if version < MIN_BUNDLER || !Gem::PqTlsPolicy.send(:vendored_net_http)
            message = "Bundler #{version} fetches gem metadata outside this policy " \
              "(Bundler #{MIN_BUNDLER} or newer on RubyGems 3.5 or newer is needed)"
            if enforced?(config)
              raise UnsupportedRuntime, "#{message}; refusing to run Bundler #{version} under a required policy"
            end

            Gem::PqTlsPolicy.say "#{PREFIX} warning: #{message}; its metadata connections are not reported."
          elsif version.release >= UNTESTED_BUNDLER
            Gem::PqTlsPolicy.say "#{PREFIX} warning: Bundler #{version} is newer than the versions tested with this policy."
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
