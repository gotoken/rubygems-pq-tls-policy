# frozen_string_literal: true

require "digest"
require "fileutils"
require "rbconfig"
require "rubygems/package"
require "zlib"

# Fixture gems plus compact and legacy indexes, without rubygems-generate_index.
module CoverageRepo
  def self.build(dir, bundler_gems_dir: nil)
    FileUtils.mkdir_p(["#{dir}/gems", "#{dir}/info", "#{dir}/quick/Marshal.4.8"])
    build_fixtures("#{dir}/gems", "#{dir}/src")
    FileUtils.cp(Dir["#{bundler_gems_dir}/bundler-*.gem"], "#{dir}/gems") if bundler_gems_dir
    index(dir)
    renumber_bundlers("#{dir}/gems", "#{dir}/src") if bundler_gems_dir
    dir
  end

  # Untested versions of Bundler, each a released 4.1.x under another number:
  # an unlisted minor, a newer patch, a prerelease, and a newer patch whose
  # metadata requests leave the checked client (see patch_bundler.rb).
  NEWER_BUNDLER = "4.99.0"
  PATCH_BUNDLER = "4.1.99"
  PRE_BUNDLER = "4.1.99.rc1"
  OUTSIDE_BUNDLER = "4.1.98"

  # Built after the index, so no server offers them.
  def self.renumber_bundlers(gems, src)
    # Released ones only: a directory may hold patched copies (fool_probe.rb).
    original = Dir["#{gems}/bundler-4.1.[0-4].gem"].max
    return unless original

    [NEWER_BUNDLER, PATCH_BUNDLER, PRE_BUNDLER].each { |version| renumber_bundler(original, version, gems, src) }
    out = "#{src}/outside"
    system(RbConfig.ruby, "#{__dir__}/patch_bundler.rb", original, "net-http-metadata", out, OUTSIDE_BUNDLER,
      out: File::NULL, exception: true)
    FileUtils.mv("#{out}/bundler-#{OUTSIDE_BUNDLER}.gem", gems)
  end

  def self.renumber_bundler(original, number, gems, src)
    root = "#{src}/bundler-#{number}"
    package = Gem::Package.new(original)
    package.extract_files(root)
    spec = package.spec
    version = "#{root}/lib/bundler/version.rb"
    File.write(version, File.read(version).sub(spec.version.to_s, number))
    spec.version = Gem::Version.new(number)
    Dir.chdir(root) do
      Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { Gem::Package.build(spec, true) }
    end
    FileUtils.mv("#{root}/#{spec.file_name}", gems)
  end

  def self.build_fixtures(gems, src)
    fixture(gems, src, "pqfix_base", "1.0.0")
    fixture(gems, src, "pqfix_app", "1.0.0") { |s| s.add_dependency "pqfix_base", "~> 1.0" }
    fixture(gems, src, "pqfix_multi", "1.0.0")
    fixture(gems, src, "pqfix_multi", "2.0.0")
    native = {
      "ext/pqfix_native/extconf.rb" => "require \"mkmf\"\ncreate_makefile(\"pqfix_native/pqfix_native\")\n",
      "ext/pqfix_native/pqfix_native.c" => "#include <ruby.h>\nvoid Init_pqfix_native(void) {}\n"
    }
    fixture(gems, src, "pqfix_native", "1.0.0", native) { |s| s.extensions = ["ext/pqfix_native/extconf.rb"] }
  end

  def self.fixture(gems, src, name, version, extra = {})
    root = "#{src}/#{name}-#{version}"
    files = { "lib/#{name}.rb" => "module #{name.split('_').map(&:capitalize).join}; end\n" }.merge(extra)
    files.each do |path, content|
      FileUtils.mkdir_p(File.dirname("#{root}/#{path}"))
      File.write("#{root}/#{path}", content)
    end
    spec = Gem::Specification.new do |s|
      s.name = name
      s.version = version
      s.summary = "coverage fixture"
      s.authors = ["fixture"]
      s.license = "MIT"
      s.homepage = "https://gems.test"
      s.files = files.keys
    end
    yield spec if block_given?
    Dir.chdir(root) do
      Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { Gem::Package.build(spec, true) }
    end
    FileUtils.mv("#{root}/#{spec.file_name}", gems)
  end

  def self.index(dir)
    specs = Dir["#{dir}/gems/*.gem"].sort.map { |file| [Gem::Package.new(file).spec, file] }
    versions = +"created_at: 2026-01-01T00:00:00Z\n---\n"
    specs.group_by { |spec, _| spec.name }.sort.each do |name, list|
      list = list.sort_by { |spec, _| spec.version }
      info = "---\n" + list.map { |spec, file| info_line(spec, file) }.join
      File.write("#{dir}/info/#{name}", info)
      versions << "#{name} #{list.map { |spec, _| spec.version }.join(',')} #{Digest::MD5.hexdigest(info)}\n"
    end
    File.write("#{dir}/versions", versions)
    File.write("#{dir}/names", "---\n" + specs.map { |spec, _| "#{spec.name}\n" }.uniq.join)
    legacy_indexes(dir, specs.map(&:first))
  end

  def self.info_line(spec, file)
    deps = spec.runtime_dependencies.map { |d| "#{d.name}:#{d.requirement.as_list.join('&')}" }.join(",")
    requirements = { "ruby" => spec.required_ruby_version, "rubygems" => spec.required_rubygems_version }
      .reject { |_, r| r.nil? || r.none? }
      .map { |key, r| ",#{key}:#{r.as_list.join('&')}" }.join
    "#{spec.version} #{deps}|checksum:#{Digest::SHA256.file(file).hexdigest}#{requirements}\n"
  end

  def self.legacy_indexes(dir, specs)
    latest = specs.reject { |s| s.version.prerelease? }.group_by(&:name).map { |_, l| l.max_by(&:version) }
    { "specs" => specs.reject { |s| s.version.prerelease? }, "latest_specs" => latest,
      "prerelease_specs" => specs.select { |s| s.version.prerelease? } }.each do |name, list|
      data = Marshal.dump(list.map { |s| [s.name, s.version, "ruby"] })
      File.binwrite("#{dir}/#{name}.4.8", data)
      File.binwrite("#{dir}/#{name}.4.8.gz", Zlib.gzip(data))
    end
    specs.each do |spec|
      File.binwrite("#{dir}/quick/Marshal.4.8/#{spec.full_name}.gemspec.rz", Zlib.deflate(Marshal.dump(spec)))
    end
  end
  private_class_method :build_fixtures, :fixture, :index, :info_line, :legacy_indexes, :renumber_bundlers,
    :renumber_bundler
end
