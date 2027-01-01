# frozen_string_literal: true

# Checks, without network, that the request paths of this RubyGems and of one
# Bundler pass through the policy hook. A standalone program:
#
#   ruby probe.rb --dir DIR [--bundler LIBDIR]
#
# DIR is an empty scratch directory, which the caller makes and removes.
#
# It prints "name<TAB>value" lines. A path is "reached" when the hook was called and
# no socket or name lookup was attempted; the hook raises before a connection
# is opened. Anything else means the path is not known to be covered. It
# replaces methods of its own process only, so run it as a separate process.

require "socket"

module Gem
  module PqTlsPolicy
    module Probe
      # Thrown rather than raised: Bundler retries after any exception.
      STOP = :pq_tls_probe_stop

      HOST = "probe.invalid"
      URL = "https://#{HOST}/"

      class << self
        def events
          @events ||= []
        end

        def stop!(event)
          events << event
          throw STOP
        end

        def run(bundler_lib)
          require_relative "../rubygems_pq_tls_policy"
          require "rubygems/remote_fetcher"
          Gem::PqTlsPolicy.install_hook!
          Gem::PqTlsPolicy.define_singleton_method(:before_connect!) { |_http| Probe.stop!("hook") }
          block_sockets

          result = { "rubygems" => Gem::VERSION }
          paths = { "rubygems_fetch" => -> { Gem::RemoteFetcher.fetcher.fetch_path(Gem::URI("#{URL}probe")) } }
          if bundler_lib
            $LOAD_PATH.unshift(bundler_lib)
            require "bundler"
            result["bundler"] = ::Bundler::VERSION
            result["bundler_lib"] = File.realpath(Gem::PqTlsPolicy::RuntimeProbe.loaded_bundler_lib)
            paths["bundler_metadata"] = -> { bundler_metadata }
            paths["bundler_download"] = -> { bundler_download }
          end
          result.merge(paths.transform_values { |path| observe(path) })
        end

        private

        def observe(path)
          events.clear
          outcome = catch(STOP) do
            path.call
            "returned"
          rescue ::Exception => e # rubocop:disable Lint/RescueException
            e.class.name
          end
          return "reached" if !events.empty? && events.all?("hook")

          events.find { |event| event != "hook" } || "no connection: #{outcome}"
        end

        def bundler_remote
          ::Bundler::Source::Rubygems::Remote.new(Gem::URI(URL))
        end

        def bundler_metadata
          source = ::Bundler::Source::Rubygems.new("remotes" => [URL])
          ::Bundler::Fetcher.new(bundler_remote).specs_with_retry(["probe"], source)
        end

        def bundler_download
          remote = bundler_remote
          spec = Gem::Specification.new("probe", "1.0.0")
          spec.define_singleton_method(:remote) { remote }
          download = ::Bundler.rubygems.method(:download_gem)
          arguments = [spec, Gem::URI(URL), Dir.pwd]
          arguments << ::Bundler::Fetcher.new(remote).gem_remote_fetcher if download.arity == 4
          download.call(*arguments)
        end

        def block_sockets
          block(TCPSocket.singleton_class, :new, :open)
          block(UDPSocket.singleton_class, :new, :open)
          block(Socket.singleton_class, :tcp, :getaddrinfo)
          block(Addrinfo.singleton_class, :getaddrinfo, :foreach, :tcp)
          block(IPSocket.singleton_class, :getaddress)
          block(Socket, :connect, :connect_nonblock)
        end

        def block(target, *names)
          guard = Module.new do
            names.each do |name|
              next unless target.method_defined?(name) || target.private_method_defined?(name)

              define_method(name) { |*, **| Probe.stop!("opened a socket or resolved a name with #{name}") }
            end
          end
          target.prepend(guard)
        end
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  abort "usage: ruby probe.rb --dir DIR [--bundler LIBDIR]" unless ARGV[0] == "--dir" && ARGV[1]

  dir = ARGV[1]
  bundler_lib = ARGV[3] if ARGV[2] == "--bundler"
  # Nothing of the caller's configuration: no proxy, settings or gemrc.
  ENV.delete_if { |name, _| name.match?(/\A(BUNDLE|RUBYGEMS_GEM_SERVER_TLS_)|_proxy\z/i) }
  ENV.update("HOME" => dir, "GEMRC" => File::NULL, "BUNDLE_USER_HOME" => "#{dir}/bundle",
    "BUNDLE_GEMFILE" => "#{dir}/Gemfile", "BUNDLE_APP_CONFIG" => "#{dir}/.bundle")
  File.write("#{dir}/Gemfile", "")
  # What RubyGems or Bundler print while being probed goes to standard error.
  report = $stdout.dup
  $stdout.reopen($stderr)
  Dir.chdir(dir) { Gem::PqTlsPolicy::Probe.run(bundler_lib).each { |name, value| report.puts "#{name}\t#{value}" } }
end
