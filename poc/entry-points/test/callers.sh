#!/bin/bash
# Inside a container without network (see run.sh): which callers does each way
# of delivering the policy reach? The server offers only a classical group and
# the policy requires PQ, so a covered caller sends no request at all.
set -u
. /poc/test/common.sh
start_server X25519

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

cp /usr/local/etc/gemrc /tmp/gemrc.orig
printf -- '---\ntls_policy: %s\n' "$REQUIRE" >/usr/local/etc/gemrc
fresh system; gemfile; try env RUBYGEMS_TLS_POLICY=$OBSERVE RUBYOPT=$BOOT bundle install
expect "user env cannot relax the system gemrc" refused
fresh system; printf -- '---\ntls_policy: %s\n' "$OBSERVE" >"$HOME/.gemrc"; try env RUBYOPT=$BOOT gem fetch pocdep
expect "user gemrc cannot relax the system gemrc" refused
fresh system; try env RUBYOPT=$BOOT gem fetch --norc pocdep
expect "--norc does not drop it" refused
cp /tmp/gemrc.orig /usr/local/etc/gemrc

fresh launcher-append; try env RUBYGEMS_TLS_POLICY=$REQUIRE "$POC/bin/policy-exec" "$OBSERVE" gem fetch pocdep
expect "launcher option cannot drop an env policy" refused

fresh gemfile-env; lockfile 4.1.3; printf 'ENV.delete("RUBYGEMS_TLS_POLICY")\nENV.delete("RUBYOPT")\nsource "https://rubygems.org"\ngem "pocdep"\n' >Gemfile
echo 'require "bundler/setup"' >app.rb
try env BUNDLE_AUTO_INSTALL=true "$POC/bin/policy-exec" "$REQUIRE" ruby app.rb
expect "Gemfile deleting ENV keeps the selection made at boot" refused

echo "--- KNOWN LIMIT: the Gemfile is code and can disarm the client"
fresh gemfile-code; printf 'PocEntry::Gate.instance_variable_get(:@pending).clear\nsource "https://rubygems.org"\ngem "pocdep"\n' >Gemfile
try "$POC/bin/policy-exec" "$REQUIRE" bundle install
expect "(bypass reproduces)" passed

echo "--- compliant server (OpenSSL default groups): every caller proceeds"
start_server
for caller in $CALLERS; do
  run "$caller" launcher
  if [ "$status" != 0 ] || [ "$requests" = 0 ] || ! grep -q 'allow .*X25519MLKEM768' /tmp/out; then
    echo "FAIL: launcher with a compliant server: $caller"; cat /tmp/out; failures=$((failures + 1))
  fi
done
start_server X25519

# No policy first, to show the exposure; then the launcher.
echo "--- project ssl_verify_mode 0, untrusted certificate, require_authenticated"
unset SSL_CERT_FILE
start_server
project_off() { mkdir -p .bundle; printf -- 'BUNDLE_SSL_VERIFY_MODE: "0"\n' >>.bundle/config; }
for caller in $CALLERS; do
  fresh "off-$caller"; prepare "$caller"; project_off; try "${COMMAND[@]}"; without=$(requests_seen)
  fresh "on-$caller"; prepare "$caller"; project_off; try "$POC/bin/policy-exec" "$AUTHENTICATED" "${COMMAND[@]}"
  printf '%-17s without: requests=%-3s with: exit=%s requests=%s\n' "$caller" "$without" "$status" "$(requests_seen)"
  refused || { echo "FAIL: verification was weakened for $caller"; cat /tmp/out; failures=$((failures + 1)); }
done
export SSL_CERT_FILE=$FIX/ca.pem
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
expect "no bug report template" test "$(grep -c 'ERROR REPORT' /tmp/out)" = 0
! grep -q s3cretpw /tmp/out || { echo "FAIL: password printed"; failures=$((failures + 1)); }

finish
