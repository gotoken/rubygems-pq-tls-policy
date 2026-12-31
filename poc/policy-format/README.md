# Policy and result format (PoC, version 1, draft)

Shared by the infrastructure PoC (#28) and the application PoC (#29). It is experimental and is not part of the released gem. Version 1 is still a draft and changed on 2026-12-31 (see the end).

Both sides are plain data (JSON types only): no code, no class names, no gem names, no callbacks.

## Policy

```json
{
  "version": 1,
  "require_authenticated": true,
  "key_exchange": {
    "allowed_groups": ["X25519MLKEM768"],
    "on_mismatch": "reject",
    "on_unavailable": "reject"
  },
  "certificate_signature": {
    "allowed_algorithms": ["2.16.840.1.101.3.4.3.17"],
    "on_mismatch": "report",
    "on_unavailable": "report"
  }
}
```

- Every key except `version` may be left out. A policy with no rule is valid and only observes.
- `on_mismatch` and `on_unavailable` are `reject` or `report`. Both are required, so there is no hidden default.
- `certificate_signature` is about one thing: the algorithm with which **the issuer signed the leaf certificate**. It says nothing about the peer's own key or about the signature the peer made in the handshake (CertificateVerify); neither can be expressed yet. Other certificates are not examined: a client can only see the set the peer sent, not the chain that was verified.
- Group names compare case-insensitively. Algorithms are OIDs or names; producers should prefer OIDs, because names differ by engine.
- Lists must not be empty. Unknown keys, unknown values and unknown versions are errors. A consumer must refuse them, not ignore them.
- PQ algorithm names appear only in policies. The consumer has no algorithm defaults.

### Authentication

A policy only adds checks after the client's normal verification; nothing in it can turn verification off or accept a peer the client would refuse.

- `require_authenticated: true` rejects a connection whose peer was not verified.
- A rule with a `reject` action implies it. A statement about the group or the certificate of an unverified peer proves nothing, so such a policy rejects every connection that is not `verified`, even when the rule itself matches. Writing `require_authenticated: false` next to a `reject` action is an error.
- A policy that only reports still works with verification disabled. Its results are marked `unverified`.

## Result

One result per TLS handshake, including rejected ones.

```json
{
  "version": 1,
  "connection": { "host": "localhost", "port": 8443, "tls_version": "TLSv1.3", "cipher": "TLS_AES_256_GCM_SHA384",
                  "resumed": false, "authenticated": "verified" },
  "decision": "reject",
  "checks": [
    { "rule": "authentication", "status": "match", "observed": ["verified"], "observed_in": "this_handshake",
      "action": "allow", "reason": "certificate chain and host name were verified" },
    { "rule": "key_exchange", "status": "mismatch", "observed": ["x25519"], "observed_in": "this_handshake",
      "action": "reject", "reason": "x25519 is not in allowed_groups" }
  ]
}
```

- `connection.authenticated` is `verified` (chain verification and host name verification were both in force and both succeeded), `unverified`, or `unavailable` (the consumer cannot tell).
- `checks` always starts with `authentication`: `match` for `verified`, `mismatch` for `unverified`, `unavailable`. Its action is `reject` when authentication is required or implied, otherwise `report`.
- `status` is `match`, `mismatch`, `unavailable` (the API is missing or returned nothing) or `error` (evaluation failed).
- `action` is `allow`, `report` or `reject`. `error` always gives `reject`.
- `observed_in` is `this_handshake`, `original_handshake`, or `unknown` when the TLS library does not say whether the session was resumed (`connection.resumed` is then `null`). On a resumed session the certificate and its verification always come from the original handshake. The group comes from this handshake in TLS 1.3 and from the original one in TLS 1.2, where resumption has no key exchange.
- `decision` is `reject` if any check rejects, otherwise `allow`.
- A result never holds credentials, headers, paths or query strings.

`fixtures/cases.json` lists policies with their expected validity, and evaluation cases with the expected statuses, `observed_in` and decision. Both PoCs must pass it. The `observed` input of a case is `authenticated`, `tls_version`, `resumed`, `group` and `leaf_signature_oid` (`null` when not available).

## Changes to the draft

- `scope` is gone. `chain_any` and `chain_all` were evaluated on the set of certificates the peer sent, which a server can extend or shorten at will; only the leaf is examined now. A policy that still has `scope` is refused.
- `not_applicable` is gone; nothing used it.
- New: `require_authenticated`, `connection.authenticated`, the `authentication` check and `observed_in`.
- Fixture input `chain_signature_oids` (list) became `leaf_signature_oid` (string).
