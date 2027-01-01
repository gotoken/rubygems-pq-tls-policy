# frozen_string_literal: true

# Runs while an evidence image is built. "bundler X": make Bundler X the only
# Bundler. "rubygems": after update_rubygems, drop the RubyGems and Bundler
# that came with Ruby. Both, and "stock", then install the marker.
require "fileutils"
require "rbconfig"

kind, version = ARGV
lib = RbConfig::CONFIG["rubylibdir"]
site = RbConfig::CONFIG["sitelibdir"]

if kind == "bundler"
  FileUtils.rm_rf(["#{lib}/bundler", "#{lib}/bundler.rb",
    *Dir["#{Gem.default_dir}/specifications/default/bundler-*.gemspec"],
    *Dir["#{Gem.default_dir}/specifications/bundler-*.gemspec"],
    *Dir["#{Gem.default_dir}/gems/bundler-*"]])
  system({ "GEM_HOME" => nil }, "gem", "install", "--local", "--force", "--no-document",
    "--install-dir", Gem.default_dir, "--bindir", RbConfig::CONFIG["bindir"],
    "/gems/bundler-#{version}.gem", exception: true)
elsif kind == "rubygems"
  abort "update_rubygems did not install into #{site}" unless File.exist?("#{site}/rubygems.rb")
  FileUtils.rm_rf(["#{lib}/rubygems", "#{lib}/rubygems.rb", "#{lib}/bundler", "#{lib}/bundler.rb"])
end

FileUtils.mkdir_p("#{site}/rubygems/defaults")
FileUtils.cp("#{__dir__}/marker.rb", "#{site}/rubygems/defaults/operating_system.rb")
