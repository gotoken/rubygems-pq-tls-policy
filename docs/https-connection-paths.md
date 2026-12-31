# HTTPS connection paths in RubyGems and Bundler

Which code opens each TLS connection made by `gem` and `bundle`, and whether the plugin sees it (#23, background in #20).

## How this was measured

A temporary tracer prepended to `Gem::Net::HTTP#connect` and `::Net::HTTP#connect` logged every connection; a catch-all on `OpenSSL::SSL::SSLSocket` (CRuby only) logged one handshake per logged connection, so no other TLS client appeared. Server: a local TLS 1.3 compact-index fixture, plus rubygems.org through an HTTP proxy.

| Runtime | RubyGems / Bundler |
| --- | --- |
| Ruby 4.1.0 | 4.1.4 / 4.1.4 |
| Ruby 4.0.10 | 4.0.20 / 4.0.20 |
| JRuby 10.1.3.1 (JDK 25) | 4.0.23 / 4.0.23 |

TruffleRuby was not tested.

## Connection paths

| Path | Opened by | Connection owner | Class | Seen by the 2.0.0 `HTTPSPool` hook |
| --- | --- | --- | --- | --- |
| Every `gem` request: index, gemspec, `.gem`, push | `Gem::RemoteFetcher` → `Gem::Request` | `Gem::Request::HTTPSPool` (size 1) | `Gem::Net::HTTP` | yes |
| `.gem` downloads in `bundle` | `Bundler::Fetcher::GemRemoteFetcher` | `HTTPSPool` | `Gem::Net::HTTP` | yes, if the plugin is loaded |
| `bundle` metadata, Bundler 4.1.4 | `Bundler::Fetcher::Downloader` | `Bundler::Fetcher::ConnectionPools` | `Gem::Net::HTTP` | **no** |
| `bundle` metadata, Bundler 4.0.x | `Bundler::Fetcher::Downloader` | vendored `Gem::Net::HTTP::Persistent` | `Gem::Net::HTTP` | **no** |
| `bundle doctor ssl`, "Bundler" probe | `Bundler::CLI::Doctor::SSL` | Bundler metadata pool | `Gem::Net::HTTP` | **no** |
| `bundle doctor ssl`, "RubyGems" probe | `Gem::RemoteFetcher` | `HTTPSPool` | `Gem::Net::HTTP` | only if preloaded |
| `bundle doctor ssl`, "Ruby net/http" probe | `Gem::Net::HTTP.new(...).start` | none | `Gem::Net::HTTP` | **no** |

```mermaid
flowchart LR
  gem[gem commands] --> rf[Gem::RemoteFetcher]
  dl[bundle: .gem download] --> rf
  rf --> pool[Gem::Request::HTTPSPool<br/>hooked]
  md[bundle: metadata] -->|4.1| cp[Bundler::Fetcher::ConnectionPools]
  md -->|4.0.x| per[Gem::Net::HTTP::Persistent]
  probe[bundle doctor ssl] --> direct[Gem::Net::HTTP.new]
  pool --> c[Gem::Net::HTTP#connect]
  cp --> c
  per --> c
  direct --> c
```

Version 2.1.0 moves the hook to `Gem::Net::HTTP#connect`, the point all of these share.

`bundle` metadata requests use `/versions` and `/info/<gem>` (specs indexes as fallback).

**`Gem::CompactIndexClient` (RubyGems 4.1.4).** `gem fetch`, `install`, `list`, `search`, `outdated` and `update` use it through `Gem::Source`, with `Gem::CompactIndexClient::HTTPFetcher` → `Gem::RemoteFetcher`, so these requests pass `HTTPSPool`. RubyGems 4.0.x has no such class; its `gem` commands read `specs.4.8.gz` instead. Bundler 4.1.4 uses the same client class with its own fetcher. The "latest bundler" notice reads the local cache only; no connection was observed for it.

### Reuse, reconnect, redirects, proxies

- **Reuse.** RubyGems keeps one pool per proxy/host/port; `gem install` of two gems used one connection. Bundler opens several connections in parallel for metadata and downloads.
- **Reconnect.** Against a server closing after each response, the same object ran `connect` again, both from `Gem::Request#reset` and from inside `Gem::Net::HTTP#request`. A module extended on the object stays, and a check on `connect` ran each time (5 connects, 5 checks). The Bundler 4.0.x persistent transport was not tested for this.
- **Redirects.** Followed by `Gem::RemoteFetcher`, `HTTPFetcher` and `Bundler::Fetcher::Downloader` by issuing a new request. Another host gets another connection through the same path; the same host reused one in `gem fetch`. Source: 4.1.4 refuses https → http. `gem push` redirects were not tested.
- **Proxies.** `gem fetch` and `bundle install` against rubygems.org connected through `Gem::Net::HTTP#connect` with the proxy set on the object. From source: the TLS socket present after `connect` is the tunnelled one to the server; Bundler 4.1.4 also falls back to `http_proxy` for https URIs, unlike `Gem::Request`.

## When an installed plugin is loaded

Observed with the built gem installed and no `RUBYOPT`; the same on all three runtimes (JRuby: with certificate observe mode only, see below).

| Command | Metadata connections | Plugin loaded |
| --- | --- | --- |
| `gem <any>` | yes | before the command |
| `bundle install`, no lockfile | yes | **after** all metadata requests; before downloads |
| `bundle install`, lockfile, gems missing | yes | **after** all metadata requests; before downloads |
| `bundle install`, lockfile, all present | none | not loaded |
| `bundle install`, no lockfile, all present | yes | after metadata |
| `bundle install` with a custom `path` (seen on 4.1.4 and 4.0.20) | yes | **never** |
| `bundle update` | yes | after metadata |
| `bundle lock` with up-to-date lockfile | none | not loaded |
| `bundle lock` (no lockfile or `--update`), `outdated`, `doctor ssl` | yes | **never** |

`Bundler::Installer#run` calls `setup_domain!` (network) and only then `load_plugins`.

`RUBYOPT=-r/absolute/path/lib/rubygems_plugin.rb` loads the plugin first in every Ruby process seen (checked on 4.1.4): `gem`, all `bundle` commands above, and the `extconf.rb` subprocess of a native extension build. It also survives Bundler's re-exec into another version. With the 2.0.0 hook, the paths marked **no** above still stay unchecked. An invalid policy also aborts every one of those Ruby processes. Processes that ignore `RUBYOPT` or disable RubyGems were not tested.

On JRuby 10.1.3.1 (jruby-openssl 0.19.4) `SSLSocket#group` is missing, so an installed plugin with `pq_required` key exchange aborts when loaded: in `bundle install`, that is after the metadata has already been fetched.

## Would a prepend on `Gem::Net::HTTP#connect` see everything?

Yes on the three runtimes above: every connection in the tables goes through it, including the direct probe (and reconnects, checked on 4.1.4). It must be installed before the first connection, so plugin auto-loading is still too late for `bundle`. Connections that do not use this class are not seen: Bundler ≤ 2.4 (below), and anything using `::Net::HTTP` or external programs, such as `git` sources (not tested).

No file in the Ruby 4.1.0, 4.0.10 or JRuby 10.1.3.1 library trees outside RubyGems and Bundler mentions `Gem::Net`. Third-party gems were not searched.

## Older versions

From the source of the released `rubygems-update` and `bundler` gems:

| Component | Version | HTTP class |
| --- | --- | --- |
| RubyGems | ≤ 3.4 (3.4.22 checked) | `::Net::HTTP` |
| RubyGems | ≥ 3.5.0 | vendored `Gem::Net::HTTP` |
| Bundler | ≤ 2.4 (1.17.3, 2.1.4, 2.3.27, 2.4.22 checked) | `::Net::HTTP`, via vendored net-http-persistent |
| Bundler | 2.5 – 4.0 | `Gem::Net::HTTP` (an alias of `::Net` on RubyGems < 3.5), via net-http-persistent |
| Bundler | 4.1 | `Gem::Net::HTTP`, via `Bundler::Fetcher::ConnectionPools` |

`BUNDLED WITH` does switch a new RubyGems to an old Bundler: 4.1.4 installed the locked 2.4.22, 2.5.23 or 2.7.2 and re-executed itself (`Bundler::SelfManager`; turned off by `bundle config set version system`, from source). With 2.4.22 on Ruby 4.1.0, metadata went through `::Net::HTTP` while downloads used `Gem::Net::HTTP`, so covering it needs a hook on both classes. With an HTTPS proxy set, 2.4.22 and 2.5.23 crashed there (`CGI.parse` is undefined). Bundler 1.17 – 2.3 were not run.
