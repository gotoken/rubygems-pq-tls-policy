# frozen_string_literal: true

require "rbconfig"
require_relative "gate"

module PocEntry
  # APPLICATION side of the PoC: how the `gem` and `bundle` commands would
  # choose their requirements. Every setting name here is PROPOSED.
  #
  # Two steps. #capture runs at startup, before project code, and only reads
  # text: environment values and the contents of the named files. #entries
  # parses that text at the first connection. Later changes to ENV, the working
  # directory or the files therefore cannot change what was selected.
  #
  # Each trusted source adds a requirement. Nothing overrides or merges, so no
  # source can relax another.
  module Application
    ENV_KEY = "RUBYGEMS_TLS_POLICY" # File::PATH_SEPARATOR separated, like GEMRC
    GEMRC_LINE = /\A:?tls_policy:[ \t]*(["']?)([^"'# \t\r\n][^"'#\r\n]*?)\1[ \t]*\r?\n?\z/
    PROJECT_KEY = "BUNDLE_TLS_POLICY" # never honoured, only warned about

    # +problem+ is why the source cannot be used; it is raised at first use.
    Source = Struct.new(:origin, :path, :text, :problem)

    module_function

    def start(env: ENV)
      sources = capture(env: env)
      project_warnings(project_config_file(env)).each { |message| warn "[tls-policy] #{message}" }
      return if sources.empty?

      Gate.prepare = method(:keep_verification)
      Gate.defer { deliver(entries(sources)) }
    end

    def capture(env: ENV, gemrcs: default_gemrcs(env))
      named = gemrcs.flat_map { |origin, file| scan_gemrc(origin, file) }
      named += env[ENV_KEY].to_s.split(File::PATH_SEPARATOR).map { |path| Source.new(ENV_KEY, path.dup) }
      named.uniq { |s| [s.path, s.problem] }.each { |source| read(source) unless source.problem }
    end

    # The files RubyGems would read, each on its own: in the merged
    # Gem.configuration a user file overrides the system one, and --norc drops
    # both. Works under --disable-gems.
    def default_gemrcs(env)
      home = env["HOME"] || (Dir.home rescue nil)
      user = home && File.join(home, ".gemrc")
      unless user && File.exist?(user)
        config = env["XDG_CONFIG_HOME"] || (home && File.join(home, ".config"))
        user = config && File.join(config, "gem", "gemrc")
      end
      [["system gemrc", File.join(RbConfig::CONFIG["sysconfdir"], "gemrc")], ["user gemrc", user]] +
        env["GEMRC"].to_s.split(File::PATH_SEPARATOR).map { |file| ["GEMRC", file] }
    end

    # No YAML parser: the proposed key has one form, a top-level line. Any
    # other mention of it makes the source unusable, never absent.
    def scan_gemrc(origin, file)
      return [] unless file && File.exist?(file)

      File.binread(file).each_line.filter_map do |line|
        next if line.lstrip.start_with?("#") || !line.include?("tls_policy")

        match = GEMRC_LINE.match(line)
        match ? Source.new(origin, match[2]) : Source.new(origin, nil, nil, "tls_policy must be one line: tls_policy: /path")
      end
    rescue SystemCallError
      [Source.new(origin, nil, nil, "gemrc is not readable")]
    end

    def read(source)
      # A relative path would resolve inside whatever project is current.
      return source.problem = "policy path must be absolute" unless File.absolute_path?(source.path)
      return source.problem = "policy file is not readable" unless File.file?(source.path)

      source.text = File.binread(source.path).freeze
    rescue SystemCallError
      source.problem = "policy file is not readable"
    end

    def entries(sources)
      require_relative "../poc_entry"
      require_relative "policy"
      require_relative "json"
      sources.map do |source|
        raise Unusable, "#{source.origin}: #{source.problem}" if source.problem

        policy = Json.parse(source.text)
        reason = Policy.invalid_reason(policy)
        raise Unusable, "#{source.origin}: #{reason}" if reason

        Entry.new(source.origin, policy.freeze)
      rescue Json::Error
        raise Unusable, "#{source.origin}: policy file is not valid JSON"
      end
    end

    def deliver(entries)
      PocEntry.deliver(entries)
      Gate.client&.exit_on_reject!
    end

    # Bundler's ssl_verify_mode and ssl_ca_cert are honoured from the project's
    # config, ahead of the user's. Under a required policy those two project
    # values are replaced on the connection by verification against the trust
    # anchors the user or administrator chose.
    def keep_verification(http)
      return unless Gate.required && defined?(Bundler.settings)

      project = %w[ssl_verify_mode ssl_ca_cert].select { |key| Bundler.settings.locations(key)[:local] }
      return if project.empty?

      warn "[tls-policy] ignored under a required policy, set by the project: #{project.join(', ')}"
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      http.verify_hostname = true
      http.cert_store = trusted_store
    end

    def trusted_store
      store = OpenSSL::X509::Store.new
      store.set_default_paths
      Gem::Request.get_cert_files.each { |file| store.add_file(file) }
      bundler = Bundler.settings.locations("ssl_ca_cert").values_at(:env, :global).compact.first
      [Gem.configuration.ssl_ca_cert, bundler].compact.each do |path|
        File.directory?(path) ? store.add_path(path) : store.add_file(path)
      end
      store
    end

    def project_config_file(env)
      return "#{File.expand_path(env['BUNDLE_APP_CONFIG'])}/config" if env["BUNDLE_APP_CONFIG"]

      gemfile = env["BUNDLE_GEMFILE"].to_s
      dir = gemfile.empty? ? Dir.pwd : File.dirname(File.expand_path(gemfile))
      dir = File.dirname(dir) until File.file?("#{dir}/.bundle/config") || File.dirname(dir) == dir
      "#{dir}/.bundle/config"
    end

    def project_warnings(file)
      return [] unless file && File.file?(file) && File.binread(file).include?("#{PROJECT_KEY}:")

      ["#{PROJECT_KEY} in the project's Bundler config is ignored: project files cannot select a TLS policy"]
    end
  end
end
