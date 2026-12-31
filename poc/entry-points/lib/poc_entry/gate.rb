# frozen_string_literal: true

# The one place where requirements meet a connection. Loaded at startup, so it
# requires nothing: no RubyGems, OpenSSL, parser or gem.
module PocEntry
  # Not a StandardError, so that no `rescue => e` on the way (Bundler's
  # self-install, the plugin loader, its bug report template) swallows it.
  class Refused < SystemExit
    def initialize(message)
      super(1, message)
    end
  end

  module Gate
    NAME = Module.instance_method(:name)

    @lock = Thread::Mutex.new
    @pending = []
    @failure = nil
    @watch = nil

    class << self
      # Set when a client is chosen, at the first connection.
      attr_accessor :client, :required
      # Set by the applications only; see Application.
      attr_accessor :prepare

      # +resolve+ runs once, before the first connection is opened.
      def defer(&resolve)
        @pending << resolve
        arm
      end

      def arm
        return hook(Gem::Net::HTTP) if defined?(Gem::Net::HTTP)

        @watch ||= TracePoint.new(:class) do |tp|
          hook(tp.self) if NAME.bind_call(tp.self) == "Gem::Net::HTTP"
        end.tap(&:enable)
      end

      def hook(http)
        http.prepend(Hook) unless http <= Hook
        @watch&.disable
      end

      # Any failure is kept: every later connection is refused too.
      def settle
        @lock.synchronize do
          raise @failure if @failure

          begin
            @pending.shift.call until @pending.empty?
          rescue Exception => e # rubocop:disable Lint/RescueException
            @failure = Refused.new("[tls-policy] refused before connecting: #{e.message}")
            warn @failure.message
            raise @failure
          end
        end
      end

      def before(http)
        settle
        if http.use_ssl?
          prepare&.call(http)
          client&.prepare(http)
        elsif required
          message = "[tls-policy] refused: plain HTTP to #{http.address}:#{http.port} under a required policy"
          warn message
          raise Refused, message
        end
      end
    end

    module Hook
      private

      def connect
        Gate.before(self)
        begin
          super
          Gate.client&.verify(self, @socket.io) if use_ssl?
        rescue Exception # rubocop:disable Lint/RescueException
          # net-http closes only for a StandardError; a violation is not one.
          @socket.close if @socket && !@socket.closed?
          raise
        end
      end
    end
  end
end
