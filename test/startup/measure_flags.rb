# frozen_string_literal: true

# Shared by the collector (in the container) and the report (on the host).
module StartupFlags
  # Features that should not appear just because a policy could be configured.
  FLAGS = {
    "openssl" => %r{/openssl(\.rb|\.so|/)},
    "config_parser" => %r{/(psych|yaml|json|toml|erb)(\.rb|\.so|/)|yaml_serializer|config_file},
    "policy" => %r{rubygems_pq_tls_policy|poc_entry|/rubygems/tls_policy|/rubygems_plugin}
  }.freeze
  FEATURE_REPEATS = 5
end
