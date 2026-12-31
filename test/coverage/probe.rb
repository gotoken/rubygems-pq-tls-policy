# frozen_string_literal: true

# Preloaded only for --timeline: records when a client process starts, when the
# policy hook is put in place, when it connects and decides, and when it execs.
# It requires nothing and changes no behavior.

if (coverage_probe_log = ENV["COVERAGE_PROBE"])
  emit = lambda do |event, detail = nil|
    line = "#{Process.clock_gettime(Process::CLOCK_REALTIME)}\t#{Process.pid}\t#{event}\t#{detail}\n"
    File.open(coverage_probe_log, "a") { |file| file.write(line) }
  end
  emit.call("process", File.basename($PROGRAM_NAME))

  selected = false
  TracePoint.new(:return) do |tp|
    next if selected || (tp.method_id != :install! && tp.method_id != :install_hook!)
    next unless defined?(Gem::PqTlsPolicy) && tp.self.equal?(Gem::PqTlsPolicy) && Gem::PqTlsPolicy.installed?

    selected = true
    emit.call("policy_selected")
  end.enable

  # An exception unwinds through :return too, so it is noted first.
  raised = false
  TracePoint.new(:raise) do |tp|
    raised = true if tp.raised_exception.class.name.to_s.start_with?("Gem::PqTlsPolicy::")
  end.enable

  TracePoint.new(:call, :return) do |tp|
    case tp.method_id
    when :connect
      next unless tp.event == :call && ["Gem::Net::HTTP", "Net::HTTP"].include?(tp.defined_class.to_s)

      emit.call("connect", tp.self.address)
    when :check_net_http_connection!
      if tp.event == :call
        raised = false
      else
        emit.call("decision", raised ? "reject" : "accept")
      end
    end
  end.enable

  TracePoint.new(:c_call) do |tp|
    emit.call("exec") if tp.method_id == :exec && tp.self.equal?(Kernel)
  end.enable
end
