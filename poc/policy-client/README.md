# Policy enforcement in the shared HTTPS code (PoC for #28)

Experimental. Not part of the released gem, not sent upstream, not a finished API.

`rubygems.patch` is a diff against RubyGems master `28f0c18b9b24c9234c27070268f19901bea0d52e`; the same file applies to the RubyGems/Bundler 4.1.4 sources shipped with Ruby 4.1.0 (without its `Manifest.txt` hunk). It adds `lib/rubygems/tls_policy.rb` (392 lines) and changes 9 existing files (51 lines added, 16 removed).

## API

```ruby
require "rubygems/tls_policy"                    # nothing in RubyGems or Bundler loads this
policy  = Gem::TLSPolicy.new(JSON.parse(text))   # strict; raises Gem::TLSPolicy::InvalidError
results = Gem::TLSPolicy::Results.new            # optional: one list for several clients

Gem::RemoteFetcher.new(proxy, nil, {}, tls_policy: policy, tls_results: results)
Bundler::Fetcher::ConnectionPools.new(size:, timeout:, tls_policy: policy, tls_results: results)
Bundler::Fetcher.new(remote, tls_policy: policy, tls_results: results)  # passes both on to the two above

results.to_a          # frozen result hashes, one per handshake, oldest first
policy.evaluate(observed)   # the rules on plain data, as fixtures/cases.json uses it
```

- The policy is the data of [poc/policy-format](../policy-format/README.md), copied and deep-frozen; it compares by value. Constructors accept `nil` or a `Gem::TLSPolicy`, nothing else. No environment variables, flags, globals, gem lookups or callbacks: choosing a policy and printing results belong to the application (#29).
- `certificate_signature` examines one thing: the algorithm with which the **issuer signed the leaf certificate**. The peer's own key and the handshake signature are different facts and have no rule yet.
- A rejected handshake raises `Gem::TLSPolicy::ViolationError` (`#result`) after the result was recorded and the socket closed.

## Findings

1. **One mechanism for first connections and reconnects.** The pools attach the policy to the connection object; the check runs in `on_connect`, an empty private hook that the vendored `Gem::Net::HTTP#connect` already calls after the handshake and `post_connection_check`. The vendored file is not edited.
2. **A rejected connection carried no request** in every test: first connection, reconnect inside `Gem::Net::HTTP#request`, `Gem::Request#reset`, redirect to another host, CONNECT proxy, and 11 real `gem`/`bundle` commands. The server counted handshakes and request lines.
3. **A violation is final.** `ViolationError` is a `SecurityError`, not a `StandardError`, so no retry, fallback or "carry on" handler catches it (table below). Each refused command made exactly one handshake and exited 1.
4. **An unverified peer cannot satisfy a policy that can reject.** See Authentication.
5. **The no-policy path loads nothing more.** One HTTPS fetch loaded the same 74 files and defined the same number of modules on patched and unpatched trees (master and 4.1.4). With a policy the only addition is `rubygems/tls_policy.rb`.
6. Baseline failures (untrusted chain, wrong host name) fail as before, with the same diagnostics and no result.

## Integration point

| Candidate | Misses |
| --- | --- |
| `Gem::Request::HTTPSPool#setup_connection` alone | `Gem::Request#reset`; reconnects in `Gem::Net::HTTP#begin_transport`; all Bundler metadata connections |
| `Bundler::Fetcher::ConnectionPools#build_connection` alone | the same reconnects; every RubyGems connection |
| `Gem::Net::HTTP#connect` / `#start` | nothing, but it is vendored, generated code, has nowhere to receive a policy, and a change there is global |
| **Chosen:** attach in both pool methods, check in `on_connect` | the direct `Gem::Net::HTTP.new` probe in `bundle doctor ssl`; `::Net::HTTP`; `git` sources; plain `http://` |

A client has one immutable policy and owns its pools; the policy is also part of both pool keys. Tested with three fetchers (strict, relaxed, none) on one server with idle connections open. Sent before the check, as with any post-handshake check: the ClientHello, a client certificate if configured, and `CONNECT host:port` to a proxy (from source).

## A violation is final

Handlers between a connection and the command line that would catch a `StandardError` raised there (RubyGems master, all `rescue` clauses outside vendored code were read):

| Handler | What it would do |
| --- | --- |
| `Bundler::Retry#run` (`rescue StandardError`) | retry: 4 handshakes with the default `retry` (measured in round 1) |
| `Bundler::SelfManager#install_and_restart_with` | warn, go on with the running Bundler, exit 0 |
| `Bundler::Plugin.gemfile_install` (`rescue RuntimeError`) | print "Failed to install plugin" and continue |
| `Gem::UpdateSuggestion#eligible_for_update?` | ignore |
| `Bundler::FriendlyErrors` (`rescue Exception`, unknown class) | "unexpected error" bug-report template |
| `Gem::CommandManager#run` | report, exit 1 |

Not affected, because they rescue narrower classes: `Gem::RemoteFetcher#fetch_path` and `#download`, `Gem::Request#perform_request`, `Gem::SpecFetcher`, `Gem::Source`, `Gem::Resolver` sets, Bundler's `Downloader`, compact index and installers. `Bundler::Worker` passes any exception on to the caller. `bundler/inline` runs the install in a fork and again in the parent: two handshakes, both refused.

Instead of adding the class to each handler (Bundler would have to name a class of a file it never loads), the error is not a `StandardError`. Two reporters were patched, without naming the class: `Bundler::FriendlyErrors` prints the message for `::SecurityError`, and `Gem::CommandManager#run` rescues it. `Connection#connect` closes the socket, because net-http does that only for a `StandardError`. Open question: maintainers may prefer a `StandardError` listed in `FAIL_ERRORS` and re-raised in `SelfManager`; that needs the class, or a marker, in always-loaded code.

`test/cli/run.sh` (results in `experiments/results/cli.txt`): `gem fetch`, `gem install`, `bundle install` (with and without lockfile), `lock`, `update`, `outdated`, the locked-Bundler self-install, a `plugin` line, `bundle exec` with auto-install and `bundler/inline`. Server with X25519 only and a policy requiring X25519MLKEM768: exit 1, 0 requests, 1 handshake each (2 for inline), the reason printed, no retry, warning or bug report. Compliant server: all exit 0. The policy reaches the commands through `process-requirements.patch` of `poc/entry-points` (ce260bf), which still applies on top of this patch, and a small preload (`test/cli/preload.rb`).

## Authentication

`connection.authenticated` is `verified` only if all of these hold; they are measured, not assumed (`experiments/authentication.rb`):

| Weakening | Handshake | `verify_result` | What detects it |
| --- | --- | --- | --- |
| `ssl_verify_mode` none, untrusted chain | succeeds | 7 | `VERIFY_PEER` not set on the context |
| `ssl_verify_mode` none, trusted chain | succeeds | 0 | the same: verification was not in force |
| `verify_callback` returning true, untrusted chain | succeeds | **0** | verifying the sent chain again against the connection's trust store, without the callback |
| `verify_hostname` false, wrong name | succeeds | 0 | `OpenSSL::SSL.verify_certificate_identity` on the leaf |
| untrusted chain or wrong name, defaults | fails | | no result; the policy is never consulted |

- A policy never changes verification. `require_authenticated: true` rejects anything but `verified`; any rule that can reject implies it, because a statement about an unverified peer proves nothing, so the matching rule is not allowed to turn into "allow". This is the same outcome as the release gem's required mode. A report-only policy still observes, marked `unverified`.
- `unavailable` (no trust store reachable, or a missing API) is rejected under a requirement. It did not occur on CRuby, JRuby or TruffleRuby with RubyGems' and Bundler's own connections.
- The second verification costs about 0.2 ms per handshake (whole check, RSA chain of 3). It uses the store's settings, not every parameter of the handshake (for example CRLs configured elsewhere), and a callback set on the store itself would still run.
- RubyGems' own pass-through `verify_callback` and IP-address hosts are `verified` (tested).

## Resumed sessions

Each check carries `observed_in` (measured on Ruby 4.1.0, OpenSSL 3.5.10; `experiments/results/`):

| | TLS 1.3 resumed | TLS 1.2 resumed |
| --- | --- | --- |
| group | `this_handshake`: offering only X25519 on resumption changed it from X25519MLKEM768 to x25519, as the server also saw | `original_handshake`: offering only P-256 still reported x25519 |
| leaf certificate, `verify_result` | `original_handshake` (kept in the in-memory session; no certificate is sent, no verify callback runs) | the same |
| `peer_sigalg` | `nil` | `nil` |

JRuby returns `nil` from `session_reused?`; the result then has `resumed: null` and `observed_in: "unknown"` instead of claiming a full handshake.

## Verified chain (future work)

Rules on other certificates than the leaf need the chain that was verified, not the set the peer sent.

- `openssl` gem master (4293ef28, 2026-12-30) has no binding: `SSLSocket#peer_cert_chain` calls `SSL_get_peer_cert_chain`; `SSL_get0_verified_chain` is not referenced. Needed: an `SSLSocket#verified_chain`.
- OpenSSL 3.5 keeps that chain on the connection (`s->verified_chain`, set in `ssl_verify_cert_chain`), not in the session, and documents `NULL` for resumed sessions. So resumption needs more: the binding or the caller has to keep the chain with the session, or verify again.
- Today, `StoreContext#chain` after a second verification (as used above for authentication) gives a verified chain, also on resumption, with the limits stated there. Not used for rules in this PoC.
- JRuby-OpenSSL and TruffleRuby were not examined in source. TruffleRuby 40.1.1 behaved like CRuby in all tests; JRuby lacks `group`, `peer_sigalg` and resumption status.
- Three different facts, three future names: `leaf_issuer_signature` (today's `certificate_signature`), `peer_key` (the leaf's public key algorithm) and `handshake_signature` (`peer_sigalg`: an ML-DSA leaf key under RSA-signed certificates reported `mldsa44`, the reverse `rsa_pss_rsae_sha256`; `nil` on resumption, absent on JRuby).

## Tests

```sh
script/run.sh <rubygems checkout>/lib        # or /usr/local/lib/ruby/4.1.0; patches a copy, runs test/all.rb
test/cli/run.sh IMAGE ENTRY_POINTS_DIR GEM_DIR
```

| Runtime, patched master tree | `test/all.rb` (79 tests) |
| --- | --- |
| Ruby 4.1.0, OpenSSL 3.5.10 (also patched 4.1.4) | 79 passed |
| TruffleRuby 40.1.1 | 79 passed |
| Ruby 4.1.0, OpenSSL 3.0.22 | 71 passed, 8 skipped (need an observable PQ group) |
| JRuby 10.1.3.1, JDK 25 | 71 passed, 8 skipped |

RubyGems' own tests on the patched master tree: 20 files around the remote fetcher, requests, compact index, sources, command manager and project sanity passed; `test_bundled_ca` was pending without network. The released gem's hook and the PoC decide alike on three scenarios (`experiments/compare_gem.sh`).

## Limits and open questions

- Not tested: Bundler's RSpec suite (not available offline), `gem push`, TLS proxies, client certificates, Windows, Bundler ≤ 4.0, the CLI runs on JRuby/TruffleRuby and on patched 4.1.4.
- API questions: `SecurityError` or a listed `StandardError`; whether `Results` should be passed in or only read from the client; whether `require_authenticated` should exist or always be on; whether the second chain verification is acceptable or `verified` should rest on `verify_mode` and `verify_result` alone; the names above.
- Not expressible: handshake signature, peer key, TLS version or cipher rules, group aliases (`secp256r1`/`prime256v1`), restricting what the client offers before the handshake.
