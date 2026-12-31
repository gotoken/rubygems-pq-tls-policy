# frozen_string_literal: true

# Preloaded only in feature runs. Writes what the process has loaded when it
# exits or execs. It requires nothing.

if (startup_observer_log = ENV["STARTUP_OBSERVER"])
  startup_observer = File.expand_path(__FILE__)
  dump = lambda do |moment|
    lines = ["process\t#{moment}\t#{File.basename($PROGRAM_NAME)}"]
    $LOADED_FEATURES.each { |f| lines << "feature\t#{f}" unless f == startup_observer }
    $LOAD_PATH.each { |p| lines << "path\t#{p}" }
    Gem.loaded_specs.each_value { |s| lines << "spec\t#{s.full_name}" } if defined?(Gem.loaded_specs)
    rss = File.foreach("/proc/self/status").find { |l| l.start_with?("VmHWM:") }
    lines << "rss\t#{rss.split[1]}" if rss
    File.open(startup_observer_log, "a") { |file| file.write(lines.join("\n") << "\n") }
  end

  at_exit { dump.call("exit") }
  # at_exit does not run when the process replaces itself.
  TracePoint.new(:c_call) do |tp|
    dump.call("exec") if tp.method_id == :exec && tp.self.equal?(Kernel)
  end.enable
end
