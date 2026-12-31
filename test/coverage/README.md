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

## Limits

- Without `local_port` in the trace, connections to one host are
  interchangeable: a missing and a duplicate report cancel out.
Not tested at all:

- certificate signature scopes other than `leaf`
- HTTP and HTTPS proxies, mirrors, client certificates, custom CA settings
- HTTP sources, git sources, Bundler plugins, multiple sources in one Gemfile
- `gem fetch`, `gem update`, `gem update --system`, `gem yank`, `gem owner`,
  `gem signin`, `bundle add`, `bundle cache`, `bundle plugin install`
- resumed TLS sessions, IPv6, HTTP keep-alive timeouts
- redirects or retries of pushes
- a dropped connection other than the first request of a run
- embedded use through the launcher or binstub, which only replace `bundle`
- the binstub found through `PATH`; it is run by its full path
