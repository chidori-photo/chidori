#!/usr/bin/env bash
# How the libraries in this folder were made. Nothing runs this by itself.
#
# Usage: make.sh LIGHTCRAFT_CLI TAKEOVER OUTPUT    (all as full paths; OUTPUT must not exist yet)
#
# Both programs are from commit c425fc976a of LightCraft, the maintainer's own build. In a copy of it
# (`git archive`), with `takeover.rs` from this folder in `crates/catalog/examples`:
#
#     cargo build --locked -p lightcraft-cli
#     cargo build --locked -p lightcraft-catalog --example takeover
#
# All pictures, names and paths are made up. `snapshot` is made with LightCraft's own commands, as
# below. Its `catalog.log` is from the moment before `library.compact`. LightCraft empties it then,
# and if it is stopped just before that, the log has changes that the snapshot has too, as here.
# `takeover.rs` makes the others with LightCraft's catalog alone. `upgraded` and `earlier-build` start
# with the test data for old formats in LightCraft's repository, which has made-up photos too.
# `expected.json` is what LightCraft itself has in memory after it opened a copy of the library.
#
# `takeover OUTPUT 1000000` makes one with a million photos instead, to measure with.
set -euo pipefail

cli=$1
takeover=$2
output=$3
library=$output/snapshot/library
base=/tmp/lightcraft-example
rm -rf "$base"
mkdir -p "$base/Photos/2019/Rome" "$base/Photos/2020" "$base/Browsed" "$base/home" "$base/config"

python3 - "$base" <<'PYTHON'
import os, struct, sys, time, zlib

def picture(path, width, height, seed):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = b"".join(
        b"\0" + b"".join(bytes(((x * seed + y * 7) % 256, (x * 3 + y * seed) % 256, seed * 20)) for x in range(width))
        for y in range(height))
    path = os.path.join(sys.argv[1], path)
    with open(path, "wb") as file:
        file.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                   + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
    # LightCraft takes it as the time of capture, in the time zone of the Mac.
    moment = time.mktime((2019, 7, 14, 15, 21, seed, 0, 0, -1))
    os.utime(path, (moment, moment))

picture("Photos/2019/Rome/arch.png", 40, 30, 1)
picture("Photos/2019/Rome/caf\u00e9.png", 30, 40, 2)
picture("Photos/2019/tower.png", 32, 32, 3)
picture("Photos/2020/dog.png", 20, 30, 4)
picture("Photos/2020/harbor.png", 48, 32, 5)
picture("Browsed/plain.png", 24, 24, 6)
PYTHON

# Its settings go to a temporary folder. It can't reach the real ones, any other library or the network.
real=$(eval "cd ~$(id -un) && pwd -P")
profile='
  (version 1)
  (allow default)
  (deny network*)
  (deny file-read* file-write*
    (subpath "/Volumes")
    (subpath (string-append (param "HOME") "/Pictures"))
    (subpath (string-append (param "HOME") "/Library")))
  (deny file-write* (subpath (param "HOME")))'
run() {
  env -i PATH=/usr/bin:/bin HOME="$base/home" TMPDIR="$base" LIGHTCRAFT_CONFIG_DIR="$base/config" \
    sandbox-exec -D "HOME=$real" -p "$profile" "$cli" run --library "$base/library" --script -
}

run <<< '{"command":"library.import","params":{"paths":["/tmp/lightcraft-example/Photos"]}}'
# LightCraft adds to this file, and at the end puts an empty one in its place.
ln "$base/library/catalog.log" "$base/catalog.log"
run <<'COMMANDS'
{"command":"photo.setMeta","params":{"ids":[1],"addKeywords":["Places|Italy|Rome|Forum","Family"]}}
{"command":"photo.setMeta","params":{"ids":[2],"addKeywords":["places|italy|ROME","Caf\u00e9"]}}
{"command":"photo.setMeta","params":{"ids":[3],"addKeywords":["Cafe\u0301","Family|Rome"]}}
{"command":"photo.setMeta","params":{"ids":[4],"addKeywords":["Say \"cheese\" \\ smile"]}}
{"command":"keyword.create","params":{"name":"Places|France|Paris","parent":null,"synonyms":["Lutetia","City of Light"]}}
{"command":"keyword.create","params":{"name":"Archive","parent":null,"includeOnExport":false}}
{"command":"photo.label","params":{"ids":[1],"label":"red"}}
{"command":"photo.label","params":{"ids":[4],"label":"purple"}}
{"command":"photo.reject","params":{"ids":[3]}}
{"command":"photo.pick","params":{"ids":[4]}}
{"command":"label.setNames","params":{"names":{"red":"To print","blue":"Send to Anna"}}}
{"command":"photo.virtualCopy","params":{"ids":[1]}}
{"command":"photo.delete","params":{"ids":[5]}}
{"command":"library.browse","params":{"path":"/tmp/lightcraft-example/Browsed"}}
{"command":"album.create","params":{"name":"Projects","folder":true}}
{"command":"album.create","params":{"name":"2019","folder":true,"parent":1}}
{"command":"album.create","params":{"name":"Best of Rome","parent":2}}
{"command":"album.addPhotos","params":{"id":3,"ids":[1,2]}}
{"command":"album.setCover","params":{"id":3,"photo":1}}
{"command":"album.createSmart","params":{"name":"Rejected or red","parent":1,"rules":{"ruleSet":{"match":"any","rules":[{"field":"flag","op":"is","value":"reject"},{"field":"label","op":"is","value":"red"},{"group":{"match":"none","rules":[{"field":"keywords","op":"contains","value":"Rome"}]}}]}}}}
{"command":"album.createSmart","params":{"name":"In Italy","rules":{"keyword":"Places|Italy","labels":["red","blue"]}}}
{"command":"album.create","params":{"name":"Drafts"}}
{"command":"album.reorder","params":{"id":6,"before":5}}
{"command":"library.compact","params":{}}
COMMANDS

mkdir -p "$library"
cp "$base/library/catalog.snap" "$base/library/catalog.lock" "$base/catalog.log" "$library"
cp -R "$base/library/segments" "$library/"
rm -rf "$base"
"$takeover" "$output"
