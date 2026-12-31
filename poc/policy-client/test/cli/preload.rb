# frozen_string_literal: true

# Stand-in for the application side (#29): gives the process one policy
# through process-requirements.patch of poc/entry-points. It prints nothing
# and never exits, so what the commands do with a violation is their own.
if (path = ENV["POC_TLS_POLICY"])
  require "json"
  require "rubygems/tls_policy"
  Gem::TLSPolicy.require_for_process(Gem::TLSPolicy.new(JSON.parse(File.read(path))))
end
