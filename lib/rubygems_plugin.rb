# frozen_string_literal: true

# RubyGems turns an error raised by a plugin into a warning and runs the command
# anyway, so a configured policy has to stop the process here. RubyGems 3.1 and
# older rescue even the SystemExit of abort, hence exit!.
# Neither rescue may use anything from this gem, which may be what failed.
begin
  begin
    # RubyGems can load this file by absolute path before this gem's require path
    # is active. Use a relative require so plugin auto-loading works during
    # installation.
    require_relative "rubygems_pq_tls_policy"

    Gem::PqTlsPolicy.install_if_enabled_for_plugin!
  rescue StandardError, ScriptError => e
    if %w[KEY_EXCHANGE CERT_SIGNATURE].any? { |name| !["", "default", "off", "disabled"].include?(ENV["RUBYGEMS_GEM_SERVER_TLS_#{name}_POLICY"].to_s) }
      abort "RubyGems PQ TLS policy failed to load: #{e.message} (#{e.class})"
    end

    # Nothing configured: leave it to RubyGems.
    raise unless %w[KEY_EXCHANGE CERT_SIGNATURE].any? { |name| %w[1 true yes on].include?(ENV["RUBYGEMS_GEM_SERVER_TLS_#{name}_TRACE"].to_s.downcase) }

    $stderr.write("[rubygems:tls] warning: tracing is not available: #{e.message} (#{e.class})\n")
  end
rescue SystemExit => e
  $stdout.flush
  $stderr.flush
  exit!(e.status)
end
