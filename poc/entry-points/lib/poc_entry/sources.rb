# frozen_string_literal: true

require_relative "policy"

module PocEntry
  # Application-side selection of policy data. Every name here is PROPOSED;
  # RubyGems and Bundler do not read any of them.
  #
  # Each trusted source adds a requirement. Nothing overrides or merges: a
  # connection has to pass all of them, so no source can relax another.
  module Sources
    ENV_KEY = "RUBYGEMS_TLS_POLICY" # File::PATH_SEPARATOR separated, like GEMRC
    GEMRC_KEY = "tls_policy"
    PROJECT_KEY = "BUNDLE_TLS_POLICY" # never honoured, only warned about

    class Unusable < StandardError; end

    Entry = Struct.new(:origin, :policy)

    module_function

    # Returns [entries, warnings]. Reads local files only.
    def resolve(env: ENV, gemrcs: default_gemrcs(env), project_config: project_config_file(env))
      named = gemrcs.flat_map { |origin, file| gemrc_paths(file).map { |path| [origin, path] } }
      named += env[ENV_KEY].to_s.split(File::PATH_SEPARATOR).map { |path| [ENV_KEY, path] }
      entries = named.uniq(&:last).map { |origin, path| Entry.new(origin, load(origin, path)) }
      [entries, project_warnings(project_config)]
    end

    # Read each file by itself. The merged Gem.configuration would let a user
    # gemrc override the system one, and --norc would drop both.
    def default_gemrcs(env)
      require "rubygems/config_file"
      [["system gemrc", Gem::ConfigFile::SYSTEM_WIDE_CONFIG_FILE], ["user gemrc", Gem.config_file]] +
        env["GEMRC"].to_s.split(File::PATH_SEPARATOR).map { |file| ["GEMRC", file] }
    end

    def gemrc_paths(file)
      return [] unless file && File.file?(file)

      require "rubygems/config_file"
      value = Gem::ConfigFile.allocate.load_file(file).transform_keys(&:to_s)[GEMRC_KEY]
      Array(value).map(&:to_s)
    end

    def load(origin, path)
      # A relative path would resolve inside whatever project is current.
      raise Unusable, "#{origin}: policy path must be absolute" unless File.absolute_path?(path)
      raise Unusable, "#{origin}: policy file is not readable" unless File.file?(path) && File.readable?(path)

      require "json"
      policy = JSON.parse(File.read(path))
      reason = Policy.invalid_reason(policy)
      raise Unusable, "#{origin}: #{reason}" if reason

      policy.freeze
    rescue JSON::ParserError
      # The parser message quotes the file, which might not be a policy at all.
      raise Unusable, "#{origin}: policy file is not valid JSON"
    end

    def project_config_file(env)
      return "#{File.expand_path(env['BUNDLE_APP_CONFIG'])}/config" if env["BUNDLE_APP_CONFIG"]

      dir = env["BUNDLE_GEMFILE"].to_s.empty? ? Dir.pwd : File.dirname(File.expand_path(env["BUNDLE_GEMFILE"]))
      dir = File.dirname(dir) until File.file?("#{dir}/.bundle/config") || File.dirname(dir) == dir
      "#{dir}/.bundle/config"
    end

    def project_warnings(file)
      return [] unless file && File.file?(file) && File.read(file).include?("#{PROJECT_KEY}:")

      ["#{PROJECT_KEY} in the project's Bundler config is ignored: project files cannot select a TLS policy"]
    end
  end
end
