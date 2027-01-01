# Coverage scenarios

Runs real `bundle` and `gem` commands against a local TLS fixture and compares
the client's `[rubygems:tls]` trace with the server's records.

```sh
script/coverage-docker --preload /work/lib/rubygems_plugin.rb          # all scenarios
COVERAGE_RUN=test/coverage/launcher-run script/coverage-docker \
  --entry pq-bundle --policy-gem /work/tmp/coverage/policy.gem install lock
script/coverage-check binstub enforce                               # what CI runs
```

The script downloads the Bundler gems once (`tmp/coverage/bundler-gems`, or
`BUNDLER_GEMS_DIR`), then runs in a container with `--network none` where the
fixture names resolve to loopback addresses. `COVERAGE_IMAGE` selects the image.
Paths given to options are paths inside the container (the repository is `/work`).

Build the gem for `--policy-gem` with
`gem build rubygems-pq-tls-policy.gemspec --output tmp/coverage/policy.gem`.

## Options

`--entry CMD` replaces `bundle` (`--entry binstub` writes a binstub with the
installed gem into a path containing a space and runs that),
`--gem-entry CMD` replaces `gem`,
`--ruby-entry CMD` replaces `ruby` in embedded scenarios, `--timeline` adds an
event timeline, `--preload FILE`
adds it to `RUBYOPT`, `--policy-gem FILE` installs the gem into the cold
`GEM_HOME` (its executables are on `PATH`), `--variant`, `--policy`,
`--cert ML-DSA-44`, `--skip`, `--timeout`, `--work DIR` (keeps logs) and `--verbose`.

Each scenario starts with an empty `HOME`, `GEM_HOME` and `BUNDLE_USER_HOME`.
Standard output has one JSON result per scenario and variant; the table goes to
standard error. The exit status is nonzero if any of them failed.

The `status` of a result is one of:

- `pass`
- `fail`
- `n/a`: with `--entry pq-bundle` or `binstub`, the scenario runs `ruby` or
  `gem` and so does not go through that entry point. It is not run.
- `known gap`: see below.

## Policy modes (`--policy`)

| mode | client environment | expected |
|---|---|---|
| `enforce` (default) | `..._KEY_EXCHANGE_POLICY=pq_required`, trace on | see below |
| `observe` | key exchange trace only | succeeds, also against classic servers; every handshake reported once |
| `trace-cert` | certificate signature trace only | as `observe`, with certificate reports |
| `none` | no policy variables | succeeds and prints nothing of this gem's; `pq-bundle` prints exactly its one-line notice per command |

`cert-required` and `cert-observe` run only under `enforce`; they set the
certificate policy themselves. Their compliant server has an ML-DSA-44
certificate, the noncompliant one an EC certificate.

## What passes under `enforce`

- Every successful server handshake has exactly one client report with the same
  host and group, and every report has a handshake.
- No request arrives on a connection using a group other than `X25519MLKEM768`,
  or on a listener that is noncompliant in that run.
- Compliant: the command succeeds. Noncompliant: it fails and prints a policy
  violation.
- `old-bundler-*`: either covered as above, or refused with a message and no
  unreported handshake.

Two expectations depend on the image's Bundler:

- `old-bundler-preloaded` first runs plain `bundle` with no policy. Where that
  fails (two Bundlers in one process, unless the newer one is a default gem), a
  run that does not enforce must fail with the same exit status, error and
  number of handshakes.
- `launcher-update-bundler` with Bundler older than 2.7, which never contacts
  rubygems.org for `update --bundler`: the noncompliant run must succeed
  without a connection to it.

## Boundary scenarios

Their servers are compliant in the only variant they run (listed as
`noncompliant`, the variant a required policy must reject).

| scenario | under `enforce` | under `observe`, `trace-cert` |
|---|---|---|
| `plain-http-source`, `plain-http-mirror` (Bundler), `plain-http-gem-install`, `plain-http-gem-fetch` | fails with the plain HTTP message; the port 80 listener of the fixture sees no TCP connection | succeeds over plain HTTP; one warning per host |
| `verify-none-bundler-env` (`BUNDLE_SSL_VERIFY_MODE=0`), `verify-none-project-config` (the project's `.bundle/config`), `verify-none-gemrc` | fails with the authentication message; no request and no `authenticated=true` | succeeds; `authenticated=false` is reported |
| `project-ca` (the fixture's CA is named only by `BUNDLE_SSL_CA_CERT` in the project's `.bundle/config`; `bundle lock`) | as any other run, reported `authenticated=true` | the same |
| `combined-policies` (both required; the noncompliant server fails both) | one error naming both checks, both trace lines, no request | not run |
| `bundler-2.5.7`, `bundler-2.5.23`, `bundler-2.6.9`, `bundler-4.0.26`, `launcher-bundler-2.7`, `version-switch` (4.1.3) | as any other run | as any other run |
| `old-bundler-2.5.6` | refused before any connection by `pq-bundle` and the binstub | not run: its downloads fail when the policy is loaded first |
| `untested-bundler` (Bundler 4.1.3 renumbered 4.99.0), `prerelease-bundler` (4.1.99.rc1) | refused before any connection | succeeds with one warning |
| `untested-bundler-allowed`, `prerelease-bundler-allowed` (the same, with the override) | as any other run, with one warning | succeeds with one warning |
| `newer-patch-bundler` (4.1.99) | probed, then as any other run, with one warning | succeeds with one warning |
| `newer-patch-bundler-outside` (4.1.98, metadata over `::Net::HTTP`) | `pq-bundle` and the binstub refuse it before any connection. The plugin alone is too late for its metadata. | not run |
| `untested-rubygems-gem-fetch` (this RubyGems renumbered 4.99.0) | `gem list` and `gem install --local` work; `gem fetch` is refused before any connection | succeeds with one warning |
| `newer-patch-rubygems-gem-fetch` (renumbered 4.1.99) | probed, then `gem fetch` is checked, with one warning | succeeds with one warning |

The two RubyGems scenarios run under every entry, although `gem` does not go
through `pq-bundle`.

Bundler's `ssl_verify_mode` applies to its own metadata connections; gem
downloads go through RubyGems and stay verified, so an observing run reports
both `authenticated=false` and `authenticated=true`.

## Known gap

Bundler older than 2.5.0 fetches metadata outside the check. Under `observe`
and `trace-cert`, an `old-bundler-*` run is a `known gap` only if the command
succeeds, the client warns once that this metadata is not covered, the single
unreported handshake is the one to `gems.test` carrying `/versions` and
`/info/pqfix_base`, and every other check holds. Anything else fails.

## Embedded and control scenarios

| scenario | what it checks |
|---|---|
| `inline` | `bundler/inline` |
| `setup-auto-install`, `setup-without-auto-install` | `require "bundler/setup"`; without auto-install nothing is fetched |
| `exec-auto-install` | `bundle exec` installing on demand |
| `remote-fetcher` | `Gem::RemoteFetcher` used by an application |
| `connection-reuse` | several requests on one connection, one report |
| `unrelated-traffic` | the application's own `::Net::HTTP` and OpenSSL connections to classic servers are neither reported nor blocked |
| `auth-source-credentials`, `auth-401` | a source URL with credentials; credentials are not reported |

`requests_per_handshake` in a result tells handshakes apart from requests on a
reused connection.

## Timeline

`--timeline` preloads `probe.rb` in front of the client and adds a `timeline`
array: process starts, policy selected, first connect, first connection and
handshake seen by the server, decision, first report, first origin request and
execs, in milliseconds from the first client command. The probe uses
`TracePoint`, so do not use these runs for performance measurements. A report's
time is when the runner read the line, which can be later than the event.

A failure can be a real gap in the policy, not a broken scenario.

A trace line with `local_port=N` is matched to the server's accept with that
peer port, in log order if a port is reused. Lines without it are matched by
counts; the result's `matching` field says which was used.

## Recorded results

`script/coverage-matrix` runs the scenarios in every policy mode with installed
plugin auto-loading, `RUBYOPT` preload, `pq-bundle` and the binstub, and writes
[results/matrix.md](results/matrix.md). Its stock `bundle` column comes from the
earlier [results/baseline.md](results/baseline.md), kept as recorded before the
launcher existed. The credential scenarios are run separately. The
`observe` and `trace-cert` runs in that baseline fail because that
revision of `lib/` installs no hook when only a trace variable is set
([#27](https://github.com/gotoken/rubygems-pq-tls-policy/issues/27)). The
`inline` report gap comes from `bundler/inline` installing in a forked process
with `$VERBOSE = nil`, which silences `Kernel#warn`.

## In CI

`script/coverage-check ENTRY enforce|observe` runs `pq-bundle` or `binstub` on
stock `ruby:4.1.0-trixie` and requires every scenario in its list to run with
the listed outcome. Add a new scenario to that list.

## Files

- `server.rb CONFIG.json`: raw TLS listeners. It logs connection, handshake,
  request (method and path only) and close events. Listener keys: `name`,
  `bind`, `port`, `groups`, `cert`, `key`, `root`, and the behaviors
  `close_after_response`, `drop_once`, `groups_after`, `redirect`, `require_auth`.
- `compare.rb SERVER_LOG CLIENT_OUTPUT [--allowed-groups LIST]
  [--expect-no-requests LISTENER] [--certificate]`
- `repo.rb`, `certs.rb`: fixture gems with compact and legacy indexes, and a
  throwaway CA.
- `scenarios.rb`: scenario definitions.

## What the results mean

Tested combinations are the rows and columns of
[results/matrix.md](results/matrix.md): the scenarios here, on
`ruby:4.1.0-trixie` (RubyGems 4.1.4, OpenSSL 3.5), per entry point and policy
mode. Nothing else is implied by a `pass`.

Known gaps, which the matrix shows as `known gap` or as a failing plugin
column:

- Bundler older than 2.5.7 when only observing (see above).
- Plugin auto-loading and `RUBYOPT` preloading do not fail a command when
  Bundler recovers from a rejected connection, and auto-loading starts after
  Bundler began to fetch. Only `pq-bundle` and the binstub close these.

Out of scope, never checked by any entry point: connections that are not made
through RubyGems' HTTP client (the application's own `::Net::HTTP` and OpenSSL
use, `git`, extension builds, child processes).

## Limits

- Without `local_port` in the trace, connections to one host are
  interchangeable: a missing and a duplicate report cancel out.
- A scenario result does not show which connection a client line belongs to
  beyond `local_port`; request counts come from the server only.

Not tested at all:

- certificate signature scopes other than `leaf` (see
  `script/cert-signature-integration`)
- HTTPS through a proxy, client certificates, custom CA settings other than
  `SSL_CERT_FILE` (a CONNECT proxy is in `test/enforcement_test.rb`)
- redirects to plain HTTP, which RubyGems refuses itself (also there)
- git sources, Bundler plugins, multiple sources in one Gemfile
- `gem update`, `gem update --system`, `gem yank`, `gem owner`,
  `gem signin`, `bundle add`, `bundle cache`, `bundle plugin install`
- resumed TLS sessions, IPv6, HTTP keep-alive timeouts
- redirects or retries of pushes
- a dropped connection other than the first request of a run
- embedded use through the launcher or binstub, which only replace `bundle`
- the binstub found through `PATH`; it is run by its full path
- Bundler 2.5.8 to 2.5.22, 2.6.0 to 2.6.8, 2.7.0, 2.7.1, 4.0.x other than
  4.0.26 and 4.1.0 to 4.1.2 under these scenarios, and every runtime other
  than the image above
