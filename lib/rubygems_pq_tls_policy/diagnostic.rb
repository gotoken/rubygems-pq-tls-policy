# frozen_string_literal: true

module Gem
  module PqTlsPolicy
    module Diagnostic
      module_function

      def report(io = $stdout)
        require "openssl"
        require "rubygems/request"

        io.puts "ruby=#{RUBY_DESCRIPTION}"
        io.puts "engine=#{defined?(RUBY_ENGINE) ? RUBY_ENGINE : 'ruby'}"
        io.puts "openssl=#{defined?(OpenSSL::OPENSSL_VERSION) ? OpenSSL::OPENSSL_VERSION : 'unavailable'}"
        io.puts "openssl_library=#{defined?(OpenSSL::OPENSSL_LIBRARY_VERSION) ? OpenSSL::OPENSSL_LIBRARY_VERSION : 'unavailable'}"

        socket = defined?(OpenSSL::SSL::SSLSocket) ? OpenSSL::SSL::SSLSocket : nil
        context = defined?(OpenSSL::SSL::SSLContext) ? OpenSSL::SSL::SSLContext.new : nil
        https_pool = defined?(Gem::Request::HTTPSPool) ? Gem::Request::HTTPSPool : nil
        http_pool = defined?(Gem::Request::HTTPPool) ? Gem::Request::HTTPPool : nil

        io.puts "sslsocket=#{socket ? 'available' : 'unavailable'}"
        io.puts "group=#{socket&.method_defined?(:group) ? 'available' : 'unavailable'}"
        io.puts "rubygems_https_pool=#{https_pool&.private_method_defined?(:setup_connection) ? 'available' : 'unavailable'}"
        io.puts "rubygems_http_pool=#{http_pool&.private_method_defined?(:setup_connection) ? 'available' : 'unavailable'}"
        io.puts "ssl_context_groups_setter=#{context&.respond_to?(:groups=) ? 'available' : 'unavailable'}"

        # Same check as enabling the policy, so both lines below always agree.
        key_exchange_error = runtime_error(Config::POLICY_ENV => "pq_required")
        io.puts "pq_tls_policy_runtime=#{key_exchange_error ? 'unavailable' : 'available'}"

        io.puts "peer_sigalg=#{socket&.method_defined?(:peer_sigalg) ? 'available' : 'unavailable'}"
        io.puts "gem_net_http=#{gem_net_http}"
        io.puts "rubygems=#{Gem::VERSION}"
        bundler = default_bundler_version
        io.puts "bundler=#{bundler}" if bundler
        report_policy(io, "key_exchange_policy", key_exchange_error)
        report_policy(io, "certificate_signature_policy",
          runtime_error(Config::CERT_SIGNATURE_POLICY_ENV => "pq_observe"))

        true
      rescue ::LoadError => e # not Gem::LoadError
        io.puts "openssl=unavailable"
        io.puts "error=#{e.class}: #{e.message}"
        false
      end

      def gem_net_http
        return "vendored" if Gem::PqTlsPolicy.send(:vendored_net_http)

        defined?(Gem::Net::HTTP) || defined?(::Net::HTTP) ? "shared" : "unavailable"
      end

      # Reads the default gem's specification without loading Bundler.
      def default_bundler_version
        spec = Gem::Specification.find_all_by_name("bundler").find(&:default_gem?)
        spec&.version&.to_s
      rescue StandardError
        nil
      end

      # Why the policy configured by env cannot be enabled, or nil.
      def runtime_error(env)
        Gem::PqTlsPolicy.validate_runtime!(Config.new(env))
        nil
      rescue UnsupportedRuntime => e
        e.message
      end

      def report_policy(io, name, error)
        io.puts "#{name}=#{error ? 'unavailable' : 'available'}"
        io.puts "#{name}_reason=#{error}" if error
      end
    end
  end
end
