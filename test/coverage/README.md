# Coverage scenarios

Runs real `bundle` and `gem` commands against a local TLS fixture and compares
the client's `[rubygems:tls]` trace with the server's records.

```sh
script/coverage-docker --preload /work/lib/rubygems_plugin.rb          # all scenarios
script/coverage-docker --entry pq-bundle --policy-gem /work/tmp/coverage/policy.gem install lock
```

The script downloads the Bundler gems once (`tmp/coverage/bundler-gems`, or
`BUNDLER_GEMS_DIR`), then runs in a container with `--network none` where the
fixture names resolve to loopback addresses. `COVERAGE_IMAGE` selects the image.
Paths given to options are paths inside the container (the repository is `/work`).

Build the gem for `--policy-gem` with
`gem build rubygems-pq-tls-policy.gemspec --output tmp/coverage/policy.gem`.

## Options

`--entry CMD` replaces `bundle`, `--gem-entry CMD` replaces `gem`, `--preload FILE`
adds it to `RUBYOPT`, `--policy-gem FILE` installs the gem into the cold
`GEM_HOME` (its executables are on `PATH`), `--variant`, `--policy`,
`--cert ML-DSA-44`, `--timeout`, `--work DIR` (keeps logs) and `--verbose`.

Each scenario starts with an empty `HOME`, `GEM_HOME` and `BUNDLE_USER_HOME`.
Standard output has one JSON result per scenario and variant; the table goes to
standard error. The exit status is nonzero if any of them failed.

## What passes

- Every successful server handshake has exactly one client report with the same
  host and group, and every report has a handshake.
- No request arrives on a connection using a group other than `X25519MLKEM768`,
  or on a listener that is noncompliant in that run.
- Compliant: the command succeeds. Noncompliant: it fails and prints a policy
  violation.
- `old-bundler-*`: either covered as above, or refused with a message and no
  unreported handshake.

A failure can be a real gap in the policy, not a broken scenario.

## Files

- `server.rb CONFIG.json`: raw TLS listeners. It logs connection, handshake,
  request (method and path only) and close events. Listener keys: `name`,
  `bind`, `port`, `groups`, `cert`, `key`, `root`, and the behaviors
  `close_after_response`, `drop_once`, `groups_after`, `redirect`, `require_auth`.
- `compare.rb SERVER_LOG CLIENT_OUTPUT [--allowed-groups LIST]
  [--expect-no-requests LISTENER]`
- `repo.rb`, `certs.rb`: fixture gems with compact and legacy indexes, and a
  throwaway CA.
- `scenarios.rb`: scenario definitions.

## Limits

- The trace line has no port, so reports are matched to handshakes by host and
  group. Each listener has its own host name, but connections to one host are
  interchangeable.
- `require_auth` is implemented in the server and used by no scenario.
- Certificate signature policy, proxies, mirrors, HTTP sources, git sources and
  `inline` are not covered.
- A dropped connection is only tried on the first request of a run.
