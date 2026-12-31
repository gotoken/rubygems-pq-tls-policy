# Shared setup of the container scripts: a fixture repository served over TLS.
# start_server [GROUPS] chooses what the server offers.
set -u
POC=/poc
FIX=/tmp/fixture
unset BUNDLE_APP_CONFIG BUNDLE_SILENCE_ROOT_WARNING http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
ruby "$POC/support/fixture.rb" $FIX /gems/bundler-4.1.3.gem >/dev/null || exit 1
export SSL_CERT_FILE=$FIX/ca.pem
REQUIRE=$POC/examples/policies/require-pq-group.json
OBSERVE=$POC/examples/policies/observe-pq.json
AUTHENTICATED=$POC/examples/policies/require-authenticated.json
BOOT=-r$POC/lib/poc_entry/boot
BASE_PATH=$PATH
failures=0
server=

start_server() {
  [ -z "$server" ] || { kill $server; wait $server 2>/dev/null; rm -f $FIX/ready-443; }
  ruby "$POC/support/https_server.rb" $FIX 443 /tmp/server.log "$@" &
  server=$!
  for _ in $(seq 100); do [ -e $FIX/ready-443 ] && break; sleep 0.1; done
}
finish() {
  kill $server
  echo "failures=$failures"
  exit $failures
}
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
requests_seen() { grep -c ^request /tmp/server.log; }
# expect LABEL CONDITION...
expect() {
  local label=$1; shift
  if "$@"; then echo "ok   $label"; else echo "FAIL $label"; cat /tmp/out; failures=$((failures + 1)); fi
}
refused() { [ "$status" != 0 ] && [ "$(requests_seen)" = 0 ]; }
passed() { [ "$status" = 0 ] && [ "$(requests_seen)" != 0 ]; }
# try COMMAND...: runs it, keeping the status and the server's record
try() { : >/tmp/server.log; "$@" >/tmp/out 2>&1; status=$?; }
