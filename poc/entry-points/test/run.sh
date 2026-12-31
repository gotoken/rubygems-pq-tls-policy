#!/bin/sh
# Unit tests and the container scripts, all without network.
#   run.sh GEMS_DIR [IMAGE]
here=$(cd "$(dirname "$0")/.." && pwd)
root=$(cd "$here/../.." && pwd)
docker=${DOCKER:-/usr/bin/docker}
image=${2:-ruby:4.1.0-trixie}
"$docker" run --rm --network none -v "$root/poc:/repo/poc:ro" "$image" \
  ruby /repo/poc/entry-points/test/entry_test.rb || exit 1
status=0
for script in callers lifecycle tls_settings; do
  echo "=== $script"
  "$docker" run --rm --network none --add-host rubygems.org:127.0.0.1 --add-host index.rubygems.org:127.0.0.1 \
    -v "$here:/poc:ro" -v "$(cd "$1" && pwd):/gems:ro" "$image" bash /poc/test/$script.sh || status=1
done
exit $status
