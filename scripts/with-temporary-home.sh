#!/usr/bin/env bash
# Run a command that can't reach the real home's Library: the catalog, caches,
# settings and iCloud Drive. Tests and benchmarks run in it (docs/CI.md).
#
# Usage: scripts/with-temporary-home.sh COMMAND [ARGUMENT...]
#
# Foundation finds a temporary home folder, which is removed at the end, also
# when the command fails or is stopped. That isn't enough: UserDefaults goes
# through a service that uses the real home anyway, and code can look up the real
# home itself. So a sandbox closes the real Library and Trash, and that service;
# UserDefaults then keeps its values in memory. Child processes inherit all this.
#
# It also closes the service for alert sounds. macOS plays one for each key that nothing in a
# test's window takes, and the user would think that it comes from the app in front.
#
# `red-first.sh` does the same on its own.
set -euo pipefail

home=$(mktemp -d)
# Again if something that is just being stopped still writes there.
remove_home() {
  local i
  for ((i = 0; i < 20; i++)); do
    if rm -rf "$home" 2>/dev/null; then return; fi
    sleep 0.1
  done
}
trap remove_home EXIT

# From the user database, as $HOME may be another one.
real=$(eval "cd ~$(id -un) && pwd -P")
# In a variable, or a stopped run would print all of it.
profile='
  (version 1)
  (allow default)
  (deny file-read* file-write*
    (subpath (string-append (param "HOME") "/Library"))
    (subpath (string-append (param "HOME") "/.Trash")))
  (deny mach-lookup
    (global-name "com.apple.audio.SystemSoundServer-OSX")
    (global-name-prefix "com.apple.cfprefsd."))'
CFFIXED_USER_HOME="$home" sandbox-exec -D "HOME=$real" -p "$profile" "$@"
