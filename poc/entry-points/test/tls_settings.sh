#!/bin/bash
# Ordinary TLS settings against a required authenticated connection. The server
# certificate comes from a CA the system does not trust; every case tries to
# make RubyGems or Bundler accept it.
. /poc/test/common.sh
CA=$FIX/ca.pem
unset SSL_CERT_FILE
start_server
cp /usr/local/etc/gemrc /tmp/gemrc.orig

project() { mkdir -p .bundle; printf -- '---\n%s: "%s"\n' "$1" "$2" >.bundle/config; }
user_bundle() { mkdir -p "$HOME/.bundle"; printf -- '---\n%s: "%s"\n' "$1" "$2" >"$HOME/.bundle/config"; }
# setting NAME: applies it to the fresh HOME and project; sets ENVIRONMENT
setting() {
  ENVIRONMENT=(env)
  cp /tmp/gemrc.orig /usr/local/etc/gemrc
  case $1 in
    none) ;;
    project-verify-none) project BUNDLE_SSL_VERIFY_MODE 0 ;;
    project-ca) project BUNDLE_SSL_CA_CERT $CA ;;
    project-verify-none-env-peer) project BUNDLE_SSL_VERIFY_MODE 0; ENVIRONMENT=(env BUNDLE_SSL_VERIFY_MODE=1) ;;
    env-verify-none) ENVIRONMENT=(env BUNDLE_SSL_VERIFY_MODE=0) ;;
    env-ca) ENVIRONMENT=(env BUNDLE_SSL_CA_CERT=$CA) ;;
    user-bundle-verify-none) user_bundle BUNDLE_SSL_VERIFY_MODE 0 ;;
    user-bundle-ca) user_bundle BUNDLE_SSL_CA_CERT $CA ;;
    user-gemrc-verify-none) echo 'ssl_verify_mode: 0' >"$HOME/.gemrc" ;;
    user-gemrc-ca) echo "ssl_ca_cert: $CA" >"$HOME/.gemrc" ;;
    system-gemrc-verify-none) echo 'ssl_verify_mode: 0' >/usr/local/etc/gemrc ;;
    GEMRC-verify-none) echo 'ssl_verify_mode: 0' >"$HOME/g"; ENVIRONMENT=(env GEMRC=$HOME/g) ;;
  esac
}
# probe PATH: which connection code runs
probe() {
  case $1 in
    gem) COMMAND=(gem fetch pocdep) ;;                                 # RubyGems pool
    metadata) gemfile; COMMAND=(bundle lock) ;;                        # Bundler pool
    download) gemfile; lockfile "$(current)"; COMMAND=(bundle install) ;; # Bundler's RemoteFetcher
  esac
}

printf '%-29s %-9s %-14s %s\n' setting path "without" "require_authenticated"
for name in none project-verify-none project-ca project-verify-none-env-peer env-verify-none env-ca \
  user-bundle-verify-none user-bundle-ca user-gemrc-verify-none user-gemrc-ca system-gemrc-verify-none GEMRC-verify-none; do
  for path in gem metadata download; do
    fresh t; setting $name; probe $path; try "${ENVIRONMENT[@]}" "${COMMAND[@]}"; without=$(requests_seen)
    fresh t; setting $name; probe $path
    try "${ENVIRONMENT[@]}" RUBYGEMS_TLS_POLICY=$AUTHENTICATED RUBYOPT=$BOOT "${COMMAND[@]}"; with=$(requests_seen)
    printf '%-29s %-9s requests=%-5s requests=%s%s\n' $name $path $without $with \
      "$(grep -q '\[tls-policy\] ignored' /tmp/out && echo ' (project setting ignored)')"
    case $name in
      *verify-none) [ $with = 0 ] || [ $name = project-verify-none-env-peer ] ;;
      *ca) if [ $name = project-ca ]; then [ $with = 0 ]; else [ $without = 0 ] || [ $with != 0 ]; fi ;;
      *) [ $with = 0 ] ;;
    esac || { echo "FAIL $name $path"; cat /tmp/out; failures=$((failures + 1)); }
  done
done
cp /tmp/gemrc.orig /usr/local/etc/gemrc
finish
