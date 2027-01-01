# Coverage by RubyGems and Bundler version

Recorded 2027-01-01 with `lib/` as of bad46df, Ruby 4.1.0, no network.
Reproduce with `script/version-evidence/build GEMDIR`, `run GEMDIR OUTDIR TAG...`
and `summarize OUTDIR`.

- `bundler-X`: RubyGems 4.1.4 with Bundler X installed as the only Bundler (a
  regular gem, not a default gem).
- `rubygems-X`: RubyGems X with its own default Bundler (3.5.23: 2.5.23, 3.6.9:
  2.6.9, 3.7.2: 2.7.2, 4.0.26: 4.0.26).
- `stock-4.1.4`: both 4.1.4.

A marker in each image logs the versions every process loads. Scenarios that
select another version (`old-bundler-*`, `bundler-*`, `launcher-bundler-2.7`,
the 4.1.3 switches and the untested versions) load that one.

## What ran on each image

- `pq-bundle` and `binstub`, enforce and observe: `script/coverage-check`.
- `preload` and `autoload` (the plugin, enforce): the same scenarios, including
  those that run `gem`. Both have known failures.

No `pq-bundle` or binstub scenario failed. One difference from 4.1.4: on every
`bundler-X`, observing, the `old-bundler-on-load-path` and
`old-bundler-preloaded` runs are covered instead of the known gap, so
`coverage-check` reports them as unexpected and exits 1.

The preload and autoload failures of 4.1.4 are listed per scenario in
[matrix.md](matrix.md). They are limits of those entries. Autoload loads too
late for most Bundler requests. Preload does not cover an older Bundler's
metadata requests, judges a probed Bundler too late to stop earlier requests,
and does not fail a command when Bundler recovers from a rejected connection or
keep the policy a Gemfile removes, as the launcher does.

## Counts

| image | run | pass | known gap | n/a | fail | failed scenarios (c compliant, n noncompliant) |
|---|---|---|---|---|---|---|
| bundler-2.5.23 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| bundler-2.5.23 | binstub enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.5.23 | binstub observe | 75 | 4 | 18 | 0 |  |
| bundler-2.5.23 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.5.23 | pq-bundle observe | 75 | 4 | 18 | 0 |  |
| bundler-2.5.23 | preload enforce | 91 | 0 | 0 | 16 | see below |
| bundler-2.6.9 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| bundler-2.6.9 | binstub enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.6.9 | binstub observe | 75 | 4 | 18 | 0 |  |
| bundler-2.6.9 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.6.9 | pq-bundle observe | 75 | 4 | 18 | 0 |  |
| bundler-2.6.9 | preload enforce | 91 | 0 | 0 | 16 | see below |
| bundler-2.7.2 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| bundler-2.7.2 | binstub enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.7.2 | binstub observe | 75 | 4 | 18 | 0 |  |
| bundler-2.7.2 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.7.2 | pq-bundle observe | 75 | 4 | 18 | 0 |  |
| bundler-2.7.2 | preload enforce | 91 | 0 | 0 | 16 | see below |
| bundler-4.0.26 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| bundler-4.0.26 | binstub enforce | 89 | 0 | 18 | 0 |  |
| bundler-4.0.26 | binstub observe | 75 | 4 | 18 | 0 |  |
| bundler-4.0.26 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| bundler-4.0.26 | pq-bundle observe | 75 | 4 | 18 | 0 |  |
| bundler-4.0.26 | preload enforce | 91 | 0 | 0 | 16 | see below |
| rubygems-3.5.23 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| rubygems-3.5.23 | binstub enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.5.23 | binstub observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.5.23 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.5.23 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.5.23 | preload enforce | 89 | 0 | 0 | 18 | see below |
| rubygems-3.6.9 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| rubygems-3.6.9 | binstub enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.6.9 | binstub observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.6.9 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.6.9 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.6.9 | preload enforce | 89 | 0 | 0 | 18 | see below |
| rubygems-3.7.2 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| rubygems-3.7.2 | binstub enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.7.2 | binstub observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.7.2 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.7.2 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.7.2 | preload enforce | 89 | 0 | 0 | 18 | see below |
| rubygems-4.0.26 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| rubygems-4.0.26 | binstub enforce | 89 | 0 | 18 | 0 |  |
| rubygems-4.0.26 | binstub observe | 71 | 8 | 18 | 0 |  |
| rubygems-4.0.26 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| rubygems-4.0.26 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| rubygems-4.0.26 | preload enforce | 89 | 0 | 0 | 18 | see below |
| stock-4.1.4 | autoload enforce | 12 | 0 | 0 | 95 | see below |
| stock-4.1.4 | binstub enforce | 89 | 0 | 18 | 0 |  |
| stock-4.1.4 | binstub observe | 71 | 8 | 18 | 0 |  |
| stock-4.1.4 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| stock-4.1.4 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| stock-4.1.4 | preload enforce | 89 | 0 | 0 | 18 | see below |

## Preload and autoload compared with 4.1.4 (matrix.md, enforce)

Every difference is on an image whose Bundler is not 4.1.4:

- `old-bundler-on-load-path`, preload, `bundler-X` (passes): the installed
  Bundler X goes ahead of `RUBYLIB`, so the old copy is never loaded.
- `old-bundler-preloaded`, both, `bundler-X` (no refusal message): two Bundlers
  in one process crash there, as plain `bundle` does without this gem
  (`script/version-evidence/control`). No connection is made.
- `launcher-update-bundler` noncompliant, autoload, Bundler 2.5 and 2.6 (fewer
  failed checks): that Bundler never contacts rubygems.org for
  `update --bundler`, so no rejection is expected. Its unchecked requests still
  fail the run.

## One request comparison per Bundler release

`test/coverage/version_sweep.rb` (`bundle install` through `pq-bundle`,
observing), same day and code, RubyGems 4.1.4: for each of the 62 releases from
2.5.7 to 4.1.4 the metadata requests and gem downloads reached the policy, with
no unreported handshake. 2.5.0 to 2.5.6 were not run here.

## Cost of the probe

Median of 20 runs on an idle 4-CPU machine, RubyGems 4.1.4 image:

| command | tested version | newer patch (probed) |
|---|---|---|
| `pq-bundle --version` | 99 ms (Bundler 4.1.3) | 258 ms (the same code as 4.1.99) |
| `gem fetch` up to a refused TCP connection | 118 ms (RubyGems 4.1.4) | 215 ms (the same code as 4.1.99) |
