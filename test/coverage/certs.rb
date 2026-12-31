# frozen_string_literal: true

require "fileutils"
require "openssl"

# A throwaway CA and one server certificate valid for every fixture name.
module CoverageCerts
  NAMES = %w[rubygems.org index.rubygems.org gems.test other.test downloads.test localhost].freeze

  # algorithm: "EC" (default) or an ML-DSA name such as "ML-DSA-44".
  def self.generate(dir, algorithm = "EC")
    FileUtils.mkdir_p(dir)
    ca_key = key(algorithm)
    ca = certificate("/CN=coverage fixture CA", ca_key, nil, ca_key, algorithm,
      "basicConstraints" => "critical,CA:TRUE", "keyUsage" => "critical,keyCertSign,cRLSign",
      "subjectKeyIdentifier" => "hash")
    leaf_key = key(algorithm)
    san = (NAMES.map { |name| "DNS:#{name}" } + ["IP:127.0.0.1"]).join(",")
    leaf = certificate("/CN=coverage fixture server", leaf_key, ca, ca_key, algorithm,
      "basicConstraints" => "critical,CA:FALSE", "keyUsage" => "critical,digitalSignature",
      "extendedKeyUsage" => "serverAuth", "subjectAltName" => san,
      "authorityKeyIdentifier" => "keyid")

    paths = { "ca" => "#{dir}/ca.crt", "cert" => "#{dir}/server.crt", "key" => "#{dir}/server.key" }
    File.write(paths["ca"], ca.to_pem)
    File.write(paths["cert"], leaf.to_pem)
    File.write(paths["key"], leaf_key.private_to_pem)
    paths
  end

  def self.key(algorithm)
    algorithm == "EC" ? OpenSSL::PKey::EC.generate("prime256v1") : OpenSSL::PKey.generate_key(algorithm)
  end

  def self.certificate(subject, key, issuer, issuer_key, algorithm, extensions)
    cert = OpenSSL::X509::Certificate.new
    cert.version = 2
    cert.serial = rand(1..2**62)
    cert.subject = OpenSSL::X509::Name.parse(subject)
    cert.issuer = issuer ? issuer.subject : cert.subject
    cert.public_key = key
    cert.not_before = Time.now - 3600
    cert.not_after = Time.now + 86_400
    factory = OpenSSL::X509::ExtensionFactory.new(issuer || cert, cert)
    extensions.each { |name, value| cert.add_extension(factory.create_extension(name, value)) }
    cert.sign(issuer_key, algorithm == "EC" ? "SHA256" : nil)
  end
  private_class_method :key, :certificate
end
