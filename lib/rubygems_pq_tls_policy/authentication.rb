# frozen_string_literal: true

module Gem
  module PqTlsPolicy
    # Whether the peer of a connection was authenticated: certificate chain
    # and hostname verification were both switched on and succeeded. A group
    # or a certificate observed on any other connection describes whoever
    # answered, not the gem server.
    module Authentication
      VERIFY_PEER = 1 # OpenSSL::SSL::VERIFY_PEER, without loading OpenSSL here
      VERIFIED = 0 # X509_V_OK

      # value is "true", "false" or "unknown"; reason says why it is not "true".
      State = Struct.new(:value, :reason) do
        def authenticated?
          value == "true"
        end
      end

      module_function

      def state(http, socket)
        context = socket.context
        mode = context.verify_mode
        unless mode.is_a?(Integer) && (mode & VERIFY_PEER) != 0
          return State.new("false", "certificate verification is switched off")
        end
        # Asked of the client object: net-http clears the context's flag for
        # an IP address and still checks the certificate against the address.
        if http.respond_to?(:verify_hostname) && http.verify_hostname == false
          return State.new("false", "hostname verification is switched off")
        end

        # A session first accepted without verification can be resumed with
        # verification on; only this result shows that the chain did not verify.
        result = socket.verify_result
        return State.new("false", "certificate verification failed (verify_result=#{result})") unless result == VERIFIED

        # A callback can accept a certificate that failed and clear the result.
        if foreign_callback?(context.verify_callback)
          return State.new("unknown", "a verify_callback that is not RubyGems' own decided the verification")
        end

        State.new("true", nil)
      rescue StandardError, NotImplementedError => e
        State.new("unknown", "the verification state is not available (#{e.class})")
      end

      # RubyGems installs a callback that reports a failure and returns the
      # result unchanged (Gem::Request.configure_connection_for_https).
      def foreign_callback?(callback)
        return false if callback.nil?

        file = callback.respond_to?(:source_location) ? Array(callback.source_location).first.to_s : ""
        !file.end_with?("/rubygems/request.rb")
      end
    end
  end
end
