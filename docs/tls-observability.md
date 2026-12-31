# TLS observability on current runtimes

What each runtime negotiates, and what Ruby code can observe afterwards. Measured
on 2026-12-31 with `script/probe-tls-observability-docker` against
`openssl s_server` (OpenSSL 3.5.10, TLS 1.3, localhost). "Negotiated" comes from
the server's `-trace` output, not from the client.

## Results

Server profiles: **PQ** = group X25519MLKEM768 only, ECDSA certificate;
**classic** = X25519 only, ECDSA; **ML-DSA** = X25519MLKEM768, ML-DSA-65 CA and leaf.

| Runtime (TLS stack) | PQ | classic | ML-DSA | `group` | `peer_sigalg` | cert signature |
|---|---|---|---|---|---|---|
| CRuby 4.1.0 trixie (openssl 4.1.0, OpenSSL 3.5.10) | ok | ok | ok | yes | yes | yes |
| CRuby 4.0.10 trixie (openssl 4.0.2, OpenSSL 3.5.10) | ok | ok | ok | yes | yes | yes |
| TruffleRuby 40.1.1 (openssl 4.0.2, OpenSSL 3.5.9) | ok | ok | ok | yes | yes | yes |
| CRuby 4.1.0 bookworm (openssl 4.1.0, OpenSSL 3.0.22) | fail | ok | fail | no method | no method | yes |
| CRuby 2.7.8 bullseye (openssl 2.1.4, OpenSSL 1.1.1n) | fail | ok | fail | no method | no method | yes |
| JRuby 10.1.3.1, JDK 21.0.13.1 (BCJSSE 1.86) | fail | ok | fail | no method | no method | yes |
| JRuby 10.1.3.1, JDK 25.0.5.1 (BCJSSE 1.86) | ok | ok | fail | no method | no method | yes |
| JRuby 10.1.3.1, JDK 27.0.1.1 (BCJSSE 1.86) | ok | ok | fail | no method | no method | yes |

- "cert signature" is `peer_cert_chain` + `X509::Certificate#signature_algorithm`;
  the DER OID also reads everywhere. Names differ by engine for the same
  certificate: `ecdsa-with-SHA256` (OpenSSL) and `SHA256withECDSA` (JRuby);
  compare OIDs. ML-DSA-65 reads as `ML-DSA-65` / `2.16.840.1.101.3.4.3.18`.
- When `group` exists it returned `X25519MLKEM768` (PQ) or `x25519` (classic);
  `peer_sigalg` returned `ecdsa_secp256r1_sha256` or `mldsa65`, matching the server.
- `sigalg` (our own signature, no client certificate here) returns nil.
- `tmp_key` cannot indicate PQ: it is nil for X25519MLKEM768, `X25519` for classic.
- **JRuby on JDK 25/27 negotiates PQ but cannot observe it.** Ruby sees a
  successful handshake with no way to tell X25519MLKEM768 from x25519.
- ML-DSA: stacks on OpenSSL 1.1.1/3.0 and JDK 25/27 did not offer any ML-DSA
  scheme. With an X25519 ML-DSA server instead, OpenSSL 3.0, JDK 21 and SunJSSE
  on 21/25/27 also end in `no suitable signature algorithm` (2.7.8 not run).

## JRuby

- jruby-openssl 0.19.4 (bundled) and 0.19.7 (gem, JDK 21 and 25) behaved the same.
- The JSSE provider is **BouncyCastle** (bctls 1.86.1) by default.
  `-Djruby.openssl.provider.ssl=false` selects the JDK's SunJSSE; on JDK 21 and 25
  (PQ and ML-DSA profiles) and JDK 27 (classic-certificate PQ and ML-DSA) the
  outcome was the same as with BouncyCastle.
- X25519MLKEM768 is offered by default on JDK 25.0.5.1 and 27.0.1.1, not on
  JDK 21.0.13.1. A plain Java client (SunJSSE) shows the same, so JDK 25.0.5.1
  has it too, not only JDK 27.
- On JDK 21, `-Djdk.tls.namedGroups=X25519MLKEM768,x25519` did not enable it with
  either provider. Why BCJSSE does not offer it there was not investigated.
- `-Djdk.tls.namedGroups` does restrict the offer (`x25519` on JDK 25: the PQ
  server rejects the client). `SSLContext#groups=` and `#ecdh_curves=` are absent.
- `-Djdk.tls.client.SignatureSchemes=mldsa65,...` did not make ML-DSA work.

### No supported Java API for the negotiated group or signature scheme

Checked with `javap`: `SSLSession`, `ExtendedSSLSession`, `SSLSocket`, `SSLEngine`,
`SSLParameters`, `HandshakeCompletedEvent` (JDK 21, 25, 27) and
`BCExtendedSSLSession`, `BCSSLConnection`, `BCSSLSocket`, `BCSSLEngine`,
`BCSSLParameters` (bctls 1.86.1). `get/setNamedGroups` and
`get/setSignatureSchemes` configure the offer.
`getPeerSupportedSignatureAlgorithms` is not the negotiated scheme.

BouncyCastle does keep the group internally
(`org.bouncycastle.tls.SecurityParameters#getNegotiatedGroup`). Getting there
would take reflection into jopenssl's private `SSLSocket.engine` and then into
non-public BouncyCastle fields. Not attempted.

## The plugin gem on these runtimes

| | JRuby (JDK 25) | TruffleRuby 40.1.1 | CRuby 4.1.0 bookworm |
|---|---|---|---|
| `gem install` of the built gem | ok | ok | ok |
| diagnose `pq_tls_policy_runtime` | unavailable | available | unavailable |
| cert signature `pq_observe` / `pq_required` | traces / raises `Violation` | same | same |
| key exchange `pq_required` | `UnsupportedRuntime` | connects (PQ default server) | `UnsupportedRuntime` |

- On JRuby, `openssl ~> 4.0` is satisfied by `openssl-4.1.0-java`, a gem that
  contains only documentation. `require "openssl"` still loads jruby-openssl.
- The certificate signature policy works alone on JRuby, but a server with an
  ML-DSA key fails the handshake before the policy runs. A classic leaf signed by
  an ML-DSA CA was not tested.
- The `UnsupportedRuntime` message advises "OpenSSL 3.5 or newer, such as
  ruby:4.0.5-trixie", which does not help a JRuby user.
- Diagnose output differs by engine as follows: `group` and
  `ssl_context_groups_setter` are both `unavailable` on JRuby (JDK 21 and 25);
  only `group` is on OpenSSL 3.0; all `available` on CRuby trixie and TruffleRuby.

## Reproducing

```sh
script/probe-tls-observability-docker
PROBE_IMAGES=jruby:10.1.3.1-jdk25 PROBE_JAVA_OPTS=-Djdk.tls.namedGroups=x25519 \
  script/probe-tls-observability-docker
```

The driver exits non-zero if any handshake fails, which is expected for the
"fail" cells. There is no official JRuby image for JDK 27; this was used:

```dockerfile
FROM eclipse-temurin:27-jdk
COPY --from=jruby:10.1.3.1-jdk25 /opt/jruby /opt/jruby
ENV PATH=/opt/jruby/bin:$PATH
```
