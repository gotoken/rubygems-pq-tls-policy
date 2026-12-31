# frozen_string_literal: true

# Run with a patched RubyGems tree first in the load path:
#   ruby --disable-gems -I <rubygems>/lib -r rubygems test/all.rb

require "minitest/autorun"
require "json"
require "tmpdir"
require "rubygems/remote_fetcher"
require "rubygems/tls_policy"
require_relative "support/pki"
require_relative "support/tls_server"
require_relative "support/connect_proxy"

module PoCHelper
  PQ_GROUP = "X25519MLKEM768"
  CLASSIC_GROUP = "X25519"
  ML_DSA_44 = "2.16.840.1.101.3.4.3.17"
  RSA_SHA256 = "1.2.840.113549.1.1.11"
  ROUTES = { "/ok" => [200, {}, "ok"] }.freeze

  PKI = PoCPKI.chain
  CA_DIR = Dir.mktmpdir("poc-ca")
  CA_FILE = File.join(CA_DIR, "root.pem")
  File.write(CA_FILE, PKI.root.to_pem)
  Minitest.after_run { FileUtils.rm_rf(CA_DIR) }

  def self.pq_available?
    OpenSSL::SSL::SSLSocket.method_defined?(:group) && OpenSSL::OPENSSL_LIBRARY_VERSION >= "OpenSSL 3.5"
  end

  def setup
    @servers = []
    @saved_ca = Gem.configuration.ssl_ca_cert
    Gem.configuration.ssl_ca_cert = CA_FILE
  end

  def teardown
    @servers.each(&:close)
    Gem.configuration.ssl_ca_cert = @saved_ca
  end

  def server(**options)
    PoCTLSServer.new(chain: PKI, routes: ROUTES, **options).tap {|s| @servers << s }
  end

  def group_policy(group = PQ_GROUP, on_mismatch: "reject", on_unavailable: "reject")
    Gem::TLSPolicy.new("version" => 1, "key_exchange" => {
      "allowed_groups" => [group], "on_mismatch" => on_mismatch, "on_unavailable" => on_unavailable
    })
  end

  def signature_policy(oid, on_mismatch: "reject")
    Gem::TLSPolicy.new("version" => 1, "certificate_signature" => {
      "allowed_algorithms" => [oid], "on_mismatch" => on_mismatch, "on_unavailable" => "reject"
    })
  end

  def fetcher(policy = nil, proxy: :no_proxy, **options)
    Gem::RemoteFetcher.new(proxy, nil, {}, tls_policy: policy, **options)
  end

  # Statuses of the rules, without the authentication check that leads
  # every result.
  def statuses(result)
    result["checks"].to_h {|check| [check["rule"], check["status"]] }.except("authentication")
  end

  def check(result, rule)
    result["checks"].find {|c| c["rule"] == rule }
  end

  def skip_without_pq
    skip "needs SSLSocket#group and OpenSSL 3.5" unless PoCHelper.pq_available?
  end
end
