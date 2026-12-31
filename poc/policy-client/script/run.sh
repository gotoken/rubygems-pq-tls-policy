#!/bin/sh
# Applies rubygems.patch to a copy of a RubyGems library tree and runs the
# tests against it.
#   script/run.sh <directory containing rubygems.rb> [minitest arguments]
# for example <rubygems checkout>/lib, or /usr/local/lib/ruby/4.1.0.
set -eu

lib=${1:?usage: script/run.sh <directory containing rubygems.rb> [minitest arguments]}
shift
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

mkdir "$work/lib"
cp -R "$lib/rubygems.rb" "$lib/rubygems" "$lib/bundler.rb" "$lib/bundler" "$work/lib/"
# Manifest.txt exists only in a checkout, not in an installed tree.
(cd "$work" && git apply --exclude=Manifest.txt "$here/rubygems.patch")

cd "$here"
ruby --disable-gems -I "$work/lib" -r rubygems test/all.rb "$@"
