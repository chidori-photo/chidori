#!/usr/bin/env bash
# Run a command that can't reach the real catalog, caches and settings, the NAS or the
# network. Tests and benchmarks run in it (docs/CI.md).
#
# Usage: scripts/with-temporary-home.sh [--read-volumes] COMMAND [ARGUMENT...]
#
# Foundation finds a temporary home folder, which is removed at the end, also
# when the command fails or is stopped. That isn't enough: UserDefaults goes
# through a service that uses the real home anyway, and code can look up the real
# home itself. So a sandbox closes the real Library and Trash, and that service;
# UserDefaults then keeps its values in memory. Child processes inherit all this.
#
# The sandbox also refuses to:
# - write anywhere else in the real home, except in .build of the current folder;
# - read or write in /Volumes, where the NAS is. With --read-volumes it may read there,
#   for a benchmark with photos that somebody names;
# - write in /Applications, where the installed chidori is;
# - use the network, also within this Mac. Making a socket file stays possible, because
#   a test needs one, but not connecting to it;
# - use the service for alert sounds. macOS plays one for each key that nothing in a test's
#   window takes, and the user would think that it comes from the app in front.
#
# If the sandbox can't start, the command doesn't run. `red-first.sh` does the same on its own.
set -euo pipefail

read_volumes=no
if [[ "${1:-}" == --read-volumes ]]; then
  read_volumes=yes
  shift
fi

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
# In a variable, or a stopped run would print all of it. A later rule wins over an earlier one.
profile='
  (version 1)
  (allow default)
  (deny file-read* file-write* (subpath (param "VOLUMES")))
  (deny file-write* (subpath (param "APPLICATIONS")))
  (deny file-write* (subpath (param "HOME")))
  (allow file-write* (subpath (param "BUILD")))
  (deny file-read* file-write*
    (subpath (string-append (param "HOME") "/Library"))
    (subpath (string-append (param "HOME") "/.Trash")))
  (deny network*)
  (allow network-bind (local unix-socket))
  (deny mach-lookup
    (global-name "com.apple.audio.SystemSoundServer-OSX")
    (global-name-prefix "com.apple.cfprefsd."))'
if [[ $read_volumes == yes ]]; then
  profile+=' (allow file-read* (subpath (param "VOLUMES")))'
fi
sandbox=(sandbox-exec -D VOLUMES=/Volumes -D APPLICATIONS=/Applications -D "HOME=$real"
  -D "BUILD=$(pwd -P)/.build" -p "$profile")
if ! "${sandbox[@]}" true; then
  echo "error: The sandbox that keeps tests away from your files, the NAS and the network can't start, so nothing ran." >&2
  exit 1
fi
CFFIXED_USER_HOME="$home" "${sandbox[@]}" "$@"
