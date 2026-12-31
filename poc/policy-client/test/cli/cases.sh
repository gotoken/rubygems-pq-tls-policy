#!/bin/bash
# Real `gem` and `bundle` runs against a local repository that answers for
# rubygems.org. Runs inside a container without network; see run.sh.
# Every command gets a required policy. For each run this prints the exit
# status and what the server saw: handshakes and requests.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ENTRY=${ENTRY:?directory of poc/entry-points}
FIX=/tmp/fixture
unset BUNDLE_APP_CONFIG BUNDLE_SILENCE_ROOT_WARNING http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
ruby "$ENTRY/support/fixture.rb" $FIX /gems/bundler-4.1.3.gem >/dev/null || exit 1
export SSL_CERT_FILE=$FIX/ca.pem
BASE_PATH=$PATH
failures=0
server=

start_server() { # [GROUPS]
  [ -n "$server" ] && { kill $server; wait $server 2>/dev/null; }
  rm -f $FIX/ready-443
  ruby "$ENTRY/support/https_server.rb" $FIX 443 /tmp/server.log "$@" &
  server=$!
  for _ in $(seq 100); do [ -e $FIX/ready-443 ] && break; sleep 0.1; done
}
fresh() {
  export HOME=/tmp/s/$1/home GEM_HOME=/tmp/s/$1/gems
  mkdir -p "$HOME" "$GEM_HOME" "/tmp/s/$1/app"
  export PATH=$GEM_HOME/bin:$BASE_PATH
  cd "/tmp/s/$1/app" || exit 1
}
current() { ruby -e 'require "bundler/version"; print Bundler::VERSION'; }
gemfile() { printf 'source "https://rubygems.org"\ngem "pocdep"\n' >Gemfile; }
lockfile() {
  printf 'GEM\n  remote: https://rubygems.org/\n  specs:\n    pocdep (1.0.0)\n\nPLATFORMS\n  ruby\n  x86_64-linux\n\nDEPENDENCIES\n  pocdep\n\nBUNDLED WITH\n  %s\n' "$1" >Gemfile.lock
}
prepare() {
  unset BUNDLE_AUTO_INSTALL
  case $1 in
    gem-fetch) COMMAND=(gem fetch pocdep) ;;
    gem-install) COMMAND=(gem install --no-document pocdep) ;;
    bundle-install) gemfile; COMMAND=(bundle install) ;;
    bundle-install-locked) gemfile; lockfile "$(current)"; COMMAND=(bundle install) ;;
    bundle-lock) gemfile; COMMAND=(bundle lock) ;;
    bundle-update) gemfile; lockfile "$(current)"; COMMAND=(bundle update --all) ;;
    bundle-outdated) gemfile; lockfile "$(current)"; COMMAND=(bundle outdated) ;;
    bundle-self-install) gemfile; lockfile 4.1.3; COMMAND=(bundle install) ;;
    bundle-plugin) printf 'source "https://rubygems.org"\nplugin "pocplug"\n' >Gemfile; COMMAND=(bundle install) ;;
    bundle-exec-auto) gemfile; lockfile "$(current)"; export BUNDLE_AUTO_INSTALL=true; COMMAND=(bundle exec true) ;;
    inline) printf 'require "bundler/inline"\ngemfile do\n  source "https://rubygems.org"\n  gem "pocdep"\nend\n' >app.rb; COMMAND=(ruby app.rb) ;;
  esac
}
CALLERS="gem-fetch gem-install bundle-install bundle-install-locked bundle-lock bundle-update bundle-outdated
  bundle-self-install bundle-plugin bundle-exec-auto inline"

run() { # LABEL CALLER
  fresh "$1-$2"; prepare "$2"
  : >/tmp/server.log
  POC_TLS_POLICY=$HERE/require-pq.json RUBYOPT=-r$HERE/preload.rb "${COMMAND[@]}" >/tmp/out 2>&1
  status=$?
  handshakes=$(grep -c ^handshake /tmp/server.log)
  requests=$(grep -c ^request /tmp/server.log)
  printf '%-10s %-22s exit=%-3s handshakes=%-2s requests=%s\n' "$1" "$2" "$status" "$handshakes" "$requests"
}
fail() { echo "FAIL: $1"; sed 's/^/    /' /tmp/out | head -30; failures=$((failures + 1)); }

echo "--- server offers only X25519: every command must stop, with no request and no second attempt"
start_server X25519
for caller in $CALLERS; do
  run refused "$caller"
  [ "$status" != 0 ] || fail "$caller exited 0"
  [ "$requests" = 0 ] || fail "$caller sent a request"
  expected=1; [ "$caller" = inline ] && expected=2 # the forked child, then the parent
  [ "$handshakes" = "$expected" ] || fail "$caller made $handshakes handshakes, expected $expected"
  grep -q "TLS policy rejected the connection to" /tmp/out || fail "$caller did not print the reason"
  grep -qi "unexpected error\|Going on using\|Retrying" /tmp/out && fail "$caller treated it as a bug, a retry or a warning"
done

echo "--- verification disabled on a compliant server: still refused"
start_server
fresh noverify-gem; printf -- '---\n:ssl_verify_mode: 0\n' >"$HOME/.gemrc"; COMMAND=(gem fetch pocdep)
: >/tmp/server.log
POC_TLS_POLICY=$HERE/require-pq.json RUBYOPT=-r$HERE/preload.rb "${COMMAND[@]}" >/tmp/out 2>&1; status=$?
printf '%-10s %-22s exit=%-3s handshakes=%-2s requests=%s\n' noverify gem-fetch "$status" "$(grep -c ^handshake /tmp/server.log)" "$(grep -c ^request /tmp/server.log)"
{ [ "$status" != 0 ] && [ "$(grep -c ^request /tmp/server.log)" = 0 ] && grep -q "verification is disabled" /tmp/out; } || fail "gem fetch with ssl_verify_mode 0"
fresh noverify-bundle; gemfile; mkdir -p "$HOME/.bundle"; printf -- '---\nBUNDLE_SSL_VERIFY_MODE: 0\n' >"$HOME/.bundle/config"; COMMAND=(bundle lock)
: >/tmp/server.log
POC_TLS_POLICY=$HERE/require-pq.json RUBYOPT=-r$HERE/preload.rb "${COMMAND[@]}" >/tmp/out 2>&1; status=$?
printf '%-10s %-22s exit=%-3s handshakes=%-2s requests=%s\n' noverify bundle-lock "$status" "$(grep -c ^handshake /tmp/server.log)" "$(grep -c ^request /tmp/server.log)"
{ [ "$status" != 0 ] && [ "$(grep -c ^request /tmp/server.log)" = 0 ] && grep -q "verification is disabled" /tmp/out; } || fail "bundle lock with ssl_verify_mode 0"

echo "--- compliant server: the same commands work"
for caller in $CALLERS; do
  run allowed "$caller"
  [ "$status" = 0 ] || fail "$caller failed on a compliant server"
  [ "$requests" != 0 ] || fail "$caller sent no request"
done

kill $server
echo "failures: $failures"
exit $((failures > 0))
