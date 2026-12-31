# Startup cost

Measures what each way of delivering the policy adds to processes that make no
connection (issue #30, part 2).

```sh
script/startup-cost --rubygems ~/src/rubygems --rubygems-revision 28f0c18b9b24            # what gets loaded
script/startup-cost --rubygems ~/src/rubygems --rubygems-revision 28f0c18b9b24 --rounds 30 # and timing
script/startup-cost --trees stock                                                          # released RubyGems only
```

Containers run with `--network none`. The RubyGems checkout is only read. The
PoC patches come from `origin/poc/policy-client` and `origin/poc/entry-points`,
so fetch first. `STARTUP_IMAGE` selects the image.

## Trees and entries

| tree | RubyGems | entries |
|---|---|---|
| `stock` | shipped with the image | `stock`, `plugin-unset`, `plugin-enforce`, `preload-enforce`, `pq-bundle`, `binstub` |
| `master` | the checkout, installed with `setup.rb` | `stock` |
| `master-client` | plus `poc/policy-client` patch | `stock` |
| `master-client-process` | plus `poc/entry-points` process requirements patch | `stock`, `poc-unset`, `poc-enforce` |

- `plugin-*`: the policy gem installed, without and with `pq_required`.
- `preload-enforce`: also `RUBYOPT=-r` the installed `rubygems_plugin.rb`.
- `pq-bundle`, `binstub`: only for the `bundle` cases, and only when the
  measured gem has them. Pass another build with `--gem FILE`.
- `poc-*`: `RUBYOPT=-r` the entry point PoC's `boot.rb`.

Cases are listed in `measure.rb`. `true` is a control for the cost of spawning
and waiting.

## Method

- Features, activated specs, load paths and peak RSS are collected by
  `observer.rb` in runs of their own (5 each; `stable` says whether they
  agreed). The observer is excluded from the feature list; it adds the same
  small RSS to every run.
- Differences are against `stock` entry, same case: on the `stock` tree, or on
  `master` for the patched trees.
- Paths under `rubylibdir` and `site_ruby` are both written `$RUBYLIB`, because
  `setup.rb` installs into the latter. So a delta of zero does not mean that
  the files are identical.
- `bundle exec` replaces its process, so there are two rows: the `bundle`
  process up to `exec`, and the command.
- Timing runs have no observer. Every round runs all cases once in shuffled
  order, alternating trees, after one discarded round. `timing.json` has the
  median and interquartile range of each.

## Limits

- Only warm file caches, one platform, one machine.
- No case makes a connection, so lazy costs at first use are not measured.
- RSS differences of a few hundred KiB are within run-to-run noise.
