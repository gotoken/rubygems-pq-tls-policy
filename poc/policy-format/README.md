# Policy and result format (PoC, version 1)

Shared by the infrastructure PoC (#28) and the application PoC (#29). It is experimental and is not part of the released gem.

Both sides are plain data (JSON types only): no code, no class names, no gem names, no callbacks.

## Policy

```json
{
  "version": 1,
  "key_exchange": {
    "allowed_groups": ["X25519MLKEM768"],
    "on_mismatch": "reject",
    "on_unavailable": "reject"
  },
  "certificate_signature": {
    "allowed_algorithms": ["2.16.840.1.101.3.4.3.17"],
    "scope": "leaf",
    "on_mismatch": "report",
    "on_unavailable": "report"
  }
}
```

- Either rule may be left out. A policy with no rule is valid and checks nothing.
- `on_mismatch` and `on_unavailable` are `reject` or `report`. Both are required, so there is no hidden default.
- `scope` is `leaf`, `chain_any` or `chain_all`, evaluated on the chain sent by the peer.
- Group names compare case-insensitively. Algorithms are OIDs or names; producers should prefer OIDs, because names differ by engine.
- Lists must not be empty. Unknown keys, unknown values and unknown versions are errors. A consumer must refuse them, not ignore them.
- PQ algorithm names appear only in policies. The consumer has no algorithm defaults.

## Result

One result per TLS handshake, including rejected ones.

```json
{
  "version": 1,
  "connection": { "host": "localhost", "port": 8443, "tls_version": "TLSv1.3", "cipher": "TLS_AES_256_GCM_SHA384", "resumed": false },
  "decision": "reject",
  "checks": [
    { "rule": "key_exchange", "status": "mismatch", "observed": ["x25519"], "action": "reject", "reason": "x25519 is not in allowed_groups" }
  ]
}
```

- `status` is `match`, `mismatch`, `unavailable` (the API is missing or returned nothing), `not_applicable` or `error` (evaluation failed).
- `action` is `allow`, `report` or `reject`. `error` always gives `reject`.
- `decision` is `reject` if any check rejects, otherwise `allow`.
- A result never holds credentials, headers, paths or query strings.

`fixtures/cases.json` lists policies with their expected validity, and evaluation cases with the expected statuses and decision. Both PoCs must pass it.
