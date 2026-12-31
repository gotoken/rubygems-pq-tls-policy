#!/bin/sh
# usage: test/cli/run.sh IMAGE ENTRY_POINTS_DIR GEM_DIR
#   IMAGE             Ruby with RubyGems master + rubygems.patch +
#                     poc/entry-points/process-requirements.patch installed (ruby setup.rb)
#   ENTRY_POINTS_DIR  a checkout of poc/entry-points (fixture and server)
#   GEM_DIR           directory holding bundler-4.1.3.gem
set -eu
here=$(cd "$(dirname "$0")/../.." && pwd)
exec docker run --rm --network none \
  --add-host rubygems.org:127.0.0.1 --add-host index.rubygems.org:127.0.0.1 \
  -v "$here:/w:ro" -v "$2:/entry:ro" -v "$3:/gems:ro" -e ENTRY=/entry \
  "$1" bash /w/test/cli/cases.sh
