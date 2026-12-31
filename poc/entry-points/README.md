# Where a TLS policy can be selected and delivered (PoC, #29)

Experimental. Not part of the released gem; `lib/` is unchanged. Setting names
marked *proposed* are read by this PoC only.

Traced on Ruby 4.1.0 with RubyGems/Bundler 4.1.4 and master 28f0c18b; the
matrices ran on stock 4.1.4 and master with a stand-in client, and on master
with the #28 patch plus `process-requirements.patch`.

## Findings

1. A `RUBYOPT=-r` boot file (stand-in for `gem`/`bundle` doing this themselves)
   covers all 14 callers tested. A `rubygems_plugin.rb` covers only `gem`.
2. Selection can be captured at startup and resolved at the first connection:
   no OpenSSL, parser or gem is loaded before that.
3. A project can turn Bundler's certificate verification off or swap its trust
   anchors (`.bundle/config`), ahead of the user's environment. The application
   layer must handle it; a policy checked after the handshake is not enough for
   a swapped CA.
4. Bundler fetches its locked version before the Gemfile, and re-executes. Only
   state in the environment or files survives that.
5. A Gemfile is Ruby code and can disarm any in-process policy.

## Order of events

| Caller | Order up to the first connection (`C`) | Project input read before `C` |
|---|---|---|
| `gem install`/`fetch` | gemrc, plugins, `C` | none |
| `bundle install`/`update`/`lock`/`outdated` | settings, Gemfile, gemrc, `C` | `.bundle/config`, Gemfile, lockfile |
| `bundle exec`, `bundler/setup`, auto-install on | settings, Gemfile, `reset!`, Gemfile, gemrc, `C` | the same |
| `bundle install`, locked Bundler missing | settings, gemrc, `C`, `exec`, again | `.bundle/config`, lockfile |
| the same under `bundler/setup` | ..., Gemfile, `C`, `exec` of **the application script** | all |
| `plugin` line in Gemfile | `C` while the Gemfile is evaluated | all |
| library using `Gem::RemoteFetcher` | gemrc, `C` | none |
| `bundler/inline` | settings, inline block, `fork`, gemrc, `C` | settings, the script |

Plugins load after Bundler's metadata connection, or never. RubyGems activates
an installed Bundler matching `BUNDLED WITH` without any re-exec.

## Library and application

**Library** (`lib/poc_entry.rb`): `PocEntry.use(hash)` takes declarative data
and reads no configuration. It adds to what is required; refusal is rescuable.

**Application** (`lib/poc_entry/application.rb`, started by `boot.rb`): chooses
by the commands' own conventions, before project code runs.

| Source | Note |
|---|---|
| `RUBYGEMS_TLS_POLICY` (*proposed*, path list) | survives re-exec and subprocesses; a launcher appends to it |
| `tls_policy: /path` in system, user and `GEMRC` gemrc (*proposed*) | read per file: in merged `Gem.configuration` a user file overrides the system one and `--norc` drops both |
| `bundle config` | not used: the project file beats env and user. `BUNDLE_TLS_POLICY` there is warned about and ignored |
| CLI option | not prototyped: needs `gem`/`bundle` changes, unknown to an older locked Bundler |

Every trusted source **adds** a requirement; none overrides. Paths are absolute. Tested: project config, a permissive user env/gemrc against a system
requirement, `--norc`, the launcher option against env, a Gemfile deleting
`ENV`. A system gemrc is a default, not protection from the user. No source
fetches anything.

**Captured at startup:** env values, the raw bytes of each named policy file,
and gemrc path lines (one form only; any other mention is unusable, never
"absent"). Later `ENV`, `chdir` or file changes do not alter it (tested). Each
new process captures again. **Resolved at the first connection,** under a lock:
parse, validate, load the client; a failure is kept and refuses every later
connection. **Trade-off:** a broken policy is silent until something connects.
The JSON parser is PoC code (`json.rb`, no escapes or fractions): `require
"json"` would activate the default gem before Bundler picks the project's.
Pinned `json 99.0.0` works under `bundler/setup` and `bundler/inline`.

## Verification settings (`test/tls_settings.sh`)

Server certificate from an untrusted CA. "Sends" = requests go out.

| Setting | Controlled by | Paths that send without a policy | With `require_authenticated` |
|---|---|---|---|
| `.bundle/config` verify mode 0 or CA | **project** | Bundler metadata and download (beats env `VERIFY_PEER`) | none; setting ignored with a warning |
| env or `~/.bundle/config` verify mode 0 | user | Bundler metadata and download | none |
| gemrc, `GEMRC` `ssl_verify_mode: 0` | user/admin | `gem`, Bundler metadata and download | none |
| env, `~/.bundle/config` CA | user | Bundler paths | same: the user's choice stands |
| gemrc `ssl_ca_cert` | user/admin | all | same |

Same results on 4.1.4 and master. `gem` ignores all `BUNDLE_*`. For the
project rows the application sets `VERIFY_PEER` and a store built from system,
RubyGems, gemrc and user Bundler CA settings on the connection. A policy with
any `reject` action implies authentication. Plain HTTP under a required policy
is refused before connecting. All 14 callers with project verify mode 0 send
nothing under the launcher.

## Lifetime (`test/lifecycle.sh`)

| Across | Env/gemrc selection (boot via `RUBYOPT`) | `PocEntry.use` |
|---|---|---|
| `fork` | kept | kept |
| `exec`, `spawn`, `with_unbundled_env` | captured again | lost |
| Bundler version re-exec | captured again | lost (the script may call it again) |
| cleared environment, or no `RUBYOPT` | **lost** | lost |

An open pooled connection is not re-checked or re-reported, also after `fork`.

The process-wide append-only list is a prototype. Alternatives, not built:

| Alternative | Cost |
|---|---|
| application-owned context passed down | about 20 places obtain a fetcher or pool, most through the `Gem::RemoteFetcher.fetcher` singleton |
| fiber-storage scope | ends with its block while pooled connections and threads outlive it |
| set-once `Gem.configuration` entry | replaceable by any code; merged files override each other |

## Startup

Processes that connect to nothing, measured with `script/startup-cost` of
`research/startup-cost` (stock 4.1.4, and the patched master). "Policy" means
the boot file with a policy configured.

| Case | No policy | Policy | Activated specs, parsers, OpenSSL |
|---|---|---|---|
| `ruby`, `gem`, `bundle`, `bundle exec` | +3 features | +3 features | none added |
| `ruby --disable-gems` | +4 (with `rbconfig`) | +4 | none; `Gem` stays undefined |

A three-round timing trial was noise-bound and supports no claim.

## Outcomes and output

No policy: no output. Unusable policy: refused before TCP. Report-only: one
line per handshake. Refusal: one line, then the client's `ViolationError` (a
`SecurityError`) or, with the stand-in, a `SystemExit`. Lines use result fields
only; a source URL password was checked not to appear.

## Limits and open questions

- RubyGems has no way to get data into Bundler before its first connection
  short of `RUBYOPT`, nor into fetchers it builds itself (the patch here).
- The stand-in does not check a requirement added after a connection is pooled,
  and does not detect a verify callback that accepts a failure.
- Results are only stored and `exec` skips `at_exit`: the PoC overrides
  `Results#record` to print. Should the client offer that?
- Should the applications replace project verification settings, or refuse?
- Untested: Bundler 2.4 or older (`::Net::HTTP`), proxies, `gem push`,
  redirects, resumption, Windows paths, non-CRuby, the real `pq-bundle`.

## Run
```sh
test/run.sh DIR [IMAGE]            # no network; DIR holds bundler-4.1.3.gem
trace/run.sh /tmp/out DIR [IMAGE]  # order of events
```

For master or the patched tree, run `ruby setup.rb` in a copy (with #28's
`rubygems.patch`, then `process-requirements.patch`), commit the image and pass
it as IMAGE.
