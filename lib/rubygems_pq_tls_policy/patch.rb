# frozen_string_literal: true

module Gem
  module PqTlsPolicy
    module PerConnectionCheck
      def connect
        # Prepending and per-object extension can both put this module in the
        # ancestors; only the outermost call checks.
        return super if defined?(@pq_tls_policy_connecting) && @pq_tls_policy_connecting

        begin
          @pq_tls_policy_connecting = true
          result = super
          # A prepend on Gem::Net::HTTP also sees plain HTTP connections.
          Gem::PqTlsPolicy.check_net_http_connection!(self) if !respond_to?(:use_ssl?) || use_ssl?
          result
        rescue Gem::PqTlsPolicy::Error
          Gem::PqTlsPolicy.skip_bundler_issue_template
          close_pq_tls_policy_socket
          raise
        ensure
          @pq_tls_policy_connecting = false
        end
      end

      private :connect

      def close_pq_tls_policy_socket
        socket = instance_variable_get(:@socket)
        socket.close if socket.respond_to?(:close)
        instance_variable_set(:@socket, nil)
      rescue StandardError
        nil
      end

      private :close_pq_tls_policy_socket
    end

    module RequestHTTPSPoolPatch
      private

      def setup_connection(connection)
        connection = Gem::Request.configure_connection_for_https(connection, @cert_files)
        Gem::PqTlsPolicy.extend_net_http_connection!(connection)
        Gem::Request::HTTPPool.instance_method(:setup_connection).bind_call(self, connection)
      end
    end
  end
end
