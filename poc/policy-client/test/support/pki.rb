# frozen_string_literal: true

require "openssl"

# Throwaway certificates for localhost tests: root -> intermediate -> leaf.
module PoCPKI
  module_function

  def key(alg)
    case alg
    when :rsa then OpenSSL::PKey::RSA.new(2048)
    when :ec then OpenSSL::PKey::EC.generate("prime256v1")
    else OpenSSL::PKey.generate_key(alg.to_s) # e.g. "ML-DSA-44"
    end
  end

  def digest_for(key)
    key.is_a?(OpenSSL::PKey::RSA) || key.is_a?(OpenSSL::PKey::EC) ? "SHA256" : nil
  end

  def cert(subject, key, issuer: nil, issuer_key: nil, ca: false, san: "DNS:localhost,IP:127.0.0.1")
    c = OpenSSL::X509::Certificate.new
    c.version = 2
    c.serial = rand(1 << 62)
    c.subject = OpenSSL::X509::Name.parse("/CN=#{subject}")
    c.issuer = issuer ? issuer.subject : c.subject
    c.public_key = key
    c.not_before = Time.now - 3600
    c.not_after = Time.now + 86_400
    ef = OpenSSL::X509::ExtensionFactory.new
    ef.subject_certificate = c
    ef.issuer_certificate = issuer || c
    c.add_extension(ef.create_extension("basicConstraints", ca ? "CA:TRUE" : "CA:FALSE", true))
    c.add_extension(ef.create_extension("keyUsage", ca ? "keyCertSign,cRLSign" : "digitalSignature", true))
    c.add_extension(ef.create_extension("subjectKeyIdentifier", "hash"))
    c.add_extension(ef.create_extension("subjectAltName", san)) unless ca
    signer = issuer_key || key
    c.sign(signer, digest_for(signer))
    c
  end

  Chain = Struct.new(:root, :root_key, :intermediate, :intermediate_key, :leaf, :leaf_key)

  # Each *_alg is the key type of that certificate, so the signature on a
  # certificate is made with its issuer's algorithm.
  def chain(root_alg: :rsa, intermediate_alg: :rsa, leaf_alg: :rsa, name: "poc", san: "DNS:localhost,IP:127.0.0.1")
    rk = key(root_alg)
    root = cert("#{name} root", rk, ca: true)
    ik = key(intermediate_alg)
    inter = cert("#{name} intermediate", ik, issuer: root, issuer_key: rk, ca: true)
    lk = key(leaf_alg)
    leaf = cert("localhost", lk, issuer: inter, issuer_key: ik, san: san)
    Chain.new(root, rk, inter, ik, leaf, lk)
  end
end
