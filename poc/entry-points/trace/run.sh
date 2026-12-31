#!/bin/sh
# Trace the order of events with no network access.
#   run.sh OUT_DIR GEMS_DIR [IMAGE]
# GEMS_DIR holds bundler-4.1.3.gem (`gem fetch bundler -v 4.1.3`).
here=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
exec "${DOCKER:-/usr/bin/docker}" run --rm --network none --add-host rubygems.org:127.0.0.1 --add-host index.rubygems.org:127.0.0.1 \
  -v "$here:/poc:ro" -v "$(cd "$1" && pwd):/out" -v "$(cd "$2" && pwd):/gems:ro" \
  "${3:-ruby:4.1.0-trixie}" bash /poc/trace/scenarios.sh
