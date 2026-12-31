# frozen_string_literal: true

# One scenario, one JSON line. The same server is used for the released gem's
# hook (MODE=gem, stock RubyGems, policy from the environment) and for this
# PoC (MODE=poc, patched RubyGems, policy passed to the constructor).
#   ruby experiments/compare_gem.rb <scenario>      see experiments/compare_gem.sh

require "json"
require "tmpdir"
require_relative "../test/support/pki"
require_relative "../test/support/tls_server"

ML_DSA_44 = "2.16.840.1.101.3.4.3.17"
group_rule = { "allowed_groups" => ["X25519MLKEM768"], "on_mismatch" => "reject", "on_unavailable" => "reject" }
sig_rule = lambda do |scope|
  { "allowed_algorithms" => [ML_DSA_44], "scope" => scope, "on_mismatch" => "reject", "on_unavailable" => "reject" }
end
pki = PoCPKI.chain
unrelated = PoCPKI.chain(root_alg: "ML-DSA-44", name: "unrelated")

SCENARIOS = {
  "pq-group" => [{}, { "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required" }, { "key_exchange" => group_rule }],
  "classic-group" => [{ groups: "X25519" }, { "RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY" => "pq_required" },
                      { "key_exchange" => group_rule }],
  "rsa-leaf" => [{}, { "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_required" },
                 { "certificate_signature" => sig_rule["leaf"] }],
  # The server appends a certificate that is not part of its chain.
  "chain_any-with-unrelated-certificate" => [
    { extra_chain: [pki.intermediate, unrelated.intermediate] },
    { "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY" => "pq_required", "RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE" => "chain_any" },
    { "certificate_signature" => sig_rule["chain_any"] },
  ],
}.freeze

name = ARGV.fetch(0)
server_options, env, rules = SCENARIOS.fetch(name)
server = PoCTLSServer.new(chain: pki, routes: { "/ok" => [200, {}, "ok"] }, **server_options)
ca = File.join(Dir.mktmpdir, "root.pem")
File.write(ca, pki.root.to_pem)

options = {}
if ENV["MODE"] == "gem"
  ENV.update(env)
  require ENV.fetch("GEM_PLUGIN") # lib/rubygems_plugin.rb of the released gem
else
  require "rubygems/tls_policy"
  options[:tls_policy] = Gem::TLSPolicy.new({ "version" => 1 }.merge(rules))
end
require "rubygems/remote_fetcher"
Gem.configuration.ssl_ca_cert = ca

outcome = begin
  Gem::RemoteFetcher.new(:no_proxy, nil, {}, **options).fetch_path(server.url("/ok"))
rescue StandardError, SecurityError => e
  e.class.name
end
sleep 0.1
puts JSON.generate(scenario: name, mode: ENV["MODE"], outcome: outcome,
                   handshakes: server.handshakes.size, origin_requests: server.requests.size)
