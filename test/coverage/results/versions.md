# Coverage by RubyGems and Bundler version

Recorded 2027-01-01 with `lib/` of experiment/version-policy (f7ba935), Ruby
4.1.0, no network. Reproduce with `script/version-evidence/build`, `run`,
`control` and `summarize`. `bundler-X`: RubyGems 4.1.4 with Bundler X installed
as the only Bundler (a regular gem, not a default gem). `rubygems-X`: RubyGems X
with its own default Bundler (3.5.23: 2.5.23, 3.6.9: 2.6.9, 3.7.2: 2.7.2,
4.0.26: 4.0.26). `stock-4.1.4`: both 4.1.4. A marker in each image logged the
versions every process loaded: the image's own, except where a scenario selects
another (`old-bundler-*`, `bundler-*`, `launcher-bundler-2.7`, the 4.1.3
switches, `untested-bundler*`).

## Differences from 4.1.4

| scenario | where | cause |
|---|---|---|
| `old-bundler-on-load-path`, observe | every `bundler-X` | **Candidate defect.** Plain `bundle` runs X and succeeds. The launcher's `require "bundler"` takes 2.4.22 from `RUBYLIB`, then runs X's executable: `NoMethodError`. With a required policy the launcher refuses 2.4.22, which plain `bundle` would not have run. Without a policy it works. The same `require` is in release/v3.0.0 (not run there). |
| `old-bundler-preloaded`, observe | every `bundler-X` | Scenario assumption: plain `bundle` with no policy fails too (two Bundlers in one process). |
| `install-lockfile` | Bundler 2.5.23 | Scenario assumption: its lockfile omits a dependency line; plain `bundle` 2.5.23 fails too (exit 34). |
| `launcher-update-bundler` (noncompliant, enforce) | Bundler 2.5.23, 2.6.9 | Scenario assumption: this Bundler does not contact rubygems.org for `update --bundler` and does not switch to 4.1.3; the one connection, to gems.test, was checked. |

## Counts

| image | run | pass | known gap | n/a | fail | failed scenarios (c compliant, n noncompliant) |
|---|---|---|---|---|---|---|
| bundler-2.5.23 | binstub enforce | 75 | 0 | 18 | 2 | install-lockfile (c), launcher-update-bundler (n) |
| bundler-2.5.23 | binstub observe | 59 | 4 | 18 | 6 | install-lockfile (c,n), old-bundler-on-load-path (c,n), old-bundler-preloaded (c,n) |
| bundler-2.5.23 | pq-bundle enforce | 75 | 0 | 18 | 2 | install-lockfile (c), launcher-update-bundler (n) |
| bundler-2.5.23 | pq-bundle observe | 59 | 4 | 18 | 6 | install-lockfile (c,n), old-bundler-on-load-path (c,n), old-bundler-preloaded (c,n) |
| bundler-2.6.9 | binstub enforce | 76 | 0 | 18 | 1 | launcher-update-bundler (n) |
| bundler-2.6.9 | binstub observe | 61 | 4 | 18 | 4 | old-bundler-on-load-path (c,n), old-bundler-preloaded (c,n) |
| bundler-2.6.9 | pq-bundle enforce | 76 | 0 | 18 | 1 | launcher-update-bundler (n) |
| bundler-2.6.9 | pq-bundle observe | 61 | 4 | 18 | 4 | old-bundler-on-load-path (c,n), old-bundler-preloaded (c,n) |
| bundler-2.7.2 | binstub enforce | 77 | 0 | 18 | 0 |  |
| bundler-2.7.2 | binstub observe | 61 | 4 | 18 | 4 | old-bundler-on-load-path (c,n), old-bundler-preloaded (c,n) |
| bundler-2.7.2 | pq-bundle enforce | 77 | 0 | 18 | 0 |  |
| bundler-2.7.2 | pq-bundle observe | 61 | 4 | 18 | 4 | old-bundler-on-load-path (c,n), old-bundler-preloaded (c,n) |
| bundler-4.0.26 | binstub enforce | 77 | 0 | 18 | 0 |  |
| bundler-4.0.26 | binstub observe | 61 | 4 | 18 | 4 | old-bundler-on-load-path (c,n), old-bundler-preloaded (c,n) |
| bundler-4.0.26 | pq-bundle enforce | 77 | 0 | 18 | 0 |  |
| bundler-4.0.26 | pq-bundle observe | 61 | 4 | 18 | 4 | old-bundler-on-load-path (c,n), old-bundler-preloaded (c,n) |
| rubygems-3.5.23 | binstub enforce | 75 | 0 | 18 | 2 | install-lockfile (c), launcher-update-bundler (n) |
| rubygems-3.5.23 | binstub observe | 59 | 8 | 18 | 2 | install-lockfile (c,n) |
| rubygems-3.5.23 | pq-bundle enforce | 75 | 0 | 18 | 2 | install-lockfile (c), launcher-update-bundler (n) |
| rubygems-3.5.23 | pq-bundle observe | 59 | 8 | 18 | 2 | install-lockfile (c,n) |
| rubygems-3.6.9 | binstub enforce | 76 | 0 | 18 | 1 | launcher-update-bundler (n) |
| rubygems-3.6.9 | binstub observe | 61 | 8 | 18 | 0 |  |
| rubygems-3.6.9 | pq-bundle enforce | 76 | 0 | 18 | 1 | launcher-update-bundler (n) |
| rubygems-3.6.9 | pq-bundle observe | 61 | 8 | 18 | 0 |  |
| rubygems-3.7.2 | binstub enforce | 77 | 0 | 18 | 0 |  |
| rubygems-3.7.2 | binstub observe | 61 | 8 | 18 | 0 |  |
| rubygems-3.7.2 | pq-bundle enforce | 77 | 0 | 18 | 0 |  |
| rubygems-3.7.2 | pq-bundle observe | 61 | 8 | 18 | 0 |  |
| rubygems-4.0.26 | binstub enforce | 77 | 0 | 18 | 0 |  |
| rubygems-4.0.26 | binstub observe | 61 | 8 | 18 | 0 |  |
| rubygems-4.0.26 | pq-bundle enforce | 77 | 0 | 18 | 0 |  |
| rubygems-4.0.26 | pq-bundle observe | 61 | 8 | 18 | 0 |  |
| stock-4.1.4 | binstub enforce | 77 | 0 | 18 | 0 |  |
| stock-4.1.4 | binstub observe | 61 | 8 | 18 | 0 |  |
| stock-4.1.4 | pq-bundle enforce | 77 | 0 | 18 | 0 |  |
| stock-4.1.4 | pq-bundle observe | 61 | 8 | 18 | 0 |  |
