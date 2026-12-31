# frozen_string_literal: true

require "digest"
require "fileutils"
require "rubygems/indexer"

ROOT = File.expand_path("../../..", __dir__)
REPO_ROOT = File.join(ROOT, "tmp", "integration", "repo")
FIXTURE_ROOT = File.join(ROOT, "tmp", "integration", "fixture")

FileUtils.rm_rf(REPO_ROOT)
FileUtils.mkdir_p(File.join(REPO_ROOT, "gems"))
FileUtils.cp(Dir[File.join(FIXTURE_ROOT, "*.gem")], File.join(REPO_ROOT, "gems"))

Gem::Indexer.new(REPO_ROOT).generate_index

# Gem::Indexer writes only the legacy indexes; add the compact index so that
# Bundler makes its metadata requests the way it does against rubygems.org.
gem_file = File.join(REPO_ROOT, "gems", "pq_tls_fixture-0.1.0.gem")
info = "---\n0.1.0 |checksum:#{Digest::SHA256.file(gem_file).hexdigest},ruby:>= 2.7\n"
FileUtils.mkdir_p(File.join(REPO_ROOT, "info"))
File.binwrite(File.join(REPO_ROOT, "info", "pq_tls_fixture"), info)
File.binwrite(File.join(REPO_ROOT, "names"), "---\npq_tls_fixture\n")
File.binwrite(
  File.join(REPO_ROOT, "versions"),
  "created_at: 2026-01-01T00:00:00Z\n---\npq_tls_fixture 0.1.0 #{Digest::MD5.hexdigest(info)}\n"
)
puts REPO_ROOT
