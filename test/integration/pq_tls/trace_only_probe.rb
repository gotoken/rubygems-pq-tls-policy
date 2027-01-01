# frozen_string_literal: true

# One HTTPS request through Gem::Net::HTTP to a server in this process, with
# the plugin configured by the environment. The trace goes to stderr.
require "openssl"
require "socket"
require "rubygems/request"
require "rubygems_plugin"

key = OpenSSL::PKey::RSA.new(2048)
cert = OpenSSL::X509::Certificate.new
cert.version = 2
cert.serial = 1
cert.subject = cert.issuer = OpenSSL::X509::Name.parse("/CN=127.0.0.1")
cert.public_key = key.public_key
cert.not_before = Time.now - 60
cert.not_after = Time.now + 3600
factory = OpenSSL::X509::ExtensionFactory.new(cert, cert)
cert.add_extension(factory.create_extension("subjectAltName", "IP:127.0.0.1"))
cert.sign(key, OpenSSL::Digest::SHA256.new)

context = OpenSSL::SSL::SSLContext.new
context.cert = cert
context.key = key
tcp = TCPServer.new("127.0.0.1", 0)
server = OpenSSL::SSL::SSLServer.new(tcp, context)
thread = Thread.new do
  client = server.accept
  nil until ["\r\n", nil].include?(client.gets)
  client.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
  client.close
end

http = Gem::Net::HTTP.new("127.0.0.1", tcp.addr[1], nil)
http.use_ssl = true
http.cert_store = OpenSSL::X509::Store.new
http.cert_store.add_cert(cert)
http.verify_mode = OpenSSL::SSL::VERIFY_PEER
abort "request failed" unless http.start { http.get("/").body } == "ok"
thread.join
puts "request succeeded"
