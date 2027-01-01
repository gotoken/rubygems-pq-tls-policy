#!/usr/bin/env ruby
# frozen_string_literal: true

# Usage: patch_bundler.rb BUNDLER.gem VARIANT OUTDIR [VERSION]
# Builds a copy of Bundler 4.1.x, renumbered, that leaves the policy hook in
# one of several ways, to see what probe.rb and the launcher make of it.

require "fileutils"
require "rubygems/package"

source, variant, out, version = ARGV
version ||= "4.1.5"
dir = File.join(File.expand_path(out), "src")
FileUtils.mkdir_p(dir)
package = Gem::Package.new(source)
package.extract_files(dir)

edit = lambda do |file, from, to|
  path = "#{dir}/lib/bundler/#{file}"
  text = File.read(path)
  abort "#{file}: #{from.inspect} not found" unless text.include?(from)
  File.write(path, text.sub(from) { to })
end

edit.call("version.rb", "VERSION = \"#{package.spec.version}\"", "VERSION = \"#{version}\"")

REQUEST = "        connections.request(uri, headers)\n"
# Requests with ::Net::HTTP and hands back a Gem::Net response.
OUTSIDE = <<~RUBY
  require "net/http"
  require "socket"
  require "openssl"
  module Bundler
    def self.outside_get(uri, headers = {})
      reply = ::Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.get(uri.request_uri, headers.compact) }
      wrap_reply(reply.code, reply.message, reply.to_hash.transform_values { |v| v.join(", ") }, reply.body)
    end

    def self.wrap_reply(code, message, headers, body)
      reply = Gem::Net::HTTPResponse::CODE_TO_OBJ.fetch(code).new("1.1", code, message)
      headers.each { |name, value| reply[name] = value }
      reply.instance_variable_set(:@body, body)
      reply.instance_variable_set(:@read, true)
      reply
    end

    # TLS and HTTP by hand, without Net::HTTP#connect.
    def self.raw_get(uri)
      context = OpenSSL::SSL::SSLContext.new
      context.set_params
      socket = OpenSSL::SSL::SSLSocket.new(TCPSocket.new(uri.host, uri.port), context)
      socket.hostname = uri.host
      socket.sync_close = true
      socket.connect
      socket.post_connection_check(uri.host)
      socket.write("GET \#{uri.request_uri} HTTP/1.0\\r\\nHost: \#{uri.host}\\r\\n\\r\\n")
      status = socket.gets("\\r\\n")
      fields = {}
      while (line = socket.gets("\\r\\n").chomp) != ""
        name, value = line.split(": ", 2)
        fields[name.downcase] = value
      end
      body = socket.read(fields.fetch("content-length").to_i)
      socket.close
      wrap_reply(status.split[1], "", fields, body)
    end
  end
RUBY

File.write("#{dir}/lib/bundler/outside.rb", OUTSIDE)
edit.call("fetcher/downloader.rb", "require \"rubygems/text\"\n", "require \"rubygems/text\"\nrequire_relative \"../outside\"\n")

case variant
when "net-http-metadata"
  edit.call("fetcher/downloader.rb", REQUEST, "        Bundler.outside_get(uri, headers)\n")
when "net-http-gemspec"
  # Only the gemspec fetch of the full index, which probe.rb does not call.
  edit.call("fetcher.rb", "          downloader.fetch(uri).body\n", "          Bundler.outside_get(uri).body\n")
when "swallow"
  edit.call("fetcher/downloader.rb", REQUEST, <<-RUBY)
        begin
          connections.request(uri, headers)
        rescue StandardError
          Bundler.wrap_reply("404", "", {}, "")
        end
  RUBY
when "swallow-fallback"
  edit.call("fetcher/downloader.rb", REQUEST, <<-RUBY)
        begin
          connections.request(uri, headers)
        rescue StandardError
          Bundler.outside_get(uri, headers)
        end
  RUBY
when "raw-tls"
  edit.call("fetcher/downloader.rb", REQUEST, "        Bundler.raw_get(uri)\n")
when "raw-tls-later"
  # Through the hook for the first request, by hand for the ones after it.
  edit.call("fetcher/downloader.rb", REQUEST, <<-RUBY)
        return Bundler.raw_get(uri) if uri.path.start_with?("/info/")

        connections.request(uri, headers)
  RUBY
when "none"
  nil
else
  abort "unknown variant #{variant}"
end

spec = package.spec.dup
spec.version = version
spec.files = Dir.chdir(dir) { Dir.glob("**/*", File::FNM_DOTMATCH).select { |f| File.file?(f) } }
Dir.chdir(dir) { Gem::Package.build(spec, true, false, "#{File.expand_path('..', dir)}/bundler-#{version}.gem") }
