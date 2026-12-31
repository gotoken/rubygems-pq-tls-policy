# frozen_string_literal: true

# Builds a throwaway CA, a server certificate and a static gem repository.
#   ruby fixture.rb OUT_DIR [BUNDLER_GEM...]
require "digest"
require "fileutils"
require "openssl"
require "rubygems/package"
require "zlib"

out = File.expand_path(ARGV.fetch(0))
repo = File.join(out, "repo")
FileUtils.mkdir_p([repo + "/gems", repo + "/info", repo + "/quick/Marshal.4.8", out + "/src/lib"])

def certificate(subject, key, issuer, issuer_key, extensions)
  cert = OpenSSL::X509::Certificate.new
  cert.version = 2
  cert.serial = rand(1..1 << 30)
  cert.subject = OpenSSL::X509::Name.parse(subject)
  cert.issuer = issuer ? issuer.subject : cert.subject
  cert.public_key = key
  cert.not_before = Time.now - 60
  cert.not_after = Time.now + 86_400
  factory = OpenSSL::X509::ExtensionFactory.new(issuer || cert, cert)
  extensions.each { |name, value| cert.add_extension(factory.create_extension(name, value)) }
  cert.sign(issuer_key, "SHA256")
end

ca_key = OpenSSL::PKey::RSA.new(2048)
ca = certificate("/CN=fixture CA", ca_key, nil, ca_key,
                 "basicConstraints" => "critical,CA:TRUE", "keyUsage" => "critical,keyCertSign",
                 "subjectKeyIdentifier" => "hash")
key = OpenSSL::PKey::RSA.new(2048)
leaf = certificate("/CN=rubygems.org", key, ca, ca_key,
                   "basicConstraints" => "CA:FALSE", "extendedKeyUsage" => "serverAuth",
                   "subjectAltName" => "DNS:rubygems.org,DNS:index.rubygems.org,DNS:localhost,IP:127.0.0.1",
                   "authorityKeyIdentifier" => "keyid")
File.write("#{out}/ca.pem", ca.to_pem)
File.write("#{out}/server.pem", leaf.to_pem)
File.write("#{out}/server.key", key.private_to_pem)

File.write("#{out}/src/lib/pocdep.rb", "module Pocdep; end\n")
spec = Gem::Specification.new do |s|
  s.name = "pocdep"
  s.version = "1.0.0"
  s.summary = "fixture"
  s.authors = ["fixture"]
  s.files = ["lib/pocdep.rb"]
end
Dir.chdir("#{out}/src") { FileUtils.mv(Gem::Package.build(spec, true), "#{repo}/gems/pocdep-1.0.0.gem") }
File.write("#{out}/src/plugins.rb", "# no-op Bundler plugin\n")
plugin = Gem::Specification.new do |s|
  s.name = "pocplug"
  s.version = "1.0.0"
  s.summary = "fixture plugin"
  s.authors = ["fixture"]
  s.files = ["plugins.rb"]
end
Dir.chdir("#{out}/src") { FileUtils.mv(Gem::Package.build(plugin, true), "#{repo}/gems/pocplug-1.0.0.gem") }
# Another version of a default gem, for the activation conflict test.
File.write("#{out}/src/lib/json.rb", "module JSON; VERSION = '99.0.0'; end\n")
json = Gem::Specification.new do |s|
  s.name = "json"
  s.version = "99.0.0"
  s.summary = "fixture json"
  s.authors = ["fixture"]
  s.files = ["lib/json.rb"]
end
Dir.chdir("#{out}/src") { FileUtils.mv(Gem::Package.build(json, true), "#{repo}/gems/json-99.0.0.gem") }
ARGV.drop(1).each { |gem| FileUtils.cp(gem, "#{repo}/gems/") }

specs = Dir["#{repo}/gems/*.gem"].sort.map { |path| [path, Gem::Package.new(path).spec] }
index = specs.map { |_, s| [s.name, s.version, "ruby"] }
{ "specs" => index, "latest_specs" => index, "prerelease_specs" => [] }.each do |name, list|
  Zlib::GzipWriter.open("#{repo}/#{name}.4.8.gz") { |gz| gz.write(Marshal.dump(list)) }
end
versions = +"created_at: 2026-01-01T00:00:00Z\n---\n"
specs.group_by { |_, s| s.name }.each do |name, group|
  info = +"---\n"
  group.each do |path, s|
    deps = s.runtime_dependencies.map { |d| "#{d.name}:#{d.requirement}" }.join(",")
    info << "#{s.version} #{deps}|checksum:#{Digest::SHA256.file(path).hexdigest}\n"
    rz = Zlib::Deflate.deflate(Marshal.dump(s))
    File.binwrite("#{repo}/quick/Marshal.4.8/#{s.full_name}.gemspec.rz", rz)
  end
  File.write("#{repo}/info/#{name}", info)
  versions << "#{name} #{group.map { |_, s| s.version }.join(',')} #{Digest::MD5.hexdigest(info)}\n"
end
File.write("#{repo}/versions", versions)
File.write("#{repo}/names", "---\n#{specs.map { |_, s| s.name }.uniq.join("\n")}\n")
