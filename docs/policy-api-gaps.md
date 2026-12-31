# API gaps for a shared TLS policy

What this plugin cannot do, or can do only through internals, with the APIs available on 2026-12-31. Each entry is a candidate requirement for a shared policy layer, not a proposal that has been sent upstream. Evidence: [HTTPS connection paths](https-connection-paths.md) and [TLS observability](tls-observability.md).

| # | Gap | Affects | Today | Feature that would remove it |
|---|---|---|---|---|
| 1 | No public hook for a new TLS connection | RubyGems, Bundler | Prepend to the private `Gem::Net::HTTP#connect` | A callback run after the handshake and before the request, shared by RubyGems and Bundler |
| 2 | Plugins load after Bundler has fetched metadata, or never | `bundle install`, `update`, `lock`, `outdated` | Preload with `RUBYOPT` | Policy loading before the first connection in every command |
| 3 | Older Bundler uses `::Net::HTTP` for metadata | Bundler ≤ 2.4, including through `BUNDLED WITH` | Not covered | None needed if the lockfile's Bundler is updated |
| 4 | Negotiated group is not exposed | JRuby | Key exchange policy fails closed | `SSLSocket#group` in JRuby-OpenSSL, which first needs an API in JSSE or BouncyCastle |
| 5 | Handshake signature scheme is not exposed | JRuby; CRuby on OpenSSL 3.0 | Not checked on any runtime | `SSLSocket#peer_sigalg` in JRuby-OpenSSL |
| 6 | RubyGems and Bundler cannot configure the offered groups or signature algorithms | All | `OPENSSL_CONF`, or `jdk.tls.namedGroups` on JRuby | Settings passed to the `SSLContext` |
| 7 | Algorithm names differ by engine | JRuby and OpenSSL-based engines | Compare OIDs | One naming scheme for certificate signature algorithms |

## Notes

**1. Connection hook.** RubyGems and Bundler create connections in three places: `HTTPSPool`, Bundler's `ConnectionPools` (4.1) and direct construction in `bundle doctor ssl`. Bundler 4.0 used `Gem::Net::HTTP::Persistent` instead. The vendored `Gem::Net::HTTP#connect` is the one point they share, and it is private API that may change in any release. `Gem::Request::ConnectionPools.client` is shared by the first two on 4.1, but it is also internal.

**2. Load order.** `Bundler::Installer#run` resolves before it calls `load_plugins`, and commands that do not install never call it. A Bundler plugin with a `GEM_BEFORE_EVAL` hook would run before resolution on 4.1.4 according to its source. This is untested, and it needs a separate `bundle plugin install`.

**4. JRuby.** On JDK 25 and 27, JRuby negotiates X25519MLKEM768 by default, so the missing part is observation, not support. Reading the group would need reflection into private fields of JRuby-OpenSSL and BouncyCastle, which this plugin does not do.

**5. Handshake signature.** The certificate policy checks the signature *on* the certificate. `peer_sigalg` reports the signature made *with* the server's key during the handshake. They are independent, and quantum-resistant server authentication needs both. A `peer_sigalg` policy is possible today on CRuby and TruffleRuby with `openssl` gem 4.x and OpenSSL 3.5.

**6. Enforcement before the request.** This plugin rejects a connection after the handshake. Restricting the offer would make the handshake itself fail, and would protect clients whose negotiated group cannot be observed, such as JRuby.
