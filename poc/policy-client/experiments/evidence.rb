# frozen_string_literal: true

# What can a client observe after a handshake? Run on CRuby with OpenSSL 3.5:
#   ruby experiments/evidence.rb
# Prints JSON lines. Used for the "Evidence" section of the README.

require "json"
require_relative "../test/support/pki"
require_relative "../test/support/tls_server"

def observe(sock, verified)
  chain = sock.peer_cert_chain
  {
    version: sock.ssl_version,
    resumed: sock.session_reused?,
    group: (sock.respond_to?(:group) ? sock.group : "no API"),
    peer_sigalg: (sock.respond_to?(:peer_sigalg) ? sock.peer_sigalg : "no API"),
    peer_cert: sock.peer_cert&.subject.to_s,
    peer_cert_chain: chain&.map {|c| c.subject.to_s },
    verified_chain_from_callback: verified.map {|c| c.subject.to_s },
  }
end

def connect(server, store, session: nil, max_version: nil)
  verified = []
  ctx = OpenSSL::SSL::SSLContext.new
  ctx.verify_mode = OpenSSL::SSL::VERIFY_PEER
  ctx.cert_store = store
  ctx.max_version = max_version if max_version
  ctx.session_cache_mode = OpenSSL::SSL::SSLContext::SESSION_CACHE_CLIENT |
                           OpenSSL::SSL::SSLContext::SESSION_CACHE_NO_INTERNAL_STORE
  new_session = nil
  ctx.session_new_cb = proc {|_s, sess| new_session = sess }
  # The store context holds the chain OpenSSL built; at depth 0 with
  # preverify_ok it is the complete verified chain.
  ctx.verify_callback = proc do |ok, sctx|
    verified.replace(sctx.chain) if ok && sctx.error_depth.zero?
    ok
  end
  sock = OpenSSL::SSL::SSLSocket.new(TCPSocket.new("127.0.0.1", server.port), ctx)
  sock.hostname = "localhost"
  sock.sync_close = true
  sock.session = session if session
  sock.connect
  sock.post_connection_check("localhost")
  sock.write("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
  sock.readpartial(4096) # lets a TLS 1.3 NewSessionTicket arrive
  out = observe(sock, verified)
  sock.close
  [out, new_session || sock.session]
end

def store_with(*certs)
  OpenSSL::X509::Store.new.tap {|s| certs.each {|c| s.add_cert(c) } }
end

puts JSON.generate(openssl: OpenSSL::OPENSSL_LIBRARY_VERSION, openssl_gem: OpenSSL::VERSION, ruby: RUBY_DESCRIPTION,
                   verified_chain_api: OpenSSL::SSL::SSLSocket.method_defined?(:verified_chain))

pki = PoCPKI.chain
other = PoCPKI.chain(name: "unrelated")
routes = { "/" => [200, {}, "ok"] }

{ "TLSv1.3" => nil, "TLSv1.2" => :TLS1_2 }.each do |label, max|
  server = PoCTLSServer.new(chain: pki, routes: routes)
  first, session = connect(server, store_with(pki.root), max_version: max)
  puts JSON.generate(case: "#{label} full handshake", **first)
  second, = connect(server, store_with(pki.root), session: session, max_version: max)
  puts JSON.generate(case: "#{label} resumed", **second)
  server.close
end

# The server sends an unrelated certificate after its own chain.
server = PoCTLSServer.new(chain: pki, extra_chain: [pki.intermediate, other.intermediate], routes: routes)
r, = connect(server, store_with(pki.root))
puts JSON.generate(case: "peer sends an extra unrelated certificate", **r)
server.close

# The server sends only its leaf; the client has the intermediate locally.
server = PoCTLSServer.new(chain: pki, extra_chain: [], routes: routes)
r, = connect(server, store_with(pki.root, pki.intermediate))
puts JSON.generate(case: "peer sends leaf only, intermediate is local", **r)
server.close

# The client trusts the intermediate directly, so the root is never used.
server = PoCTLSServer.new(chain: pki, extra_chain: [pki.intermediate, pki.root], routes: routes)
ctx_store = store_with(pki.intermediate)
ctx_store.flags = OpenSSL::X509::V_FLAG_PARTIAL_CHAIN
r, = connect(server, ctx_store)
puts JSON.generate(case: "peer sends leaf+intermediate+root, client trusts intermediate (partial chain)", **r)
server.close

# ML-DSA leaf key under a classic chain: the CertificateVerify signature is
# ML-DSA although every certificate signature in the chain is RSA.
begin
  mixed = PoCPKI.chain(leaf_alg: "ML-DSA-44")
  server = PoCTLSServer.new(chain: mixed, routes: routes)
  r, = connect(server, store_with(mixed.root))
  sigs = [mixed.leaf, mixed.intermediate].map(&:signature_algorithm)
  puts JSON.generate(case: "ML-DSA leaf key, RSA-signed certificates", certificate_signatures: sigs, **r)
  server.close
  # The reverse: an RSA leaf key in a chain signed with ML-DSA.
  rev = PoCPKI.chain(root_alg: "ML-DSA-44", intermediate_alg: "ML-DSA-44", leaf_alg: :rsa)
  server = PoCTLSServer.new(chain: rev, routes: routes)
  r, = connect(server, store_with(rev.root))
  sigs = [rev.leaf, rev.intermediate].map(&:signature_algorithm)
  puts JSON.generate(case: "RSA leaf key, ML-DSA-signed certificates", certificate_signatures: sigs, **r)
  server.close
rescue StandardError => e
  puts JSON.generate(case: "ML-DSA", error: "#{e.class}: #{e.message}")
end
