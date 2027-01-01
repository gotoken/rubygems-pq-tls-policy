# frozen_string_literal: true

require_relative "rubygems_pq_tls_policy/version"
require_relative "rubygems_pq_tls_policy/error"
require_relative "rubygems_pq_tls_policy/config"
require_relative "rubygems_pq_tls_policy/certificate_signature"
require_relative "rubygems_pq_tls_policy/authentication"
require_relative "rubygems_pq_tls_policy/version_support"
require_relative "rubygems_pq_tls_policy/runtime_probe"
require_relative "rubygems_pq_tls_policy/patch"
require_relative "rubygems_pq_tls_policy/diagnostic"

module Gem
  module PqTlsPolicy
    ONCE_MUTEX = Mutex.new

    class << self
      def install_if_enabled
        config = self.config
        return false unless config.enabled?

        config.validate!
        install!(config)
      end

      def install_if_enabled_for_plugin!
        first = !installed?
        warn_uncovered_bundler_requests if install_if_enabled && first
      rescue Error => e
        # Nothing to enforce: lib/rubygems_plugin.rb warns and goes on.
        raise if config.trace_only?

        abort "RubyGems PQ TLS policy failed to load: #{e.message} (#{e.class})"
      end

      def install!(config = self.config)
        return true if installed?

        validate_runtime!(config)
        install_hook!
      end

      # Puts the check in place without validating the runtime, which needs
      # OpenSSL loaded. The launcher validates separately.
      def install_hook!
        return true if installed?

        require "rubygems/request"
        if (http = vendored_net_http)
          # Gem::Net::HTTP is private to RubyGems and Bundler, so this covers
          # their connections without touching ::Net::HTTP.
          http.prepend(PerConnectionCheck)
        else
          # HTTPSPool inherits from HTTPPool and calls it, so this one
          # wrapper sees plain HTTP and HTTPS connections, each once.
          Gem::Request::HTTPPool.prepend(RequestHTTPPoolPatch)
        end
        @installed = true
        true
      end

      def installed?
        @installed == true
      end

      # Bundler prints errors it does not know inside its issue report
      # template. A policy error is not a Bundler bug and is reported as is.
      def skip_bundler_issue_template
        return unless defined?(::Bundler::FriendlyErrors)

        ::Bundler::FriendlyErrors.disable! if ::Bundler::FriendlyErrors.respond_to?(:disable!)
      rescue StandardError
        nil
      end

      # Kernel#warn prints nothing when $VERBOSE is nil (ruby -W0, and the
      # process in which bundler/inline installs). Reports must not depend on it.
      def say(message)
        $stderr.write("#{message}\n")
      end

      def warn_unavailable(message)
        say "[rubygems:tls] #{message}" if config.trace?
      end

      def extend_net_http_connection!(http)
        http.extend(PerConnectionCheck) unless http.is_a?(PerConnectionCheck)
        http
      end

      # Runs before a connection is opened. Nothing is sent when this raises.
      def before_connect!(http)
        config = self.config
        return true unless config.enabled?

        config.validate!
        # Judged at a connection, so commands without one keep working.
        check_untested_rubygems!(Gem::VERSION, config)
        check_loaded_bundler!(config)
        check_plain_http!(http, config) if http.respond_to?(:use_ssl?) && !http.use_ssl?
        true
      end

      # Versions that are not supported: see VersionSupport#check!.
      def check_untested_bundler!(version, config, note: nil)
        check_version!(BundlerSupport, version, config, note: note)
      end

      # RubyGems older than 3.5 takes the old hook and is not judged.
      def check_untested_rubygems!(version, config)
        check_version!(RubygemsSupport, version, config) if vendored_net_http
      end

      # Runs after the handshake and before any request. Every check runs and
      # prints its trace; one Violation then names all that failed.
      def check_net_http_connection!(http)
        config = self.config
        return true unless config.enabled?

        config.validate!

        hostname = http.respond_to?(:address) ? http.address : "unknown"
        socket = net_http_ssl_socket(http)
        authentication = Authentication.state(http, socket)

        failures = [
          (authentication_failure(hostname, authentication) if config.required?),
          checking(hostname, config.pq_required?) do
            key_exchange_failure(socket, hostname, config, authentication)
          end,
          checking(hostname, config.cert_signature_pq_required?) do
            certificate_signature_failure(socket, hostname, config, authentication)
          end
        ].compact
        return true if failures.empty?
        raise Violation, failures.first if failures.size == 1

        raise Violation, "RubyGems gem-server TLS policy violation: host=#{hostname.inspect} failed " \
          "#{failures.size} checks: #{failures.each_with_index.map { |failure, i| "[#{i + 1}] #{failure}" }.join(' ')}"
      end

      def validate_runtime!(config = self.config)
        begin
          require "openssl"
        rescue ::LoadError => e # not Gem::LoadError
          raise UnsupportedRuntime, "OpenSSL is unavailable: #{e.message}"
        end
        require "rubygems/request"

        requirements = []
        socket = defined?(OpenSSL::SSL::SSLSocket) ? OpenSSL::SSL::SSLSocket : nil

        requirements << "OpenSSL::SSL::SSLSocket is unavailable" unless socket
        if config.key_exchange_enabled? && !socket&.method_defined?(:group)
          requirements << "OpenSSL::SSL::SSLSocket#group is unavailable"
        end
        if config.cert_signature_enabled? &&
            !socket&.method_defined?(:peer_cert) &&
            !socket&.method_defined?(:peer_cert_chain)
          requirements << "OpenSSL::SSL::SSLSocket certificate inspection is unavailable"
        end
        if (net_http = vendored_net_http)
          unless net_http.private_method_defined?(:connect) || net_http.method_defined?(:connect)
            requirements << "Gem::Net::HTTP#connect is unavailable"
          end
        else
          https_pool = defined?(Gem::Request::HTTPSPool) ? Gem::Request::HTTPSPool : nil
          http_pool = defined?(Gem::Request::HTTPPool) ? Gem::Request::HTTPPool : nil

          requirements << "Gem::Request::HTTPSPool is unavailable" unless https_pool
          requirements << "Gem::Request::HTTPPool is unavailable" unless http_pool
          unless https_pool&.private_method_defined?(:setup_connection)
            requirements << "Gem::Request::HTTPSPool#setup_connection is unavailable"
          end
          unless http_pool&.private_method_defined?(:setup_connection)
            requirements << "Gem::Request::HTTPPool#setup_connection is unavailable"
          end
        end

        jruby = ruby_engine == "jruby"
        # JRuby-OpenSSL does not report an OpenSSL library version.
        if !jruby && config.key_exchange_enabled? && !openssl_runtime_version_at_least?(3, 5, 0)
          requirements << "OpenSSL runtime must be 3.5.0 or newer for the default PQ TLS group"
        end

        return true if requirements.empty?

        message = "RubyGems PQ TLS policy cannot be enabled on this Ruby/OpenSSL runtime. " \
          "#{requirements.join('; ')}."
        if config.key_exchange_enabled?
          if !jruby
            message += " Use Ruby linked against OpenSSL 3.5 or newer, such as ruby:4.1.0-trixie."
          elsif !socket&.method_defined?(:group)
            message += " JRuby-OpenSSL does not expose the negotiated TLS group, " \
              "so key exchange policy is not available on JRuby."
          end
        end

        raise UnsupportedRuntime, message
      end

      def openssl_runtime_version_at_least?(major, minor, patch)
        version = if defined?(OpenSSL::OPENSSL_LIBRARY_VERSION)
          OpenSSL::OPENSSL_LIBRARY_VERSION
        elsif defined?(OpenSSL::OPENSSL_VERSION)
          OpenSSL::OPENSSL_VERSION
        end

        match = version.to_s.match(/\AOpenSSL\s+(\d+)\.(\d+)\.(\d+)/)
        return false unless match

        ([match[1].to_i, match[2].to_i, match[3].to_i] <=> [major, minor, patch]) >= 0
      end

      private

      def check_version!(support, version, config, note: nil)
        warning = support.check!(version, config.required?, note: note) { RuntimeProbe.problem }
        say "[rubygems:tls] warning: #{warning}" if warning && once(support.name, version.to_s)
      end

      # Returns the failure message of a check, or nil. A failure to observe
      # is a failure only where that policy is required; otherwise it is
      # reported and the other check still runs. NotImplementedError is not a
      # StandardError.
      def checking(hostname, required)
        yield
      rescue Error
        raise
      rescue StandardError, NotImplementedError => e
        message = "host=#{hostname.inspect} could not be checked: #{e.class}: #{e.message}"
        return "RubyGems gem-server TLS policy violation: #{message}" if required

        say "[rubygems:tls] warning: #{message}"
        nil
      end

      # A PQ group or certificate of a peer that was not identified meets no
      # requirement, so a required policy needs an authenticated connection.
      def authentication_failure(hostname, authentication)
        return if authentication.authenticated?

        "RubyGems gem-server TLS authentication policy violation: " \
          "host=#{hostname.inspect} authenticated=#{authentication.value}: #{authentication.reason}; " \
          "a required policy needs certificate and hostname verification"
      end

      def key_exchange_failure(socket, hostname, config, authentication)
        return unless config.pq_required? || config.trace?

        observable = socket.respond_to?(:group)
        group = observable ? socket.group : nil

        if config.trace?
          # "unobservable": this runtime has no API. nil: the API reported none.
          say "[rubygems:tls] host=#{hostname} version=#{safe_ssl_version(socket)} " \
            "cipher=#{safe_cipher_name(socket)} group=#{observable ? group.inspect : 'unobservable'} " \
            "authenticated=#{authentication.value}#{local_port_field(socket)}"
        end

        return unless config.pq_required? && !allowed_group?(group, config.allowed_groups)

        "RubyGems gem-server TLS key exchange policy violation: " \
          "host=#{hostname.inspect} used group=#{group.inspect}; " \
          "allowed=#{config.allowed_groups.join(',')}"
      end

      # The plugin judges Bundler here, which can be after it fetched. It does
      # not refuse an older Bundler when observing or on RubyGems older than
      # 3.5, but says once that metadata requests are not checked.
      def check_loaded_bundler!(config)
        return unless defined?(::Bundler::VERSION)

        old = BundlerSupport.status(::Bundler::VERSION) == :too_old
        # By version: Bundler 2.5.0 to 2.5.6 replace Gem::Net with ::Net.
        refusing = config.required? && Gem::Version.new(Gem::VERSION) >= Gem::Version.new("3.5")
        warn_uncovered_bundler! if (old || !vendored_net_http) && !(old && refusing)
        return if old && !refusing

        check_untested_bundler!(::Bundler::VERSION, config,
          note: "Earlier requests of this Bundler may already have gone unchecked.")
      end

      # Plain HTTP has no handshake to check. Only the host is printed.
      def check_plain_http!(http, config)
        host = http.address.to_s
        if config.required?
          raise Violation, "RubyGems gem-server TLS policy violation: " \
            "host=#{host.inspect} would be contacted without TLS; a required policy needs https"
        end

        return unless once(:plain_http, host)

        say "[rubygems:tls] warning: the connection to host=#{host} is not TLS; the TLS policy does not apply to it."
      end

      # True the first time KEY is seen for KIND in this process.
      def once(kind, key)
        ONCE_MUTEX.synchronize do
          seen = (@once ||= {})[kind] ||= []
          !seen.include?(key) && !!seen.push(key)
        end
      end

      # OpenSSL reports its own spelling ("x25519" but "X25519MLKEM768").
      def allowed_group?(group, allowed_groups)
        !group.nil? && allowed_groups.any? { |allowed| allowed.casecmp?(group) }
      end

      def ruby_engine
        defined?(RUBY_ENGINE) ? RUBY_ENGINE : "ruby"
      end

      # The RubyGems copy of net-http, or nil where Gem::Net is ::Net or absent.
      def vendored_net_http
        return unless defined?(Gem::Net::HTTP)
        # Compare without triggering an autoload of net/http.
        if defined?(::Net::HTTP) && !::Net.autoload?(:HTTP) && Gem::Net::HTTP.equal?(::Net::HTTP)
          return
        end

        Gem::Net::HTTP
      end

      # An older Bundler fetches metadata with a client that is never patched.
      def warn_uncovered_bundler_requests
        return unless defined?(Bundler::VERSION)

        config = self.config
        return unless config.pq_required? || config.cert_signature_pq_required? ||
          config.trace? || config.cert_signature_trace?

        if !vendored_net_http || BundlerSupport.status(Bundler::VERSION) == :too_old
          warn_uncovered_bundler!
        elsif !Bundler.autoload?(:Fetcher) && Bundler.const_defined?(:Fetcher, false)
          say "[rubygems:tls] warning: Bundler was already fetching when this policy was " \
            "loaded, so metadata requests made before this point may not have been checked. " \
            "Preload the policy with RUBYOPT=-r#{File.expand_path('rubygems_plugin.rb', __dir__)}"
        end
      end

      def warn_uncovered_bundler!
        return unless once(:uncovered_bundler, true)

        say "[rubygems:tls] warning: Bundler metadata requests are not covered by " \
          "this policy with this RubyGems/Bundler version."
      end

      def certificate_signature_failure(socket, hostname, config, authentication)
        return unless config.cert_signature_enabled? || config.cert_signature_trace?

        leaf = config.cert_signature_scope == "leaf"
        # The chain scopes see what the peer sent, which is not the chain
        # that was verified. See the README on certificate signature scope.
        certificates = leaf ? [peer_cert(socket)].compact : peer_cert_chain(socket)
        verdict = Gem::PqTlsPolicy::CertificateSignature.evaluate(certificates, config)

        if config.cert_signature_trace?
          say "[rubygems:tls] host=#{hostname} cert_signature_scope=#{verdict.scope} " \
            "cert_signature_algorithms=#{verdict.algorithms.inspect} cert_pq=#{verdict.compliant?} " \
            "cert_signature_source=#{leaf ? 'peer_cert' : 'peer_sent'} " \
            "authenticated=#{authentication.value}#{local_port_field(socket)}"
        end

        return unless config.cert_signature_pq_required? && !verdict.compliant?

        "RubyGems gem-server TLS certificate signature policy violation: " \
          "host=#{hostname.inspect} scope=#{config.cert_signature_scope} " \
          "observed=#{verdict.algorithms.join(',')}; " \
          "allowed=#{config.allowed_cert_signature_algorithms.join(',')}"
      end

      def net_http_ssl_socket(http)
        buffered = http.instance_variable_get(:@socket)
        return buffered.io if buffered.respond_to?(:io)

        buffered
      end

      # Lets a server-side record be matched to this line.
      def local_port_field(socket)
        io = socket.respond_to?(:to_io) ? socket.to_io : socket
        " local_port=#{io.local_address.ip_port}"
      rescue StandardError
        ""
      end

      def peer_cert(socket)
        socket.respond_to?(:peer_cert) ? socket.peer_cert : nil
      end

      # The certificates the peer sent, in its order. A resumed session has
      # none, only the peer certificate.
      def peer_cert_chain(socket)
        chain = socket.respond_to?(:peer_cert_chain) ? socket.peer_cert_chain : nil
        return chain unless Array(chain).empty?

        [peer_cert(socket)].compact
      end

      def safe_ssl_version(socket)
        socket&.ssl_version || "unknown"
      rescue StandardError
        "unknown"
      end

      def safe_cipher_name(socket)
        socket&.cipher&.first || "unknown"
      rescue StandardError
        "unknown"
      end
    end
  end
end
