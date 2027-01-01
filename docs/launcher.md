# pq-bundle and the bundle binstub

Loaded as a RubyGems plugin, the policy can start after Bundler has begun to
fetch, and Bundler can recover from a rejected connection and still exit 0.
`pq-bundle` and the binstub put the policy in place before Bundler is loaded.
Tested on Ruby 4.1.0 with RubyGems 4.1.4 and Bundler 2.5.7 to 4.1.4; see Limits for the rest.

## Usage

```sh
gem install rubygems-pq-tls-policy
export RUBYGEMS_GEM_SERVER_TLS_KEY_EXCHANGE_POLICY=pq_required

pq-bundle install            # any bundle command and arguments
```

To use the name `bundle`, write a binstub into a directory of your choice:

```sh
mkdir -p ~/pq-bin
pq-bundle-binstub ~/pq-bin   # writes ~/pq-bin/bundle and nothing else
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
- If a required policy cannot be set up (invalid value, unsupported runtime,
  a missing file, any other error), the command stops with a nonzero status
  before Bundler is loaded (for `bundle exec`, an unsupported runtime is found
  at the first connection). It never continues without the policy. An invalid
  value under `pq_observe` stops the command the same way; an unsupported
  runtime there fails at the first connection. A trace variable alone enforces
  nothing, so there either one only warns and Bundler runs.
- A connection that fails a check is closed before any request is sent on it.
- After the first policy failure every further connection in the process is
  refused before it is opened, and every further request on a connection that
  was already open is refused before it is sent. The command exits nonzero
  even if Bundler recovered from the error. The failure is printed once at the
  end. A nonzero status that Bundler chose is kept.
- A plain HTTP connection to a gem server, a connection whose certificate or
  hostname verification is off, and a Bundler outside the tested range are
  policy failures like any other under a required policy.
- A policy error is printed as one line, not in Bundler's issue template.
- Versions are judged per minor release (`version_support.rb` in
  `lib/rubygems_pq_tls_policy`): Bundler 2.5.7 to 4.1.4 and RubyGems 3.5 to
  4.1.4. Under a required policy a newer patch release of a listed minor runs,
  with a warning, only if a probe in a separate process sees its known request
  paths reach the policy; a newer minor or major is refused. The probe does not
  test the version: a request path it does not call, or one taken after the
  first connection, goes unseen. When only observing, both run with a warning.
- An older Bundler fetches metadata with a different HTTP client, which is
  never patched, and is refused under a required policy. Bundler is judged at
  launch and RubyGems at the first connection, so commands that make none work.
- `RUBYGEMS_GEM_SERVER_TLS_ALLOW_UNTESTED_BUNDLER=VERSION` and
  `..._ALLOW_UNTESTED_RUBYGEMS=VERSION` let exactly that newer version run
  under a required policy, with a warning. It is unsupported and never admits
  an older Bundler.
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
- What "after a policy failure" does not cover: a request that another
  thread had already sent keeps its response, and data already received is
  not taken back. Only `Gem::Net::HTTP` is guarded; see the first limit.
- When only observing, an `http://` source is used, with one warning per host.
- With the policy in place before Bundler 2.5.0 to 2.5.6 on RubyGems 3.5.7 or
  newer, gem downloads fail with `Bad response OK 200`, also when only
  observing: that Bundler replaces `Gem::Net` after RubyGems set up its
  connections. Use Bundler 2.5.7 or newer.
- A program started with `ruby` does not pass through either entry point, so
  `bundler/inline`, `require "bundler/setup"` with auto-install and its own
  use of `Gem::RemoteFetcher` get only the plugin; preload it as in the README.
- `pq-bundle _VERSION_ ...` does not work: the wrapper RubyGems generates for
  `pq-bundle` reads that argument as a version of this gem. Use
  `BUNDLER_VERSION=VERSION pq-bundle ...` or the binstub.
- The runtime check needs OpenSSL. Under a required policy it runs at launch,
  except for `bundle exec`; otherwise it runs before the first connection,
  because loading OpenSSL at launch can stop an application that locks another
  version of the openssl gem. For the same reason `pq-bundle` starts a second
  Ruby process.
- So under a required policy, a command that sets up the bundle in the
  launched process, such as `bundle console`, fails with `You have already
  activated openssl ...` when the Gemfile locks another openssl version,
  although stock `bundle console` works.
- Under a required policy RubyGems' S3 `instance_profile` credential lookup,
  plain HTTP to `169.254.169.254`, is refused, so such sources do not work.
- While a policy is configured, `Kernel.exec` and `Kernel.load` are wrapped
  in the launched process, including an application that `bundle exec` loads
  in-process. They only act after a policy failure, where they exit instead.
- After a policy failure Bundler's own error output is off for the rest of the
  process; a later unrelated error is reported by its class name only.
- A project's `.bundle/config` can name the CA file (`ssl_ca_cert`). Such a
  connection is verified against that CA and counts as authenticated; there
  is no warning. Switching verification off there is rejected.
- RubyGems older than 3.5 is refused by `pq-bundle` and the binstub under a
  required policy. That case and Windows are untested.
- A refused RubyGems also refuses `gem install` and `gem update` of this gem.
  Unset the policy variable for that command, or use the override.

## Verifying

`script/coverage-docker` runs real commands against a local TLS server and
compares the client's trace with the server's records:

```sh
script/coverage-check pq-bundle enforce   # also: binstub, observe
```

Recorded results: [test/coverage/results/matrix.md](https://github.com/gotoken/rubygems-pq-tls-policy/blob/main/test/coverage/results/matrix.md).
