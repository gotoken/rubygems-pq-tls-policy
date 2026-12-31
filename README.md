# rubygems-pq-tls-policy

A RubyGems plugin for observing and enforcing post-quantum (PQ) TLS
policies on HTTPS connections to gem servers.

When explicitly enabled, it checks the negotiated TLS key exchange
group and the signature algorithms used in the server's certificate
chain. These checks can be configured independently.

## Status: Experimental

This gem is a tool for research, experiments and evaluation of TLS policy mechanisms in Ruby. It is not intended for production use, and it is not a security enforcement or compliance product.

- **Use it to** observe what RubyGems and Bundler negotiate with a gem server, to try out post-quantum policies, and to evaluate how such policies could work in RubyGems itself.
- **Do not rely on it as** a security control, or as evidence that a system meets a security or compliance requirement.
- **What it does is documented and tested.** That covers the behavior, test results and known limits described here and in [docs](docs/), for the versions listed there. It is not a guarantee for other versions or uses.

### Maintenance

- Maintenance is best effort. There is no promised response time or support period, and backports of fixes to older versions are not promised.
- Settings, output and behavior can change between releases. The [changelog](CHANGELOG.md) lists incompatible changes.
- It hooks private RubyGems and Bundler methods, so a new RubyGems or Bundler version can break it.
- Bugs, including cases where a policy is not enforced as documented, are fixed in the open. They are normally described in the release notes, without a security advisory or CVE ID. See the [security policy](SECURITY.md) for what to report privately.

## Typical uses

Observe negotiated TLS groups:

```sh
RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE=1 \
  gem install rake
```

A trace variable alone only observes: it rejects nothing. A runtime that cannot report the group prints `group=unobservable`, which is different from `group=nil` (the runtime reported no group).

Require PQ TLS key exchange:

```sh
RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY=pq_required \
RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS=X25519MLKEM768 \
  gem install rake
```

Observe certificate signatures:

```sh
RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY=pq_observe \
RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE=leaf \
  gem install rake
```

Require ML-DSA certificate signatures:

```sh
RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY=pq_required \
RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE=chain_all \
  gem install rake
```

## Scope

When enabled, this plugin checks each HTTPS connection made by RubyGems and Bundler, after the TLS handshake and before the request is sent.

The intended scope is RubyGems HTTPS communication with configured gem servers and gem push hosts, such as `https://rubygems.org` or a private gem server.
The hook is installed on `Gem::Net::HTTP`, the private copy of net-http that RubyGems 3.5 and newer ships for itself and Bundler. It is not installed on `OpenSSL::SSL::SSLSocket` or the general `Net::HTTP`, so application connections are not affected.
On older RubyGems, which has no private copy, only connections from RubyGems' own HTTPS pool are checked.

Plain `http://` connections are not TLS and are not checked; `pq-bundle` and the binstub warn about them once per host.

Bundler needs [preloading](#using-with-bundler) for its metadata requests to be checked, and Bundler 2.4 and older is not fully covered.
See [HTTPS connection paths](docs/https-connection-paths.md) for the full list of connections.

This is **not** a sandbox. It does **not** restrict network connections made by:

- gemspec evaluation
- native extension build scripts
- installed gems
- RubyGems or Bundler plugins
- git, ssh, curl, make, compiler toolchains, or other subprocesses
- non-Ruby OpenSSL implementations
- Java TLS code used directly on JRuby

For full egress control, use OS/container-level network policy.

## Requirements

The gem install metadata requires:

- Ruby 2.7 or newer
- RubyGems 2.3.0 or newer
- `openssl` gem 4.0.x

At runtime, enabling the policy also requires Ruby's OpenSSL extension to be backed by OpenSSL 3.5.0 or newer for the default PQ TLS group.
The plugin checks runtime capabilities when it is enabled, including the RubyGems connection hook, `OpenSSL::SSL::SSLSocket#group`, and OpenSSL library version.
If these capabilities are missing, the plugin fails closed before the requested RubyGems operation runs.

The key exchange policy is not available on JRuby, because JRuby-OpenSSL does not expose the negotiated group.
Tracing works there too: a key exchange trace prints `group=unobservable`.
The certificate signature policy needs neither `SSLSocket#group` nor OpenSSL 3.5, and also works on JRuby.

## Configuration

The plugin is disabled by default. Setting a policy or a trace variable enables it.
With trace variables only, it observes and never rejects a connection; if it cannot be set up, it prints a warning and the command continues.

```sh
RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY=pq_required \
  gem install rake
```

Once this gem is installed, RubyGems auto-loads its plugin entrypoint for RubyGems commands.

### Using with Bundler

The simplest way is `pq-bundle`, or a `bundle` binstub written by `pq-bundle-binstub DIR`. They put the policy in place before Bundler is loaded, need no `RUBYOPT`, and fail the command when Bundler recovers from a rejected connection. See [docs/launcher.md](docs/launcher.md) for the guarantees and limits.

Without them, preload the installed plugin with `RUBYOPT`:

```sh
gem install rubygems-pq-tls-policy

plugin="$(gem contents rubygems-pq-tls-policy | grep '/lib/rubygems_plugin.rb$')"

RUBYOPT="-r$plugin" \
RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY=pq_required \
RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS=X25519MLKEM768 \
  bundle install
```

Without `RUBYOPT`, the policy is only partly applied, or not applied at all, because of when Bundler loads RubyGems plugins:

| Command | Metadata requests | Gem downloads |
|---|---|---|
| `bundle install`, `bundle update` | not checked | checked; a warning is printed |
| `bundle install` with a custom `path` | **not checked, no warning** | **not checked, no warning** |
| `bundle lock`, `bundle outdated` | **not checked, no warning** | none |

A lockfile whose `BUNDLED WITH` is 2.4 or older makes Bundler switch to that version, which fetches metadata through the general `Net::HTTP`. Those requests are not checked even with `RUBYOPT`. Update the lockfile with `bundle update --bundler`.

A rejected connection makes Bundler exit with an error. The violation is printed as a Ruby error, not through Bundler's issue report template.

### Environment variables

Supported environment variables:

| Variable | Example | Meaning |
|---|---|---|
| `RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY` | `pq_required` | Enables policy enforcement. `default`, `off`, `disabled`, or unset disables enforcement. |
| `RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS` | `X25519MLKEM768` | Colon- or comma-separated list of allowed negotiated TLS groups. Names are not case-sensitive. |
| `RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY` | `pq_observe` | Enables certificate signature observation or enforcement. `default`, `off`, `disabled`, or unset disables it. `pq_observe` only traces; `pq_required` rejects non-compliant chains. |
| `RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE` | `leaf` | Certificate signature check scope: `leaf`, `chain_any`, or `chain_all`. Defaults to `leaf`. |
| `RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE` | `1` | Prints certificate signature observations, with or without a policy. `pq_observe` also prints these observations. |
| `RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE` | `1` | Prints observed TLS version, cipher, and negotiated group (or `unobservable`), with or without a policy. |

### Certificate signature scope

`RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE` controls which certificates are used for certificate-signature policy decisions. In this plugin's RubyGems integration, the check is performed on RubyGems' outgoing HTTPS connections to configured gem servers and gem push hosts, so the relevant socket is a TLS client socket. In that client-side context, the peer is the gem server.

The certificate chain is read from `OpenSSL::SSL::SSLSocket#peer_cert_chain` after the TLS handshake. Ruby/OpenSSL returns the peer certificate chain with the peer's certificate first, followed by intermediate CA certificates. The locally trusted trust anchor/root certificate used for verification is not added to this returned chain.

| Scope | Certificates checked | `pq_required` passes when |
|---|---|---|
| `leaf` | Only the first certificate returned by `peer_cert_chain`, i.e. the gem server's leaf certificate. | The leaf certificate uses an allowed certificate signature algorithm. |
| `chain_any` | All certificates returned by `peer_cert_chain`. | At least one returned certificate uses an allowed certificate signature algorithm. |
| `chain_all` | All certificates returned by `peer_cert_chain`. | Every returned certificate uses an allowed certificate signature algorithm. |

This check inspects the X.509 certificate `signatureAlgorithm` for the returned certificate chain. It is independent from the TLS key exchange policy, which inspects the negotiated TLS group.

If `peer_cert_chain` is unavailable or empty, the implementation falls back to `peer_cert` and treats it as a single-certificate chain.

Default allowed group:

```text
X25519MLKEM768
```

Default allowed certificate signature algorithms:

```text
ML-DSA-44
ML-DSA-65
ML-DSA-87
```

The ML-DSA X.509/PKIX OIDs are also recognized:

```text
2.16.840.1.101.3.4.3.17  # ML-DSA-44
2.16.840.1.101.3.4.3.18  # ML-DSA-65
2.16.840.1.101.3.4.3.19  # ML-DSA-87
```

Advanced option:

| Variable | Example | Meaning |
|---|---|---|
| `RUBYGEMS_GEM_SERVER_TLS_ALLOWED_CERT_SIGNATURE_ALGORITHMS` | `ML-DSA-44:2.16.840.1.101.3.4.3.18` | Colon- or comma-separated list of allowed certificate signature algorithm names or OIDs. This is intended for experiments with future algorithms, hybrid/composite identifiers, or vendor OIDs. |

## Example

```sh
gem install rubygems-pq-tls-policy

RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY=pq_required \
RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS=X25519MLKEM768 \
RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_POLICY=pq_observe \
RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_SCOPE=leaf \
RUBYGEMS_GEM_SERVER_TLS_CERT_SIGNATURE_TRACE=1 \
RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE=1 \
  gem install rake
```

A compliant connection prints trace output similar to:

```text
[rubygems:tls] host=rubygems.org version=TLSv1.3 cipher=TLS_AES_256_GCM_SHA384 group="X25519MLKEM768"
[rubygems:tls] host=rubygems.org cert_signature_scope=leaf cert_signature_algorithms=["ML-DSA-44"] cert_pq=true
```

A non-compliant connection raises `Gem::PqTlsPolicy::Violation` before the RubyGems HTTP request proceeds. See "Certificate signature scope" for how certificate chains are interpreted.

If a policy variable is set and the plugin cannot be set up, for an unsupported runtime or any other error, the RubyGems plugin entrypoint exits the command before the requested operation runs.
This is intentional because RubyGems treats ordinary plugin load exceptions as warnings and otherwise continues.
It does not help if `rubygems_plugin.rb` itself cannot be parsed or read, or if RubyGems or Bundler never loads it.

## OpenSSL configuration

This plugin does not choose TLS groups during the handshake.
TLS negotiation is performed by Ruby's OpenSSL runtime and may be affected by system OpenSSL configuration such as `/etc/openssl/openssl.cnf` or the `OPENSSL_CONF` environment variable.

Before writing an OpenSSL configuration, check what your OpenSSL build exposes:

```sh
openssl list -tls-groups
openssl list -signature-algorithms | grep -E 'ML-DSA|SLH-DSA|RSA|ECDSA'
```

`openssl list -tls-groups` may fail on OpenSSL versions earlier than 3.5.0, where the command-line tool does not expose TLS group listing.
In that case, use `script/diagnose-tls` to check whether Ruby exposes the APIs this plugin needs.
You can also check what Ruby sees:

```sh
ruby -ropenssl -e 'p OpenSSL::OPENSSL_VERSION; p OpenSSL::OPENSSL_LIBRARY_VERSION if defined?(OpenSSL::OPENSSL_LIBRARY_VERSION); p OpenSSL::SSL::SSLContext.new.respond_to?(:groups=)'
```

For example, a local OpenSSL configuration may restrict the client groups offered by OpenSSL:

```ini
openssl_conf = openssl_init

[openssl_init]
ssl_conf = ssl_config

[ssl_config]
system_default = tls_defaults

[tls_defaults]
Groups = X25519MLKEM768
```

Then run RubyGems with that configuration and this plugin's trace enabled:

```sh
OPENSSL_CONF=/path/to/openssl.cnf \
RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_TRACE=1 \
RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY=pq_required \
RUBYGEMS_GEM_SERVER_TLS_ALLOWED_GROUPS=X25519MLKEM768 \
  gem install rake
```

If the OpenSSL configuration prevents a usable TLS handshake, the connection can fail before this plugin has anything to inspect.
This plugin checks what was actually negotiated or presented after the handshake; it is not a replacement for client-side TLS configuration.

## Development

Install dependencies:

```sh
bundle install
```

Run unit tests:

```sh
bundle exec rake test
```

or:

```sh
script/test
```

Run a local diagnostic:

```sh
script/diagnose-tls
```

The diagnostic prints whether the current Ruby/OpenSSL exposes the APIs used by this plugin, especially:

- `OpenSSL::SSL::SSLSocket#group`
- `OpenSSL::SSL::SSLSocket#peer_sigalg`
- `Gem::Net::HTTP` (whether RubyGems has its own copy)
- `OpenSSL::SSL::SSLContext#groups=`

`OpenSSL::SSL::SSLContext#groups=` is used only by this plugin's development test server to force specific TLS groups during local real-TLS tests.

## Local real-TLS integration test

If your local Ruby is linked against an OpenSSL version with the required TLS group support, run:

```sh
script/integration
```

The integration script:

1. builds a fixture gem,
2. creates a static RubyGems repository,
3. generates a localhost certificate,
4. starts a localhost HTTPS gem server with `X25519MLKEM768`,
5. runs `gem fetch`, `gem install`, `bundle install`, `bundle lock`, and `gem push --host`,
6. verifies certificate signature `pq_observe` and `pq_required` behavior with classic and ML-DSA self-signed certificates,
7. restarts the server with `X25519`, and
8. verifies that non-PQ TLS group usage is rejected.

It also builds and installs this plugin into a temporary `GEM_HOME`, clears `RUBYOPT`, and verifies RubyGems plugin auto-loading from the installed gem.

The script loads the plugin from the checkout using `RUBYOPT=-Ilib -rrubygems_plugin`, so you can test changes before packaging or installing the gem.

To run only one certificate signature policy case locally:

```sh
CERT_SIG_CASE=pq-leaf-classic-chain \
CERT_SIG_POLICY=pq_required \
CERT_SIG_SCOPE=leaf \
CERT_SIG_EXPECT=pass \
  script/cert-signature-integration
```

## Docker real-TLS integration test

If your local Ruby/OpenSSL is not suitable, use Docker:

```sh
script/integration-docker
```

This runs `script/integration` in the official `ruby:4.1.0-trixie` image, which currently provides Ruby 4.1.0 linked against OpenSSL 3.5.
It sets `REQUIRE_BUNDLER_METADATA=1`, which makes the script fail instead of skipping the Bundler metadata checks; set it to `0` for an image whose Bundler is not covered.
It also verifies that an installed plugin auto-load on `ruby:4.1.0-bookworm` fails closed before the requested `gem` operation runs.

To use another image:

```sh
RUBY_DOCKER_IMAGE=ruby:4.1.0-trixie script/integration-docker
```

To run only the certificate signature policy matrix used by GitHub Actions:

```sh
MATRIX=gha script/cert-signature-integration-docker
```

To run one certificate signature case:

```sh
CERT_SIG_CASE=pq-leaf-classic-chain \
CERT_SIG_POLICY=pq_required \
CERT_SIG_SCOPE=leaf \
CERT_SIG_EXPECT=pass \
  script/cert-signature-integration-docker
```

For an interactive shell:

```sh
script/shell-docker
```

## Docker runtime condition test

To verify the plugin's runtime checks against both supported and unsupported Ruby/OpenSSL combinations:

```sh
script/runtime-check-docker
```

By default this expects `ruby:4.1.0-trixie` to pass and `ruby:4.1.0-bookworm` to fail before installation with `Gem::PqTlsPolicy::UnsupportedRuntime`.

To use different images:

```sh
SUPPORTED_RUBY_DOCKER_IMAGE=ruby:4.1.0-trixie \
UNSUPPORTED_RUBY_DOCKER_IMAGE=ruby:4.1.0-bookworm \
  script/runtime-check-docker
```

## Docker compatibility probes

To check each runtime against its expected result:

```sh
script/compatibility-docker
```

Each policy must either install or fail with `Gem::PqTlsPolicy::UnsupportedRuntime`, as fixed for that runtime in the script. Each runtime must also complete a request with only the key exchange trace set, printing the group or `group=unobservable`. Any other result fails the probe.

To check some runtimes only, or to use different images:

```sh
COMPAT_ONLY=jruby,truffleruby \
JRUBY_DOCKER_IMAGE=jruby:10.1.3.1-jdk25 \
TRUFFLERUBY_DOCKER_IMAGE=ghcr.io/truffleruby/truffleruby:40.1.1 \
  script/compatibility-docker
```

To see what a runtime negotiates and what Ruby can observe afterwards:

```sh
script/probe-tls-observability-docker
```

To test the minimum supported Ruby/RubyGems line with OpenSSL 3.5 from Debian trixie:

```sh
script/ruby27-openssl4-docker unit
script/ruby27-openssl4-docker integration
```

This builds Ruby 2.7.8 without its bundled OpenSSL extension, installs RubyGems 2.3.0 and Bundler 1.17.3, installs `openssl` gem 4.0.0 against Debian trixie's OpenSSL 3.5 library, and runs the normal test or integration flow in that image.
The probe includes a small RubyGems 2.3.0/Ruby 2.7 compatibility shim for RubyGems behavior around gem building, local SRV endpoint lookup, and legacy `gem push` version checks; it is not part of the plugin runtime.

## GitHub Actions

This repository includes three workflows:

| Workflow | Purpose |
|---|---|
| `CI` | Unit tests and gem build on MRI Ruby 4.0 and 4.1. |
| `Compatibility` | Expected-result probes on MRI, JRuby and TruffleRuby, and unit tests on Ruby 2.7/RubyGems 2.3/OpenSSL gem 4.0. |
| `PQ TLS Integration` | Runs unit tests and localhost real-TLS command tests on Ruby 4.1, Ruby 4.0 and TruffleRuby, plus classic-only client, certificate signature policy matrix cases, and unsupported-runtime fail-closed checks. |

Compatibility results should be treated as observed behavior, not a compatibility guarantee. Images are pinned, and these results were observed on 2026-12-31.

| Runtime | Case | Key exchange policy | Certificate signature policy | Real TLS integration |
|---|---|---:|---:|---:|
| `ruby:4.1.0-trixie` (OpenSSL 3.5.10) | PQC available | ✅ | ✅ | ✅ |
| `ruby:4.0.10-trixie` (OpenSSL 3.5.10) | PQC available | ✅ | ✅ | ✅ |
| TruffleRuby 40.1.1 (OpenSSL 3.5.9) | PQC available | ✅ | ✅ | ✅ |
| Ruby 2.7.8 + RubyGems 2.3.0 + `openssl` gem 4.0.0 on Debian trixie | PQC available | ✅ | ✅ | ✅ (Bundler metadata not covered) |
| `ruby:4.1.0-bookworm` (OpenSSL 3.0.22) | Classic only | ❌ | ✅ | N/A |
| JRuby 10.1.3.1 on JDK 25 (JRuby-OpenSSL 0.19.4) | PQC negotiated but not observable | ❌ | ✅ | N/A |

❌ means that enabling the policy fails with `Gem::PqTlsPolicy::UnsupportedRuntime`. See [TLS observability](docs/tls-observability.md) for details, and [API gaps](docs/policy-api-gaps.md) for what current APIs cannot do.

## Command coverage

The real-TLS integration currently exercises:

| Command | Path |
|---|---|
| `gem fetch` | download/read |
| `gem install` | download/read |
| `bundle install`, `bundle lock` | Bundler metadata, resolution, install |
| `gem push --host` | upload/write |

The `gem push` test uses a local fake RubyGems-compatible HTTPS endpoint. It does not publish anything to RubyGems.org.

## Security model

This plugin checks the negotiated TLS group after TLS handshake and hostname verification, but before RubyGems continues with the HTTPS request.
When certificate signature policy is enabled, it also checks the peer certificate chain after TLS handshake and hostname verification.

It does not prevent a non-PQ TLS handshake from happening. It rejects the connection after observing the negotiated group.
Likewise, certificate signature enforcement rejects the connection only after the server certificate chain has already been received and verified by the TLS stack.

For a stronger design, combine this plugin with client-side TLS group configuration, an internal gem mirror, or container/network-level egress policy.

## Packaging

Build the gem:

```sh
gem build rubygems-pq-tls-policy.gemspec
```

Install locally:

```sh
gem install ./rubygems-pq-tls-policy-2.1.0.gem
```

## License

MIT
