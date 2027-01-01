# Coverage by RubyGems and Bundler version

Recorded 2027-01-01 at e3fa236, Ruby 4.1.0, no network. Reproduce with
`script/version-evidence/build GEMDIR`, `run GEMDIR OUTDIR TAG...` and
`summarize OUTDIR`. Each run is `script/coverage-check` for one entry point and
mode.

- `bundler-X`: RubyGems 4.1.4 with Bundler X installed as the only Bundler (a
  regular gem, not a default gem).
- `rubygems-X`: RubyGems X with its own default Bundler (3.5.23: 2.5.23, 3.6.9:
  2.6.9, 3.7.2: 2.7.2, 4.0.26: 4.0.26).
- `stock-4.1.4`: both 4.1.4.

A marker in each image logs the versions every process loads. Scenarios that
select another version (`old-bundler-*`, `bundler-*`, `launcher-bundler-2.7`,
the 4.1.3 switches and the untested versions) load that one.

No scenario failed. One difference from 4.1.4: on every `bundler-X`, observing,
the `old-bundler-on-load-path` and `old-bundler-preloaded` runs are covered
instead of the known gap, so `coverage-check` reports them as unexpected and
exits 1.

`script/version-evidence/control GEMDIR OUTDIR TAG...` runs such scenarios with
plain `bundle`, to tell differences that happen without this gem.

## Counts

| image | run | pass | known gap | n/a | fail | failed scenarios (c compliant, n noncompliant) |
|---|---|---|---|---|---|---|
| bundler-2.5.23 | binstub enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.5.23 | binstub observe | 75 | 4 | 18 | 0 |  |
| bundler-2.5.23 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.5.23 | pq-bundle observe | 75 | 4 | 18 | 0 |  |
| bundler-2.6.9 | binstub enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.6.9 | binstub observe | 75 | 4 | 18 | 0 |  |
| bundler-2.6.9 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.6.9 | pq-bundle observe | 75 | 4 | 18 | 0 |  |
| bundler-2.7.2 | binstub enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.7.2 | binstub observe | 75 | 4 | 18 | 0 |  |
| bundler-2.7.2 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| bundler-2.7.2 | pq-bundle observe | 75 | 4 | 18 | 0 |  |
| bundler-4.0.26 | binstub enforce | 89 | 0 | 18 | 0 |  |
| bundler-4.0.26 | binstub observe | 75 | 4 | 18 | 0 |  |
| bundler-4.0.26 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| bundler-4.0.26 | pq-bundle observe | 75 | 4 | 18 | 0 |  |
| rubygems-3.5.23 | binstub enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.5.23 | binstub observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.5.23 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.5.23 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.6.9 | binstub enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.6.9 | binstub observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.6.9 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.6.9 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.7.2 | binstub enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.7.2 | binstub observe | 71 | 8 | 18 | 0 |  |
| rubygems-3.7.2 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| rubygems-3.7.2 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| rubygems-4.0.26 | binstub enforce | 89 | 0 | 18 | 0 |  |
| rubygems-4.0.26 | binstub observe | 71 | 8 | 18 | 0 |  |
| rubygems-4.0.26 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| rubygems-4.0.26 | pq-bundle observe | 71 | 8 | 18 | 0 |  |
| stock-4.1.4 | binstub enforce | 89 | 0 | 18 | 0 |  |
| stock-4.1.4 | binstub observe | 71 | 8 | 18 | 0 |  |
| stock-4.1.4 | pq-bundle enforce | 89 | 0 | 18 | 0 |  |
| stock-4.1.4 | pq-bundle observe | 71 | 8 | 18 | 0 |  |

## One request comparison per Bundler release

`test/coverage/version_sweep.rb` (`bundle install` through `pq-bundle`,
observing), same day and code, RubyGems 4.1.4: for each of the 62 releases from
2.5.7 to 4.1.4 the metadata requests and gem downloads reached the policy, with
no unreported handshake. 2.5.0 to 2.5.6 were not run here.

## Cost of the probe

Median of 20 runs on an idle 4-CPU machine, RubyGems 4.1.4 image:

| command | tested version | newer patch (probed) |
|---|---|---|
| `pq-bundle --version` | 127 ms (Bundler 4.1.3) | 252 ms (the same code as 4.1.99) |
| `gem fetch` up to a refused TCP connection | 119 ms (RubyGems 4.1.4) | 197 ms (the same code as 4.1.99) |
