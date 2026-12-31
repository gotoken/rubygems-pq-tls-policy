# frozen_string_literal: true

# Prints what one HTTPS fetch loads, for comparing an unpatched and a patched
# tree. With POLICY=1 the caller builds and passes a policy.
#   ruby --disable-gems -I <rubygems>/lib -r rubygems experiments/loaded_features.rb

before = $LOADED_FEATURES.dup
require_relative "../test/support/pki"
require_relative "../test/support/tls_server"
require "rubygems/remote_fetcher"
require "tmpdir"

pki = PoCPKI.chain
server = PoCTLSServer.new(chain: pki, routes: { "/ok" => [200, {}, "ok"] })
ca = File.join(Dir.mktmpdir, "root.pem")
File.write(ca, pki.root.to_pem)
Gem.configuration.ssl_ca_cert = ca

options = {}
if ENV["POLICY"]
  require "rubygems/tls_policy"
  options[:tls_policy] = Gem::TLSPolicy.new("version" => 1, "key_exchange" => {
    "allowed_groups" => ["X25519MLKEM768"], "on_mismatch" => "report", "on_unavailable" => "report"
  })
end
fetcher = Gem::RemoteFetcher.new(:no_proxy, nil, {}, **options)
abort "fetch failed" unless fetcher.fetch_path(server.url("/ok")) == "ok"

lib = $LOAD_PATH.first
puts(($LOADED_FEATURES - before).map {|f| f.delete_prefix("#{lib}/") }.sort)
puts "modules: #{ObjectSpace.each_object(Module).count}"
