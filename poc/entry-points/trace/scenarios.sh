#!/bin/bash
# Runs inside the container (see run.sh). Writes one trace per scenario to /out.
set -u
POC=/poc
rm -f /out/*.trace
FIX=/tmp/fixture
unset BUNDLE_APP_CONFIG BUNDLE_SILENCE_ROOT_WARNING http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
ruby "$POC/support/fixture.rb" $FIX /gems/bundler-4.1.3.gem >/dev/null || exit 1
ruby "$POC/support/https_server.rb" $FIX 443 /tmp/server.log &
for _ in $(seq 100); do [ -e $FIX/ready-443 ] && break; sleep 0.1; done
export SSL_CERT_FILE=$FIX/ca.pem

fresh() { # NAME: empty HOME, GEM_HOME and project directory
  export HOME=/tmp/s/$1/home GEM_HOME=/tmp/s/$1/gems
  APP=/tmp/s/$1/app
  mkdir -p "$HOME" "$GEM_HOME/plugins" "$APP"
  echo '' >"$GEM_HOME/plugins/poc_mark_plugin.rb"
  export PATH=$GEM_HOME/bin:$BASE_PATH
  cd "$APP" || exit 1
}
BASE_PATH=$PATH
gemfile() { printf 'source "https://rubygems.org"\ngem "pocdep"\n' >Gemfile; }
lockfile() { # BUNDLER_VERSION
  printf 'GEM\n  remote: https://rubygems.org/\n  specs:\n    pocdep (1.0.0)\n\nPLATFORMS\n  ruby\n  x86_64-linux\n\nDEPENDENCIES\n  pocdep\n\nBUNDLED WITH\n  %s\n' "$1" >Gemfile.lock
}
current() { bundle --version | awk '{print $NF}'; }
traced() { # NAME COMMAND...
  local name=$1; shift
  : >/tmp/server.log
  POC_TRACE_LOG=/out/$name.trace RUBYOPT=-r$POC/trace/tracer.rb "$@" >/out/$name.out 2>&1
  echo "exit=$? handshakes=$(grep -c handshake /tmp/server.log) requests=$(grep -c ^request /tmp/server.log)" >/out/$name.status
  echo "$name: $(cat /out/$name.status)"
}

cat >/tmp/fetch.rb <<'RUBY'
require "rubygems/remote_fetcher"
Gem::RemoteFetcher.fetcher.fetch_path("https://rubygems.org/versions")
RUBY
cat >/tmp/inline.rb <<'RUBY'
require "bundler/inline"
gemfile do
  source "https://rubygems.org"
  gem "pocdep"
end
RUBY

fresh gem-install; traced gem-install gem install --no-document pocdep
fresh gem-fetch
printf -- '---\n:verbose: true\n' >"$HOME/.gemrc"
traced gem-fetch gem fetch pocdep
fresh cli-install; gemfile; traced cli-install bundle install
fresh cli-lock; gemfile; traced cli-lock bundle lock
fresh cli-update; gemfile; bundle install >/dev/null 2>&1; traced cli-update bundle update --all
fresh cli-outdated; gemfile; bundle install >/dev/null 2>&1; traced cli-outdated bundle outdated
fresh cli-path; gemfile; bundle config set --local path vendor/bundle >/dev/null; traced cli-path bundle install
fresh cli-exec-auto-off; gemfile; lockfile "$(current)"; traced cli-exec-auto-off bundle exec true
fresh cli-exec-auto-on; gemfile; lockfile "$(current)"; BUNDLE_AUTO_INSTALL=true traced cli-exec-auto-on bundle exec true
fresh cli-switch; gemfile; lockfile 4.1.3; traced cli-switch bundle install
fresh library; traced library ruby /tmp/fetch.rb
fresh inline; traced inline ruby /tmp/inline.rb
fresh setup-auto-off; gemfile; lockfile "$(current)"; echo 'require "bundler/setup"' >app.rb
traced setup-auto-off ruby app.rb
fresh setup-auto-on; gemfile; lockfile "$(current)"; echo 'require "bundler/setup"' >app.rb
BUNDLE_AUTO_INSTALL=true traced setup-auto-on ruby app.rb
fresh setup-switch; gemfile; lockfile 4.1.3; echo 'require "bundler/setup"' >app.rb
gem install --no-document /gems/bundler-4.1.3.gem >/dev/null 2>&1; traced setup-switch ruby app.rb
# The locked Bundler is already installed: RubyGems picks it when activating.
fresh cli-switch-installed; gemfile; lockfile 4.1.3
gem install --no-document /gems/bundler-4.1.3.gem >/dev/null 2>&1; traced cli-switch-installed bundle install
# The locked Bundler is missing and a library script triggers auto-install.
fresh setup-switch-auto-on; gemfile; lockfile 4.1.3; echo 'require "bundler/setup"; puts "app body"' >app.rb
BUNDLE_AUTO_INSTALL=true traced setup-switch-auto-on ruby app.rb
# Gemfile asks for a Bundler plugin.
fresh cli-plugin; printf 'source "https://rubygems.org"\nplugin "pocplug"\ngem "pocdep"\n' >Gemfile
traced cli-plugin bundle install
kill %1
