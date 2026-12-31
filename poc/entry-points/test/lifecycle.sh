#!/bin/bash
# Deferred resolution, activation conflicts and the lifetime of requirements.
. /poc/test/common.sh
start_server X25519

# The features a process adds because of the boot file, and what it activates.
probe='puts $LOADED_FEATURES; puts "specs=#{defined?(Gem) ? Gem.loaded_specs.keys.sort.join(",") : "-"}"
puts "gem=#{defined?(Gem).inspect} http=#{!!defined?(Gem::Net::HTTP)}"'
added() { diff <(ruby "$@" -e "$probe") <(ruby "$@" "$BOOT" -e "$probe") | sed -n 's|^> .*/poc_entry/|poc_entry/|p; s|^> \(/.*\)|\1|p'; }
state() { ruby "$@" "$BOOT" -e "$probe" | grep -E '^(specs|gem)=' | tr '\n' ' '; }

echo "--- a policy is configured, nothing connects"
fresh idle; export RUBYGEMS_TLS_POLICY=$REQUIRE
for flags in "" --disable-gems; do
  echo "ruby $flags adds: $(added $flags | tr '\n' ' ')"
  echo "ruby $flags state: $(state $flags)"
  expect "no OpenSSL, parser or gem file added $flags" test -z "$(added $flags | grep -v ^poc_entry/ | grep -v rbconfig)"
  expect "activated gems as without boot $flags" test "$(ruby $flags -e "$probe" | grep ^specs)" = "$(ruby $flags "$BOOT" -e "$probe" | grep ^specs)"
done
expect "--disable-gems stays without RubyGems" test "$(ruby --disable-gems "$BOOT" -e 'p defined?(Gem)')" = nil
echo 'not json' >/tmp/broken.json
try env RUBYGEMS_TLS_POLICY=/tmp/broken.json ruby "$BOOT" -S bundle --version
expect "TRADE-OFF: an invalid policy is silent until something connects" test "$status" = 0 -a "$(grep -c tls-policy /tmp/out)" = 0
echo 'require "rubygems"; require "rubygems/remote_fetcher"; Gem::RemoteFetcher.fetcher.fetch_path("https://rubygems.org/versions")' >/tmp/fetch.rb
try ruby --disable-gems "$BOOT" /tmp/fetch.rb
expect "--disable-gems, RubyGems required later: still checked" refused

echo "--- resolution under concurrency"
cat >/tmp/threads.rb <<'RUBY'
require "rubygems/remote_fetcher"
8.times.map { Thread.new { Gem::RemoteFetcher.new.fetch_path("https://rubygems.org/versions") rescue SecurityError, StandardError } }.each(&:join)
RUBY
for policy in /tmp/broken.json $REQUIRE; do
  try env RUBYGEMS_TLS_POLICY=$policy ruby "$BOOT" /tmp/threads.rb
  expect "8 threads, $policy: no request" test "$(requests_seen)" = 0
done

echo "--- captured at startup: later changes do not alter the selection"
fresh snapshot; cp $REQUIRE p.json
cat >app.rb <<RUBY
File.write(ENV["RUBYGEMS_TLS_POLICY"], File.read("$OBSERVE"))
ENV.delete("RUBYGEMS_TLS_POLICY")
Dir.chdir("/")
load "/tmp/fetch.rb"
RUBY
try env RUBYGEMS_TLS_POLICY=$PWD/p.json ruby "$BOOT" app.rb
expect "file replaced, ENV removed, chdir: original policy applies" refused

echo "--- another version of a default gem in the Gemfile"
export RUBYGEMS_TLS_POLICY=$OBSERVE
fresh json-setup; printf 'source "https://rubygems.org"\ngem "json", "99.0.0"\n' >Gemfile
echo 'require "bundler/setup"; require "json"; puts "json=#{JSON::VERSION}"' >app.rb
try env BUNDLE_AUTO_INSTALL=true ruby "$BOOT" app.rb
expect "bundler/setup after auto-install activates the pinned json" grep -q json=99.0.0 /tmp/out
fresh json-inline
printf 'require "bundler/inline"\ngemfile do\n  source "https://rubygems.org"\n  gem "json", "99.0.0"\nend\nrequire "json"\nputs "json=#{JSON::VERSION}"\n' >app.rb
try ruby "$BOOT" app.rb
expect "bundler/inline activates the pinned json" grep -q json=99.0.0 /tmp/out

echo "--- lifetime across fork, subprocess and exec"
export RUBYGEMS_TLS_POLICY=$REQUIRE
fresh lifetime
# child LABEL EXPECTATION RUBY: the parent runs RUBY under the boot file
child() { echo "$3" >app.rb; try env RUBYOPT=$BOOT ruby app.rb; expect "$1" test "$([ "$(requests_seen)" = 0 ] && echo refused || echo sent)" = "$2"; }
fetch='load "/tmp/fetch.rb"'
child "fork before the first connection" refused "Process.wait(fork { $fetch })"
child "subprocess inheriting ENV" refused "system(RbConfig.ruby, '/tmp/fetch.rb')"
child "exec" refused "exec(RbConfig.ruby, '/tmp/fetch.rb')"
child "Bundler.with_unbundled_env subprocess" refused "require 'bundler'; Bundler.with_unbundled_env { system(RbConfig.ruby, '/tmp/fetch.rb') }"
child "NOT covered: subprocess with a cleared environment" sent "system({'SSL_CERT_FILE' => ENV['SSL_CERT_FILE']}, RbConfig.ruby, '/tmp/fetch.rb', unsetenv_others: true)"
cp $REQUIRE p.json
RUBYGEMS_TLS_POLICY=$PWD/p.json child "each process captures anew: a file replaced before spawn applies to the child" sent \
  "File.write('p.json', File.read('$OBSERVE')); system(RbConfig.ruby, '/tmp/fetch.rb')"
RUBYGEMS_TLS_POLICY=$OBSERVE child "fork after the first connection, new fetcher" sent "$fetch; Process.wait(fork { Gem::RemoteFetcher.new.fetch_path('https://rubygems.org/versions') })"
expect "  both report" test "$(grep -c '^\[tls-policy\]' /tmp/out)" = 2
unset RUBYGEMS_TLS_POLICY

echo "--- library requirement (PocEntry.use): this process and its forks only"
use="require '$POC/lib/poc_entry'; PocEntry.use({'version' => 1, 'key_exchange' => {'allowed_groups' => ['X25519MLKEM768'], 'on_mismatch' => 'reject', 'on_unavailable' => 'reject'}})"
library() { echo "$use; $3" >app.rb; try ruby app.rb; expect "$1" test "$([ "$(requests_seen)" = 0 ] && echo refused || echo sent)" = "$2"; }
library "explicit requirement" refused "$fetch"
library "fork inherits it" refused "Process.wait(fork { $fetch })"
library "NOT carried to a subprocess" sent "system(RbConfig.ruby, '/tmp/fetch.rb')"
library "NOT carried across exec" sent "exec(RbConfig.ruby, '/tmp/fetch.rb')"
library "a rejected connection can be rescued" refused "begin; $fetch; rescue SystemExit, SecurityError, StandardError => e; warn 'rescued ' + e.class.name; end"
grep ^rescued /tmp/out
library "requirement added after a pooled connection exists" refused "$fetch"
printf 'require "rubygems/remote_fetcher"\nrequire "%s"\nf = -> { Gem::RemoteFetcher.fetcher.fetch_path("https://rubygems.org/versions") }\nf.call\n%s\nf.call\n' "$POC/lib/poc_entry" "${use#*; }" >app.rb
try ruby app.rb
echo "after a pooled connection: requests=$(requests_seen) (the stand-in reuses it unchecked: 2; #28 client: 1)"

echo "--- plain HTTP under a required policy"
echo 'require "rubygems/remote_fetcher"; Gem::RemoteFetcher.fetcher.fetch_path("http://rubygems.org/versions")' >http.rb
try env RUBYGEMS_TLS_POLICY=$REQUIRE ruby "$BOOT" http.rb
expect "refused before the TCP connection" grep -q "refused: plain HTTP" /tmp/out

finish
