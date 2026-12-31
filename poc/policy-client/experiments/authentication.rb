# frozen_string_literal: true

# Which signals tell a client that the peer was verified, with verification
# weakened in different ways and on resumed sessions? Prints JSON lines.
#   ruby experiments/authentication.rb

require "json"
require_relative "../test/support/pki"
require_relative "../test/support/tls_server"

def connect(server, store, host: "localhost", session: nil, max_version: nil, groups: nil,
            verify_mode: OpenSSL::SSL::VERIFY_PEER, verify_hostname: true, callback: nil)
  ctx = OpenSSL::SSL::SSLContext.new
  ctx.verify_mode = verify_mode
  ctx.verify_hostname = verify_hostname
  ctx.cert_store = store
  ctx.max_version = max_version if max_version
  ctx.groups = groups if groups && ctx.respond_to?(:groups=)
  ctx.verify_callback = callback if callback
  if ctx.respond_to?(:session_new_cb=) && !ctx.session_cache_mode.nil?
    ctx.session_cache_mode = OpenSSL::SSL::SSLContext::SESSION_CACHE_CLIENT |
                             OpenSSL::SSL::SSLContext::SESSION_CACHE_NO_INTERNAL_STORE
    new_session = nil
    ctx.session_new_cb = proc {|_s, sess| new_session = sess }
  end
  sock = OpenSSL::SSL::SSLSocket.new(TCPSocket.new("127.0.0.1", server.port), ctx)
  sock.hostname = host
  sock.sync_close = true
  sock.session = session if session
  sock.connect
  sock.write("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
  sock.readpartial(4096)
  identity = begin
    OpenSSL::SSL.verify_certificate_identity(sock.peer_cert, host)
  rescue StandardError => e
    e.class.name
  end
  out = {
    version: sock.ssl_version, resumed: sock.session_reused?,
    context_verify_peer: (sock.context.verify_mode.to_i & OpenSSL::SSL::VERIFY_PEER) != 0,
    verify_result: (sock.respond_to?(:verify_result) ? sock.verify_result : "no API"),
    identity_matches_host: identity,
    group: (sock.respond_to?(:group) ? sock.group : "no API"),
    peer_sigalg: (sock.respond_to?(:peer_sigalg) ? sock.peer_sigalg : "no API"),
  }
  sock.close
  [out, new_session || (sock.session rescue nil)]
rescue OpenSSL::SSL::SSLError => e
  [{ handshake_error: e.message[0, 80] }, nil]
end

def store_with(*certs)
  OpenSSL::X509::Store.new.tap {|s| certs.each {|c| s.add_cert(c) } }
end

def report(name, server, store, **options)
  first, session = connect(server, store, **options)
  puts JSON.generate(case: name, **first)
  return unless session
  second, = connect(server, store, session: session, **options)
  puts JSON.generate(case: "#{name}, resumed", **second)
end

puts JSON.generate(ruby: RUBY_DESCRIPTION, openssl: (OpenSSL::OPENSSL_LIBRARY_VERSION rescue nil), openssl_gem: OpenSSL::VERSION,
                   verified_chain_api: OpenSSL::SSL::SSLSocket.method_defined?(:verified_chain))

pki = PoCPKI.chain
other_name = PoCPKI.chain(san: "DNS:other.example")
routes = { "/" => [200, {}, "ok"] }
trusted = store_with(pki.root)
untrusted = store_with(PoCPKI.chain.root)
none = OpenSSL::SSL::VERIFY_NONE

{ "TLSv1.3" => nil, "TLSv1.2" => :TLS1_2 }.each do |label, max|
  server = PoCTLSServer.new(chain: pki, routes: routes, keep_alive: false)
  report("#{label} verified", server, trusted, max_version: max)
  report("#{label} untrusted chain, VERIFY_PEER", server, untrusted, max_version: max)
  report("#{label} untrusted chain, VERIFY_NONE", server, untrusted, max_version: max, verify_mode: none)
  report("#{label} trusted chain, VERIFY_NONE", server, trusted, max_version: max, verify_mode: none)
  report("#{label} untrusted chain, VERIFY_PEER, callback returns true", server, untrusted, max_version: max,
         callback: proc { true })
  server.close

  server = PoCTLSServer.new(chain: other_name, routes: routes, keep_alive: false)
  store = store_with(other_name.root)
  report("#{label} wrong host name, verify_hostname true", server, store, max_version: max)
  report("#{label} wrong host name, verify_hostname false", server, store, max_version: max, verify_hostname: false)
  server.close

  # Does the group of a resumed handshake come from this handshake? The
  # client offers a different group the second time.
  server = PoCTLSServer.new(chain: pki, routes: routes, keep_alive: false)
  offers = max ? ["X25519:P-256", "P-256"] : ["X25519MLKEM768:X25519", "X25519"]
  first, session = connect(server, trusted, max_version: max, groups: offers[0])
  second, = connect(server, trusted, max_version: max, groups: offers[1], session: session) if session
  puts JSON.generate(case: "#{label} groups offered: #{offers[0]}, then only #{offers[1]} on resumption",
                     first: first.slice(:resumed, :group), second: second&.slice(:resumed, :group),
                     server_saw: server.handshakes.map {|h| h.slice(:resumed, :group) })
  server.close
end
