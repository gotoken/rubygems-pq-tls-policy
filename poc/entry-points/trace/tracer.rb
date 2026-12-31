# frozen_string_literal: true

# Throwaway order-of-events tracer: RUBYOPT=-r/path/tracer.rb POC_TRACE_LOG=file
# It observes with TracePoint only and requires neither Bundler nor OpenSSL.
module PocTracer
  CALLS = [
    "Gem::ConfigFile#initialize", "Gem::ConfigFile#load_file", "Bundler::Settings#load_config",
    "Bundler::Dsl#eval_gemfile", "Bundler::Dsl#source",
    "#<Class:Gem>#load_plugin_files", "#<Class:Bundler::Plugin>#gemfile_install",
    "#<Class:Bundler>#auto_switch", "#<Class:Bundler>#auto_install", "#<Class:Bundler>#reset!",
    "#<Class:Bundler>#reset_settings_and_root!", "#<Class:Bundler>#reset_paths!",
    "Bundler::SelfManager#remote_specs", "Bundler::SelfManager#restart_with",
    "Gem::RemoteFetcher#initialize", "Gem::Request::ConnectionPools#initialize",
    "Gem::Net::HTTP#connect", "Net::HTTP#connect", "Bundler::Installer#run"
  ].to_h { |name| [name, true] }
  SPAWNS = %i[exec spawn fork system ` popen].freeze

  def self.log(event)
    @log ||= File.open(ENV.fetch("POC_TRACE_LOG"), "a")
    @log.syswrite("#{Process.pid} #{event}\n")
  end

  def self.detail(tp)
    case tp.method_id
    when :load_file, :load_config, :eval_gemfile
      file = tp.binding.local_variable_get(tp.parameters[0][1]).to_s
      tp.method_id == :eval_gemfile || File.file?(file) ? file : "#{file} (absent)"
    when :connect then "#{tp.self.address}:#{tp.self.port}"
    when :load_plugin_files
      tp.binding.local_variable_get(:plugins).map { |f| File.basename(f) }.join(",")
    end
  end

  TracePoint.new(:call) do |tp|
    name = "#{tp.defined_class}##{tp.method_id}"
    log("#{name} #{detail(tp)}".rstrip) if CALLS[name]
  end.enable

  TracePoint.new(:c_call) do |tp|
    next unless SPAWNS.include?(tp.method_id)
    next unless [Kernel, Process, IO].any? { |m| tp.defined_class == m || tp.defined_class == m.singleton_class }

    log("SUBPROCESS #{tp.defined_class}.#{tp.method_id}")
  end.enable

  log("PROCESS-START ppid=#{Process.ppid} $0=#{File.basename($PROGRAM_NAME)} BUNDLER_VERSION=#{ENV["BUNDLER_VERSION"] || "-"}")
end
