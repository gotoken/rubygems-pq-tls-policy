#!/bin/sh
# Runs each scenario with the released gem's hook on the stock RubyGems and
# with the PoC on a patched tree.
#   experiments/compare_gem.sh <patched lib directory>
set -eu
patched=${1:?usage: experiments/compare_gem.sh <patched lib directory>}
cd "$(dirname "$0")/.."
for scenario in pq-group classic-group rsa-leaf chain_any-with-unrelated-certificate; do
  MODE=gem GEM_PLUGIN="$PWD/../../lib/rubygems_plugin.rb" ruby experiments/compare_gem.rb "$scenario"
  MODE=poc ruby --disable-gems -I "$patched" -r rubygems experiments/compare_gem.rb "$scenario"
done
