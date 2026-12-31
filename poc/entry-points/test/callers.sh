#!/bin/bash
# Inside a container without network (see run.sh): which callers does each way
# of delivering the policy reach? The server offers only a classical group and
# the policy requires PQ, so a covered caller sends no request at all.
set -u
POC=/poc
FIX=/tmp/fixture
unset BUNDLE_APP_CONFIG BUNDLE_SILENCE_ROOT_WARNING http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
ruby "$POC/support/fixture.rb" $FIX /gems/bundler-4.1.3.gem >/dev/null || exit 1
ruby "$POC/support/https_server.rb" $FIX 443 /tmp/server.log X25519 &
server=$!
for _ in $(seq 100); do [ -e $FIX/ready-443 ] && break; sleep 0.1; done
export SSL_CERT_FILE=$FIX/ca.pem
REQUIRE=$POC/examples/policies/require-pq-group.json
OBSERVE=$POC/examples/policies/observe-pq.json
BASE_PATH=$PATH
failures=0

fresh() {
  export HOME=/tmp/s/$1/home GEM_HOME=/tmp/s/$1/gems
  rm -rf "/tmp/s/$1"; mkdir -p "$HOME" "$GEM_HOME/plugins" "/tmp/s/$1/app"
  export PATH=$GEM_HOME/bin:$BASE_PATH
  cd "/tmp/s/$1/app" || exit 1
}
current() { ruby -e 'require "bundler/version"; print Bundler::VERSION'; }
gemfile() { printf 'source "https://rubygems.org"\ngem "pocdep"\n' >Gemfile; }
lockfile() {
  printf 'GEM\n  remote: https://rubygems.org/\n  specs:\n    pocdep (1.0.0)\n\nPLATFORMS\n  ruby\n  x86_64-linux\n\nDEPENDENCIES\n  pocdep\n\nBUNDLED WITH\n  %s\n' "$1" >Gemfile.lock
}

# prepare CALLER: sets COMMAND
prepare() {
  unset BUNDLE_AUTO_INSTALL
  case $1 in
    gem-install) COMMAND=(gem install --no-document pocdep) ;;
    gem-fetch) COMMAND=(gem fetch pocdep) ;;
    bundle-install) gemfile; COMMAND=(bundle install) ;;
    bundle-update) gemfile; lockfile "$(current)"; COMMAND=(bundle update --all) ;;
    bundle-lock) gemfile; COMMAND=(bundle lock) ;;
    bundle-outdated) gemfile; lockfile "$(current)"; gem install --no-document $FIX/repo/gems/pocdep-1.0.0.gem >/dev/null 2>&1; COMMAND=(bundle outdated) ;;
    bundle-exec-auto) gemfile; lockfile "$(current)"; export BUNDLE_AUTO_INSTALL=true; COMMAND=(bundle exec true) ;;
    bundle-switch) gemfile; lockfile 4.1.3; COMMAND=(bundle install) ;;
    bundle-plugin) printf 'source "https://rubygems.org"\nplugin "pocplug"\n' >Gemfile; COMMAND=(bundle install) ;;
    library) echo 'require "rubygems/remote_fetcher"; Gem::RemoteFetcher.fetcher.fetch_path("https://rubygems.org/versions")' >app.rb; COMMAND=(ruby app.rb) ;;
    inline) printf 'require "bundler/inline"\ngemfile do\n  source "https://rubygems.org"\n  gem "pocdep"\nend\n' >app.rb; COMMAND=(ruby app.rb) ;;
    setup-auto) gemfile; lockfile "$(current)"; echo 'require "bundler/setup"' >app.rb; export BUNDLE_AUTO_INSTALL=true; COMMAND=(ruby app.rb) ;;
    setup-switch) gemfile; lockfile 4.1.3; echo 'require "bundler/setup"' >app.rb; export BUNDLE_AUTO_INSTALL=true; COMMAND=(ruby app.rb) ;;
    exec-subprocess) printf 'source "https://rubygems.org"\n' >Gemfile; echo 'require "rubygems/remote_fetcher"; Gem::RemoteFetcher.fetcher.fetch_path("https://rubygems.org/versions")' >app.rb; COMMAND=(bundle exec ruby app.rb) ;;
  esac
}
CALLERS="gem-install gem-fetch bundle-install bundle-update bundle-lock bundle-outdated bundle-exec-auto
  bundle-switch bundle-plugin library inline setup-auto setup-switch exec-subprocess"

# run CALLER DELIVERY
run() {
  fresh "$2-$1"; prepare "$1"
  case $2 in
    launcher) set -- "$1" "$2" "$POC/bin/policy-exec" "$REQUIRE" ;;
    plugin) echo "require '$POC/examples/plugin/rubygems_plugin'" >"$GEM_HOME/plugins/poc_entry_plugin.rb"
            set -- "$1" "$2" env RUBYGEMS_TLS_POLICY=$REQUIRE ;;
  esac
  : >/tmp/server.log
  "${@:3}" "${COMMAND[@]}" >/tmp/out 2>&1
  status=$?
  requests=$(grep -c ^request /tmp/server.log)
  printf '%-9s %-17s exit=%-3s requests=%s\n' "$2" "$1" "$status" "$requests"
}

for caller in $CALLERS; do
  run "$caller" launcher
  if [ "$requests" != 0 ] || [ "$status" = 0 ] || ! grep -q '\[tls-policy\] reject' /tmp/out; then
    echo "FAIL: launcher did not refuse $caller"; cat /tmp/out; failures=$((failures + 1))
  fi
done
for caller in $CALLERS; do run "$caller" plugin; done

# start_server [GROUPS]
start_server() {
  kill $server; wait $server 2>/dev/null; rm -f $FIX/ready-443
  ruby "$POC/support/https_server.rb" $FIX 443 /tmp/server.log "$@" &
  server=$!
  for _ in $(seq 100); do [ -e $FIX/ready-443 ] && break; sleep 0.1; done
}
# expect LABEL CONDITION...
expect() {
  local label=$1; shift
  if "$@"; then echo "ok   $label"; else echo "FAIL $label"; cat /tmp/out; failures=$((failures + 1)); fi
}
refused() { [ "$status" != 0 ] && [ "$(grep -c ^request /tmp/server.log)" = 0 ]; }
passed() { [ "$status" = 0 ] && [ "$(grep -c ^request /tmp/server.log)" != 0 ]; }
# try COMMAND...: runs it, keeping the status and the server's record
try() { : >/tmp/server.log; "$@" >/tmp/out 2>&1; status=$?; }

echo "--- invalid and unsupported policies: nothing connects"
echo 'not json' >/tmp/broken.json
echo '{"version":2}' >/tmp/v2.json
for bad in /tmp/broken.json /tmp/v2.json /tmp/missing.json; do
  fresh bad; gemfile; try env RUBYGEMS_TLS_POLICY=$bad ruby -r"$POC/lib/poc_entry/boot" -S bundle install
  expect "$bad refused, no handshake" test "$status" != 0 -a "$(grep -c handshake /tmp/server.log)" = 0
  grep '\[tls-policy\]' /tmp/out
done

echo "--- attempts to relax"
fresh project; gemfile; mkdir .bundle; printf -- '---\nBUNDLE_TLS_POLICY: "%s"\n' "$OBSERVE" >.bundle/config
try "$POC/bin/policy-exec" "$REQUIRE" bundle install
expect "project .bundle/config is ignored" refused
expect "and warned about" grep -q "is ignored" /tmp/out

cp /usr/local/etc/gemrc /tmp/gemrc.orig 2>/dev/null
printf -- '---\ntls_policy: %s\n' "$REQUIRE" >/usr/local/etc/gemrc
BOOT=-r$POC/lib/poc_entry/boot
fresh system; gemfile; try env RUBYGEMS_TLS_POLICY=$OBSERVE RUBYOPT=$BOOT bundle install
expect "user env cannot relax the system gemrc" refused
fresh system; printf -- '---\ntls_policy: %s\n' "$OBSERVE" >"$HOME/.gemrc"; try env RUBYOPT=$BOOT gem fetch pocdep
expect "user gemrc cannot relax the system gemrc" refused
fresh system; try env RUBYOPT=$BOOT gem fetch --norc pocdep
expect "--norc does not drop it" refused
cp /tmp/gemrc.orig /usr/local/etc/gemrc 2>/dev/null || rm /usr/local/etc/gemrc

fresh launcher-append; try env RUBYGEMS_TLS_POLICY=$REQUIRE "$POC/bin/policy-exec" "$OBSERVE" gem fetch pocdep
expect "launcher option cannot drop an env policy" refused

fresh gemfile-env; lockfile 4.1.3; printf 'ENV.delete("RUBYGEMS_TLS_POLICY")\nENV.delete("RUBYOPT")\nsource "https://rubygems.org"\ngem "pocdep"\n' >Gemfile
echo 'require "bundler/setup"' >app.rb
try env BUNDLE_AUTO_INSTALL=true "$POC/bin/policy-exec" "$REQUIRE" ruby app.rb
expect "Gemfile deleting ENV keeps the selection made at boot" refused

echo "--- KNOWN LIMIT: the Gemfile is code and can disarm the client"
fresh gemfile-code; printf 'defined?(Gem::TLSPolicy) ? Gem::TLSPolicy.instance_variable_set(:@requirements, []) : PocEntry::StubClient.instance_variable_set(:@entries, [])\nsource "https://rubygems.org"\ngem "pocdep"\n' >Gemfile
try "$POC/bin/policy-exec" "$REQUIRE" bundle install
expect "(bypass reproduces)" passed

echo "--- library caller: explicit data, exception rather than exit"
cat >/tmp/explicit.rb <<'RUBY'
require "/poc/lib/poc_entry"
require "rubygems/remote_fetcher"
url = "https://rubygems.org/versions"
Gem::RemoteFetcher.fetcher.fetch_path(url) if ARGV.include?("--connect-first")
PocEntry.use(JSON.parse(File.read("/poc/examples/policies/require-pq-group.json")))
begin
  Gem::RemoteFetcher.fetcher.fetch_path(url)
rescue SystemExit, StandardError => e
  puts "rescued #{e.class}"
end
RUBY
sed -i '1i require "json"' /tmp/explicit.rb
fresh explicit; try ruby /tmp/explicit.rb
expect "refused, and the caller can rescue it" test "$(grep -c ^request /tmp/server.log)" = 0 -a "$status" = 0
grep ^rescued /tmp/out
try ruby "$POC/examples/library.rb"
expect "examples/library.rb reports and proceeds" passed
fresh pooled; try ruby /tmp/explicit.rb --connect-first
echo "requirement added after a pooled connection exists: requests=$(grep -c ^request /tmp/server.log) (1 = not reused)"

echo "--- lifetime: ENV changes made after Bundler loaded do not survive its re-exec"
fresh lifetime
expect "original env has no late variable" test "$(ruby -e 'require "bundler"; ENV["LATE"]="1"; Bundler.with_original_env { print ENV["LATE"].inspect }')" = nil

echo "--- no policy configured"
fresh absent; gemfile; try env RUBYOPT=$BOOT bundle install
expect "installs, with no output of ours" passed
expect "silent" test "$(grep -c tls-policy /tmp/out)" = 0

echo "--- startup: loaded features / activated specs / Gem::Net::HTTP loaded"
fresh startup
count='puts [$LOADED_FEATURES.size, Gem.loaded_specs.size, !!defined?(Gem::Net::HTTP)].join(" / ")'
printf 'no boot          %s\n' "$(ruby -e "$count")"
printf 'boot, no policy  %s\n' "$(ruby "$BOOT" -e "$count")"
printf 'boot, policy     %s\n' "$(RUBYGEMS_TLS_POLICY=$REQUIRE ruby "$BOOT" -e "$count")"
RUBYGEMS_TLS_POLICY=$REQUIRE ruby "$BOOT" -e 'puts "activated: #{Gem.loaded_specs.keys.join(" ")}"'

echo "--- compliant server (OpenSSL default groups): every caller proceeds"
start_server
for caller in $CALLERS; do
  run "$caller" launcher
  if [ "$status" != 0 ] || [ "$requests" = 0 ] || ! grep -q 'allow .*X25519MLKEM768' /tmp/out; then
    echo "FAIL: launcher with a compliant server: $caller"; cat /tmp/out; failures=$((failures + 1))
  fi
done
start_server X25519

echo "--- trace only, with a password in the source URL"
fresh observe
printf 'source "https://user:s3cretpw@rubygems.org"\ngem "pocdep"\n' >Gemfile
"$POC/bin/policy-exec" "$OBSERVE" bundle install >/tmp/out 2>&1 || { cat /tmp/out; failures=$((failures + 1)); }
grep -o '\[tls-policy\].*' /tmp/out | sort | uniq -c
! grep -q s3cretpw /tmp/out || { echo "FAIL: password printed"; failures=$((failures + 1)); }
echo "--- refusal, with a password in the source URL"
fresh refusal
printf 'source "https://user:s3cretpw@rubygems.org"\ngem "pocdep"\n' >Gemfile
"$POC/bin/policy-exec" "$REQUIRE" bundle install >/tmp/out 2>&1
grep '\[tls-policy\]' /tmp/out
! grep -q s3cretpw /tmp/out || { echo "FAIL: password printed"; failures=$((failures + 1)); }

kill $server
echo "failures=$failures"
exit $failures
