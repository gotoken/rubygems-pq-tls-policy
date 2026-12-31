# Where a TLS policy can be selected (PoC, #29)

Experimental. Not part of the released gem; `lib/` is unchanged. Every setting
name below marked *proposed* is read by this PoC only.

## Order of events

Traced on Ruby 4.1.0 with RubyGems/Bundler 4.1.4 and with RubyGems master
28f0c18b (4.2.0.dev): the order was the same in all 18 scenarios.
`plugins` means installed `*_plugin.rb` files; every HTTPS connection is to a
local fixture in a container without network.

| Caller | Last place a policy can be selected before connecting | Order up to the first connection | Read by then |
|---|---|---|---|
| `gem install`/`fetch` | gemrc, plugins | gemrc, plugins, fetcher, **connect** | gemrc, env |
| `bundle install`/`update` | Bundler settings, Gemfile | settings, Gemfile, gemrc, fetcher, **connect**, then plugins | all |
| `bundle lock`/`outdated` | Bundler settings, Gemfile | settings, Gemfile, gemrc, **connect** (plugins never loaded) | all |
| `bundle exec`, auto-install off | -- | no connection | |
| `bundle exec`, auto-install on | settings, Gemfile | settings, Gemfile, `reset!`, settings, Gemfile, gemrc, **connect** | all |
| `bundle install`, locked Bundler missing | env, settings only | settings, gemrc, **connect**, `exec`, then as `install` | **not Gemfile**, not plugins |
| `plugin` line in Gemfile | during Gemfile evaluation | settings, Gemfile, gemrc, **connect** | Gemfile only partly |
| library using `Gem::RemoteFetcher` | the caller's own code | gemrc, fetcher, **connect** (no plugins) | gemrc, env |
| `bundler/inline` | the script, before `gemfile` | `reset!`, settings, inline block, `fork`, gemrc, **connect** (in the child), `reset!`, **connect** (parent) | env, settings |
| `bundler/setup`, auto-install off | -- | no connection | |
| `bundler/setup`, auto-install on | settings, Gemfile | settings, Gemfile, `reset!`, settings, Gemfile, gemrc, **connect** | all |
| `bundler/setup`, auto-install on, locked Bundler missing | settings, Gemfile | ..., Gemfile, `reset!`, gemrc, **connect**, `exec` of **the application script**, all again | all |

## Findings

1. In Bundler, gemrc is read lazily, at the first remote fetch and after the
   Gemfile. Plugins load after the first metadata connection, or never.
2. Before Bundler fetches its own locked version, only env, `.bundle/config`
   (project and user) and `Gemfile.lock` have been read. The Gemfile has not,
   except under `bundler/setup` auto-install.
3. `require "bundler/setup"` can fetch a Bundler and `exec` the application
   script again. Code before the `require` runs twice; in-process state is lost.
4. RubyGems activates an installed Bundler matching `BUNDLED WITH` without any
   re-exec. So the project picks which Bundler version runs, including old ones
   that use the unhooked `::Net::HTTP`.
5. Project input is read before the first connection: `.bundle/config`, which
   **takes precedence over environment variables** for every Bundler setting
   (temporary > local > env > global); the Gemfile, which is Ruby code; and
   `Gemfile.lock`. `BUNDLE_APP_CONFIG` moves the "local" file (the official
   Ruby images set it to `/usr/local/bundle`).
6. User/administrator input: environment, `~/.gemrc` or XDG gemrc, the system
   gemrc (`/usr/local/etc/gemrc` in this image), `GEMRC` files, and
   `~/.bundle/config`. There is no project-level gemrc.

## Which policy reaches which caller

Server offering only X25519, policy requiring X25519MLKEM768. "Reached" means
refused with no request at the server.

| Delivery | Reached | Missed (requests sent) |
|---|---|---|
| launcher (`bin/policy-exec`, sets env and `RUBYOPT=-r`) | all 14 callers, stock 4.1.4 and patched master | none |
| `rubygems_plugin.rb` + env, existing API | `gem install`, `gem fetch` | every Bundler caller (lock/outdated/plugin succeed), library (succeeds) |

The callers: the two `gem` commands; bundle install, update, lock, outdated,
exec with auto-install, version switch, plugin; library; inline; setup with
auto-install (with and without a version switch); `bundle exec` subprocess.
With a compliant server all 14 proceed under the launcher.

## Handing over data

`PocEntry.configure` resolves sources at boot and hands plain policies to a
client: the #28 `Gem::TLSPolicy` when present, else a stub that hooks
`Gem::Net::HTTP#connect` and records arrival. `PocEntry.use(hash)` is the
explicit caller argument (`examples/library.rb`).

| Convention | Scope, lifetime | Verdict |
|---|---|---|
| gemrc `tls_policy:` (*proposed*) | system/user; re-read by every process | read per file: in the merged `Gem.configuration` a user file overrides the system one, and `--norc` drops both |
| `RUBYGEMS_TLS_POLICY` (*proposed*, path list) | process tree; survives re-exec and subprocesses if set before Bundler loads | used; appending adds a requirement |
| `bundle config` key | project file beats env and user | not used; a project `BUNDLE_TLS_POLICY` is ignored with a warning |
| CLI option (not prototyped) | one command; survives re-exec through `ARGV`, not subprocesses | needs `gem`/`bundle` changes; an older locked Bundler would not know it |
| explicit argument | the process and forks; lost at `exec` | libraries only |
| launcher (stand-in; `pq-bundle` is separate work) | what it starts | covers everything traced; opt-in, running `bundle` directly skips it |

Precedence: there is none. Each trusted source **adds** a requirement and a
connection must pass all of them, so no source can relax another.

## Trust rule

Project data cannot select or change a policy: only env, system gemrc, user
gemrc and `GEMRC` files are read, paths must be absolute (no lookup inside the
project), and the selection is made at boot, before project code. Tested:
project `.bundle/config`, a permissive user env or gemrc against a system
requirement, `--norc`, the launcher option against env, a Gemfile deleting
`ENV`. A system gemrc is a default, **not** protection from the user, who can
unset the launcher. A Gemfile is Ruby code and can disarm the client (the test
reproduces it). Restrict-only project policies would be safe with the same
conjunction, but are not enabled. No source fetches anything: only local files.

## Outcomes

| Case | Outcome |
|---|---|
| no policy | nothing further loaded, no output |
| relative path, missing file, not JSON, unknown key or version | exit 1 before any handshake; never treated as "no policy" |
| client unavailable, policy can reject | refuse; report-only policy: warn and continue (unit test only) |
| report-only mismatch | one line per handshake, continues |
| refusal | one line, exit 1 (CLI) or a rescuable exception (`PocEntry.use`) |

```
[tls-policy] reject index.rubygems.org:443 (RUBYGEMS_TLS_POLICY) key_exchange=mismatch(x25519) reject: x25519 is not in allowed_groups
```

Lines come from result fields only; a source URL with a password was checked
not to appear in trace-only and refusal output.

## Startup work

`$LOADED_FEATURES` / activated specs, `ruby -e` on 4.1.0, patched master:
no boot 36 / 0; boot without policy 52 / 1 (reading gemrc); with policy
62 / 2. The stock stub loads `Gem::Net::HTTP` eagerly (91 / 3). Boot activates
default gems (`etc`, `json`) before Bundler resolves; a conflict with a Gemfile
that pins another version is possible and untested.

## What existing APIs cannot do

1. Get data into Bundler before its first connection, short of `RUBYOPT`.
2. Get data into fetchers that RubyGems and Bundler construct themselves. #28
   takes constructor arguments; `process-requirements.patch` (on top of it)
   adds an append-only process list that every connection also has to pass,
   and puts it in the pool keys.
3. Combine two policies in one: `leaf` and `chain_any` rules, or two actions on
   different lists, do not merge. The patch checks a list instead.
4. Report in time: results are only stored, and `exec` skips `at_exit`. The
   PoC overrides `Results#record` on its own instance.
5. Fail cleanly: a `StandardError` refusal is swallowed by Bundler's
   self-install or ends in its unexpected-error report, and the plugin loader
   swallows a provider's error and carries on. The CLI path exits instead.
6. Bundler's own `ssl_verify_mode` and `ssl_ca_cert` are ordinary settings, so
   a project file can override them; a policy only adds checks after them.

## Run

```sh
gem fetch bundler -v 4.1.3                 # in an empty directory, DIR
test/run.sh DIR [IMAGE]                    # unit tests and caller matrix, no network
trace/run.sh /tmp/out DIR [IMAGE]          # order of events
python3 -I trace/normalize.py /tmp/out
```

For master or the patched tree, run `ruby setup.rb` in a copy (with #28's
`rubygems.patch`, then `process-requirements.patch`), commit the image and pass
it as IMAGE.

Untested: locked Bundler 2.4 or older (uses `::Net::HTTP`), proxies, `gem push`,
redirects, resumed sessions, non-CRuby, the real `pq-bundle` launcher.
