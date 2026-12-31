# frozen_string_literal: true

# Minimal static HTTPS server with keep-alive for the fixture repository.
#   ruby https_server.rb FIXTURE_DIR PORT [LOG [GROUPS]]
require "openssl"
require "socket"

dir, port, log, groups = ARGV
context = OpenSSL::SSL::SSLContext.new
context.add_certificate(OpenSSL::X509::Certificate.new(File.read("#{dir}/server.pem")),
                        OpenSSL::PKey.read(File.read("#{dir}/server.key")))
context.groups = groups if groups
server = TCPServer.new("127.0.0.1", Integer(port))
log = log ? File.open(log, "a") : $stderr
log.sync = true
File.write("#{dir}/ready-#{port}", "")

loop do
  Thread.new(server.accept) do |tcp|
    ssl = OpenSSL::SSL::SSLSocket.new(tcp, context)
    ssl.sync_close = true
    ssl.accept
    log.puts "handshake"
    while (request = ssl.gets)
      nil until ssl.gets.to_s.strip.empty?
      verb, target, = request.split
      path = File.expand_path("#{dir}/repo#{target.split('?').first}")
      found = path.start_with?("#{dir}/repo/") && File.file?(path)
      body = found ? File.binread(path) : "not found"
      log.puts "request #{verb} #{target.split('?').first} #{found ? 200 : 404}"
      ssl.write("HTTP/1.1 #{found ? '200 OK' : '404 Not Found'}\r\nContent-Length: #{body.bytesize}\r\n\r\n")
      ssl.write(body) unless verb == "HEAD"
    end
  rescue OpenSSL::SSL::SSLError, SystemCallError, IOError
    log.puts "connection closed with error"
  ensure
    ssl&.close
  end
end
