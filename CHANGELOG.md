# Changelog

## Unreleased

## 3.0.0 - UNRELEASED

This gem is now described as experimental: a tool for research and evaluation, not for production use. See the README and `SECURITY.md`.

### Incompatible changes

- Refuse `chain_any` and `chain_all` with `RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY=pq_required`. Ruby exposes the certificates the server sent, not the chain that was verified, so the server could influence the result. Use `leaf`. Both scopes still work with `pq_observe`.
- Reject a connection under a required policy unless certificate and host name verification are on and succeeded.
- Refuse plain `http://` gem servers, including mirrors, under a required policy. When only observing or tracing, warn once per host; with no variables set nothing is printed.
- Judge Bundler, and RubyGems 3.5 or newer, by version under a required policy. The supported minors are Bundler 2.5 to 4.1 and RubyGems 3.5 to 4.1. Bundler older than 2.5.7 is refused, also by the plugin on RubyGems 3.5 or newer when it sees a connection. When only observing, and on older RubyGems, the plugin warns once that Bundler metadata requests are not covered. Prereleases and other minor or major releases are refused unless the exact version is set in `RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER` or `..._UNTESTED_RUBYGEMS`. A newer patch of a supported minor, and an allowed version, runs with a warning only if a probe sees its known request paths reach the policy. The probe is not a test: some requests may not be checked. No setting overrides a failed probe. The two permission variables are read when the policy is loaded, so a Gemfile cannot grant them. The probe needs a writable temporary directory. When only observing, versions are only warned about. See "Supported versions" in the README.
- Check Bundler's metadata requests as well as downloads, so connections that were unchecked before can now be rejected.
- Judge `leaf` by the certificate of the server itself, and list only that one in its trace line.
- Add `authenticated=`, `cert_signature_source=` and `local_port=` to trace lines, and report every failed check in one message.

### Other changes

- Add `pq-bundle`, which runs Bundler with the policy in place before Bundler is loaded, and `pq-bundle-binstub DIR`, which writes an opt-in `bundle` binstub doing the same. A policy failure there always ends in a nonzero exit status, and a Bundler older than 2.5.7 is refused under a required policy. See `docs/launcher.md`.
- Report policy violations without Bundler's issue report template.
- Check Bundler's metadata requests (compact index) as well as gem downloads, on RubyGems 3.5 or newer with Bundler 2.5.7 or newer.
- Move the hook to RubyGems' private `Gem::Net::HTTP`; older RubyGems keeps the HTTPS pool hook.
- Warn when Bundler loads the policy after fetching metadata, or when Bundler cannot be fully covered, and document preloading with `RUBYOPT`.
- Fix the trace variables doing nothing on their own: either one now installs the hook to observe only, without rejecting or aborting. A group that the runtime cannot report is printed as `group=unobservable`.
- Fix a policy that could not be set up, for example on an unsupported runtime, being ignored with a warning on RubyGems 3.1 and older, which rescue `abort` in plugins.
- Abort when a policy is configured and the plugin fails to load for any reason. RubyGems only warns about an ordinary plugin error, which silently disabled the policy.
- Match `RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS` case-insensitively. OpenSSL reports the classic group as `x25519`, so `X25519` never matched.
- Explain in the error message that the key exchange policy is not available on JRuby.
- Report `peer_sigalg`, the RubyGems net-http copy, and the availability of each policy in the diagnostic.
- Fail CI, instead of skipping, when expected Bundler metadata or `Gem::Net::HTTP` coverage is missing.
- Say "post-quantum (PQ)" in the gem summary, description and README headline.
- Test on Ruby 4.1.0, Ruby 4.0.10, JRuby 10.1.3.1 and TruffleRuby 40.1.1, with a fixed expected result for each runtime.
- Document HTTPS connection paths, TLS observability per runtime, and API gaps.

## 2.0.0 - 2026-05-31

- Lower gem install requirements to Ruby 2.7 or newer and RubyGems 2.3.0 or newer.
- Add an `openssl` gem 4.0.x runtime dependency while keeping OpenSSL library capability checks at runtime.
- Add a Docker compatibility probe for Ruby 2.7.8, RubyGems 2.3.0, `openssl` gem 4.0.0, and Debian trixie's OpenSSL 3.5 runtime.
- Update the real-TLS integration helpers for RubyGems 2.3.0 behavior, including legacy `gem push` sign-in support.
- Document the split between gem install metadata requirements and runtime OpenSSL capability checks.

## 1.2.0 - 2026-05-29

- Add an independent certificate signature policy for RubyGems HTTPS connections.
- Add `RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY` with `pq_observe` and `pq_required` modes.
- Add `RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE` for `leaf`, `chain_any`, and `chain_all` checks.
- Add `RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE` for certificate signature observations.
- Recognize ML-DSA-44, ML-DSA-65, and ML-DSA-87 certificate signatures by name and X.509 OID.
- Add an advanced `RUBYGEMS_GEM_SERVER_TLS_ALLOWED_CERT_SIGNATURE_ALGORITHMS` allowlist.
- Add Docker and GitHub Actions coverage for classic and ML-DSA certificate signature policy cases.
- Document typical use cases for observing and enforcing PQ TLS key exchange and certificate signatures.

## 1.1.0 - 2026-05-28

- Limit policy installation to RubyGems HTTPS connection pools and per-connection `Gem::Net::HTTP#connect` checks instead of globally prepending `OpenSSL::SSL::SSLSocket`.

## 1.0.1 - 2026-05-22

- Make RubyGems plugin load failures terminate the `gem` command when the PQ TLS policy is enabled but cannot be installed.
- Add integration coverage for RubyGems plugin auto-loading from an installed gem on supported and unsupported Docker runtimes.

## 1.0.0 - 2026-05-22

- Run the PQ TLS integration workflow in the `ruby:4.0.5-trixie` container instead of building Ruby and OpenSSL from source.
- Add push-triggered PQ TLS integration runs for relevant source, script, workflow, and gemspec changes.
- Update GitHub Actions to Node.js 24-compatible action versions.
- Add GitHub Actions release publishing through RubyGems.org Trusted Publishing.
- Document observed compatibility results for MRI, JRuby, and TruffleRuby runtimes.
- Clarify that the process-local OpenSSL hook can affect other Ruby OpenSSL HTTPS connections in the same Ruby process.
- Clarify that `OpenSSL::SSL::SSLContext#groups=` is used only by the development real-TLS test server.

## 0.1.0 - 2026-05-22

- Initial repository skeleton.
- RubyGems plugin gated by environment variables.
- Local and GitHub Actions integration-test scaffolding for PQ TLS group checks.
