# Policy enforcement in the shared HTTPS code (PoC for #28)

Experimental. Not part of the released gem, not sent upstream.

`rubygems.patch` is a diff against RubyGems master `28f0c18b9b24c9234c27070268f19901bea0d52e`. The same file applies to the RubyGems/Bundler 4.1.4 sources shipped with Ruby 4.1.0 (without its `Manifest.txt` hunk). It adds one file, `lib/rubygems/tls_policy.rb` (about 310 lines), and changes 7 existing files (47 lines added, 15 removed).

## API

```ruby
require "rubygems/tls_policy"                    # nothing in RubyGems or Bundler loads this
policy  = Gem::TLSPolicy.new(JSON.parse(text))   # strict; raises Gem::TLSPolicy::InvalidError
results = Gem::TLSPolicy::Results.new            # optional: one list for several clients

Gem::RemoteFetcher.new(proxy, nil, {}, tls_policy: policy, tls_results: results)
Bundler::Fetcher::ConnectionPools.new(size:, timeout:, tls_policy: policy, tls_results: results)
Bundler::Fetcher.new(remote, tls_policy: policy, tls_results: results)  # passes both on to the two above

results.to_a          # frozen result hashes, one per handshake, oldest first
fetcher.tls_results   # the list in use; created when none was passed
```

- The policy is the data of [poc/policy-format](../policy-format/README.md), copied and deep-frozen. Policies compare by value. Constructors accept `nil` or a `Gem::TLSPolicy`, never a Hash or a look-alike.
- A rejected handshake raises `Gem::TLSPolicy::ViolationError` (`#result`) after the result was recorded and the socket closed. It is a `Gem::Exception`, not a `FetchError` or an OpenSSL error.
- `Gem::TLSPolicy::Results` is a mutex-protected list (last 1000 results, `#dropped` counts the rest). Nothing is called back.
- `policy.evaluate(observed)` applies the rules to plain data, which is how `fixtures/cases.json` is run.
- No environment variables, flags, globals or gem lookups. How `gem` and `bundle` obtain a policy is the subject of #29; `Gem::RemoteFetcher.fetcher=` and `Bundler::Fetcher.new` are the places to hand it over.

## Findings

1. **One mechanism covers first connections and reconnects.** The pool attaches the policy to the connection object. The check runs in `on_connect`, an empty private hook that the vendored `Gem::Net::HTTP#connect` already calls after the handshake and `post_connection_check`, and inside the `rescue` that closes the socket. The vendored file is not edited.
2. **A rejected connection carried no request** in every test: first connection, reconnect inside `Gem::Net::HTTP#request`, `Gem::Request#reset`, redirect to another host, and through a CONNECT proxy. The server counted handshakes and request lines.
3. **Baseline failures are untouched.** An untrusted chain or a wrong host name fails as before, with the same diagnostics, and produces no result.
4. **The no-policy path loads nothing more.** One HTTPS fetch loaded the same 74 files on the patched and unpatched trees (master and 4.1.4); connections get no extra module. With a policy the only addition is `rubygems/tls_policy.rb`.
5. **Bundler retries a violation.** `Bundler::Retry` retries every `StandardError` outside `Bundler::Fetcher::FAIL_ERRORS`, so a rejected metadata fetch made 4 handshakes (default `retry` 3), each rejected, none with a request, no fallback to another endpoint. Listing the error class in `FAIL_ERRORS` would stop this.
6. **`chain_any` and `chain_all` on the peer-sent chain can be steered by the server** (see Evidence). The format should say so or use the verified chain.

## Integration point

| Candidate | Sees | Misses |
| --- | --- | --- |
| `Gem::Request::HTTPSPool#setup_connection` | first connect of each pooled RubyGems connection | `Gem::Request#reset`; reconnects in `Gem::Net::HTTP#begin_transport` (closed socket, keep-alive timeout, EOF); all Bundler metadata connections |
| `Bundler::Fetcher::ConnectionPools#build_connection` | first connect of each Bundler metadata connection | the same reconnects; every RubyGems connection |
| `Gem::Net::HTTP#connect` / `#start` | every connection of the class | nothing, but it is vendored, generated code with no place to receive a policy without a new attribute, and a change there is global |
| **Chosen:** policy owned by the connection, attached in the two pool methods, checked in `on_connect` | first connects and all reconnects of pooled connections | below |

Still missed: the direct `Gem::Net::HTTP.new` probe in `bundle doctor ssl` (`cli/doctor/ssl.rb`), code using `::Net::HTTP`, `git` sources, and plain `http://` connections (no result is produced for them; the policy does not force HTTPS).

Pools: a client has one immutable policy for its lifetime and owns its pools, so two callers never share a connection. The policy is also part of both pool keys. Tested with three fetchers (strict, relaxed, none) against one server while idle connections were open.

Sent before the check, by design of a post-handshake check: the ClientHello, a client certificate if `ssl_client_cert` is set and the server asks for one, and the `CONNECT host:port` line to a proxy (from source, not measured). Only restricting what the client offers avoids that.

## Evidence available to a client

Measured on Ruby 4.1.0, `openssl` gem 4.1.0, OpenSSL 3.5.10 (`experiments/evidence.rb`, output in `experiments/results/evidence.jsonl`).

| Handshake | `group` | `peer_cert_chain` | `peer_sigalg` | verify callback |
| --- | --- | --- | --- | --- |
| TLS 1.3 full | `X25519MLKEM768` | leaf, intermediate | `rsa_pss_rsae_sha256` | runs |
| TLS 1.3 resumed | `X25519MLKEM768` | leaf, intermediate | `nil` | does not run |
| TLS 1.2 full | `x25519` | leaf, intermediate | `rsa_pss_rsae_sha256` | runs |
| TLS 1.2 resumed | `x25519` | leaf, intermediate | `nil` | does not run |

- **Resumption.** Both rules can be evaluated on a resumed session, and the PoC does so (`resumed: true` in the result). The chain comes from the in-memory session that net-http keeps. A TLS 1.2 resumption has no key exchange, so its group describes the original handshake (protocol fact; OpenSSL still reports it). The handshake signature is not reported on resumption.
- **Peer-sent chain.** `peer_cert_chain` is what the server sent, in its order, whether or not it was used:
  - the server appended an unrelated certificate: it is in `peer_cert_chain`, not in the verified chain;
  - the server sent only its leaf and the client had the intermediate: `peer_cert_chain` is the leaf alone;
  - the server sent its root: it is in `peer_cert_chain`; with a partial-chain trust store the verified chain stops earlier.
- **Verified chain.** `SSLSocket` has no accessor for it (`SSL_get0_verified_chain` is not exposed). `OpenSSL::X509::StoreContext#chain` inside `verify_callback`, at depth 0 with `preverify_ok`, gave leaf, intermediate, root in each case. Using it means wrapping the callback that `Gem::Request.configure_connection_for_https` installs (Bundler installs none), and it is absent on resumption. The PoC does not use it.

## What the format cannot express

Recorded before adding anything; each has a measured example.

1. **Handshake signature (CertificateVerify).** A leaf with an ML-DSA-44 key under RSA-signed certificates gave certificate signatures `sha256WithRSAEncryption` and `peer_sigalg` `mldsa44`; an RSA leaf under ML-DSA-signed certificates gave `ML-DSA-44` and `rsa_pss_rsae_sha256`. A `certificate_signature` rule with scope `leaf` rejects the first and accepts the second, although only the first authenticates the handshake with a PQ signature. Needs a rule on `peer_sigalg` (not available on JRuby, `nil` on resumption).
2. **Which chain.** With `chain_any`, a server passed an ML-DSA rule by appending an unrelated ML-DSA-signed certificate to an all-RSA chain (`compare_gem.jsonl`, same outcome in the released gem). With `chain_all`, sending or omitting the self-signed root changes the outcome. A `chain: "sent" | "verified"` field, or dropping `chain_any`, would address it.
3. **Trust anchor.** The root's own signature is not security relevant but counts under `chain_all` when the server sends the root. No way to exclude it.
4. **Unverified connections.** With `ssl_verify_mode` set to none, RubyGems still completes the handshake and the policy is evaluated on unauthenticated data (from source, not run). The result cannot say so; proposed addition: `connection.verified` (boolean).
5. **`not_applicable`.** The format lists it but gives it no action. The PoC never emits it. Either define its action or remove it.
6. **Group aliases.** Names compare case-insensitively only; `secp256r1`, `prime256v1` and `P-256` are different strings.
7. **TLS version or cipher rules.** Reported in `connection`, not enforceable.

## Comparison with the released gem's hook

Same servers, same decisions (`experiments/compare_gem.sh`, output in `experiments/results/compare_gem.jsonl`): PQ group allowed; classic group and RSA leaf rejected with 0 origin requests in both.

| | Released gem (2.1.0 candidate) | This PoC |
| --- | --- | --- |
| Hook | `prepend` on private `Gem::Net::HTTP#connect` | policy attached by the pools, `on_connect` |
| Policy source | environment variables, read on each check | value object passed to a constructor |
| Scope | every `Gem::Net::HTTP` in the process, one policy | one client; several policies can coexist |
| Must be loaded early | yes; plugin loading is too late for `bundle` | no; it is in the code that opens the connection |
| Direct `Gem::Net::HTTP.new` (`bundle doctor ssl`) | covered | not covered |
| Defaults | PQ names built in | none |
| Output | `warn` lines, exception message | result data per handshake, also on the error |
| Missing `SSLSocket#group` | refuses to load | `unavailable`, then `on_unavailable` |

## Tests

```sh
script/run.sh <rubygems checkout>/lib      # or /usr/local/lib/ruby/4.1.0
```

It patches a copy of the tree and runs `test/all.rb` (56 tests): every policy and evaluation in `fixtures/cases.json`, then real TLS on localhost with `Gem::RemoteFetcher`, `Bundler::Fetcher::ConnectionPools` and `Bundler::Fetcher`.

| Runtime, with the patched master tree | Result |
| --- | --- |
| Ruby 4.1.0, OpenSSL 3.5.10 (also with patched 4.1.4) | 56 passed |
| TruffleRuby 40.1.1 | 56 passed |
| Ruby 4.1.0, OpenSSL 3.0.22 (no `SSLSocket#group`) | 48 passed, 8 skipped (need a PQ group) |
| JRuby 10.1.3.1, JDK 25 | 48 passed, 8 skipped |

Where the group cannot be observed, the reject tests pass through `unavailable`.

RubyGems' own tests on the patched master tree, Ruby 4.1.0: `test_gem_remote_fetcher*`, `test_gem_request*`, `test_gem_compact_index*`, `test_gem_source`, `test_gem_spec_fetcher`, `test_project_sanity` all passed (19 files); `test_bundled_ca` was pending without network.

## Not tested

- Bundler's RSpec suite (RSpec was not available offline).
- A full `gem` or `bundle` command: no caller passes a policy yet (#29). How each CLI reports `ViolationError` is therefore unknown.
- HTTPS proxies (`proxy_use_ssl`), authenticated proxies, client certificates, `ssl_verify_mode` none.
- Windows, Bundler ≤ 4.0 (other transport), RubyGems without a vendored net-http.
- Resumption on JRuby (the test needs an observable group). `experiments/evidence.rb` was run on CRuby only.
