# Where a TLS policy can be selected (PoC, #29)

Experimental. Not part of the released gem. Nothing here changes `lib/`.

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

## Reproduce

```sh
gem fetch bundler -v 4.1.3            # in an empty directory, DIR
trace/run.sh /tmp/out DIR             # ruby:4.1.0-trixie, --network none
python3 -I trace/normalize.py /tmp/out
```

For master, commit an image after `ruby setup.rb` in a copy of
ruby/rubygems, and pass it as the third argument of `run.sh`.
