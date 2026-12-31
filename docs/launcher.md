# pq-bundle and the bundle binstub

Loaded as a RubyGems plugin, the policy can start after Bundler has begun to
fetch, and Bundler can recover from a rejected connection and still exit 0.
`pq-bundle` and the binstub put the policy in place before Bundler is loaded.
Tested on Ruby 4.1.0 with RubyGems and Bundler 4.1.4; see Limits for the rest.

## Usage

```sh
gem install rubygems-pq-tls-policy
export RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY=pq_required

pq-bundle install            # any bundle command and arguments
```

To use the name `bundle`, write a binstub into a directory of your choice:

```sh
pq-bundle-binstub ~/pq-bin   # writes ~/pq-bin/bundle and nothing else
~/pq-bin/bundle install
PATH="$HOME/pq-bin:$PATH" bundle install
```

`pq-bundle-binstub` changes neither `PATH`, shell configuration nor the stock
`bundle`, and refuses to replace a symbolic link or a `bundle` it did not
write. The binstub finds the installed gem each time it runs.

Both use the policy variables described in the README. Without any, they run
Bundler unchanged; `pq-bundle` then says so on standard error, the binstub is
silent. Bundler's version is chosen as by the stock `bundle`.

## Guarantees

With a policy configured:

- The check is installed before Bundler is loaded, so it covers the first
  connection, including Bundler fetching another version of itself. When
  Bundler restarts itself it starts through the launcher again.
- The policy is read once. Changing the variables later, for example in a
  Gemfile, does not change it in that process or when Bundler restarts itself.
- If the policy cannot be set up (invalid value, unsupported runtime, a
  missing file, any other error), the command stops with a nonzero status
  before Bundler is loaded. It never continues without the policy. A trace
  variable alone enforces nothing, so there an unsupported runtime only warns.
- After the first policy failure every further connection in the process is
  refused before it is opened, and the command exits nonzero even if Bundler
  recovered from the error. The failure is printed once at the end. A nonzero
  status that Bundler chose is kept.
- A policy error is printed as one line, not in Bundler's issue template.
- A Bundler older than 2.5.0 fetches metadata with a different HTTP client,
  which is never patched. Under a required policy such a Bundler is refused
  when the lockfile, `BUNDLER_VERSION` or the load path selects it, also right
  after Bundler installed it. The version that is actually loaded is checked
  before its command line starts. When only observing, it runs with a warning
  that its metadata connections are not reported.
- The binstub stops with a nonzero status if the gem or its launcher is
  missing. It does not fall back to another `bundle`.

## Limits

- Only connections made by RubyGems and Bundler inside the launched process
  are checked. Programs started by it are not: the command run by
  `bundle exec`, extension builds, `git` for git sources, `bundler-*` commands
  found on `PATH`, plugins' own code, and `bundle gem`, which runs
  `bundle install` from `PATH`. `RUBYOPT` is not set for them. The plugin still
  loads in child RubyGems and Bundler processes, with the limits described in
  the README. With the binstub directory first in `PATH`, a child `bundle`
  runs through the binstub, but reads the policy from its own environment: if
  a Gemfile removed the variables, such a child runs without the policy.
- An `http://` source is not TLS, so the policy does not apply to it. The
  connection is made, with one warning per host.
- A program started with `ruby` does not pass through either entry point, so
  `bundler/inline`, `require "bundler/setup"` with auto-install and its own
  use of `Gem::RemoteFetcher` get only the plugin; preload it as in the README.
- `pq-bundle _VERSION_ ...` does not work: the wrapper RubyGems generates for
  `pq-bundle` reads that argument as a version of this gem. Use
  `BUNDLER_VERSION=VERSION pq-bundle ...` or the binstub.
- The runtime check needs OpenSSL. For `bundle exec` it runs before the first
  connection instead of at launch, because loading OpenSSL at launch would
  stop an application that locks another version of the openssl gem. For the
  same reason `pq-bundle` starts a second Ruby process.
- While a policy is configured, `Kernel.exec` and `Kernel.load` are wrapped
  in the launched process, including an application that `bundle exec` loads
  in-process. They only act after a policy failure, where they exit instead.
- After a policy failure Bundler's own error output is off for the rest of the
  process; a later unrelated error is reported by its class name only.
- A Bundler newer than 4.1 runs with a warning. RubyGems older than 3.5 is
  refused under a required policy. That case and Windows are untested.

## Verifying

`script/coverage-docker` runs real commands against a local TLS server and
compares the client's trace with the server's records:

```sh
gem build rubygems-pq-tls-policy.gemspec --output tmp/coverage/policy.gem
COVERAGE_RUN=test/coverage/launcher-run script/coverage-docker \
  --entry pq-bundle --policy-gem /work/tmp/coverage/policy.gem
```
