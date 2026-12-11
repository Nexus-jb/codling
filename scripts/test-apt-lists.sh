#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
#
# Checks, with a real apt, the helper's cleaning of apt's lists after
# apt-get update (clean_lists in Helper/codling-helper.c):
#
#   1. an index with an entry that has no Package field stops apt for every
#      source, as on the iPhone 14 Pro Max;
#   2. after the cleaning, apt reads the lists again, and the source's other
#      packages are still there;
#   3. the next apt-get update keeps the cleaned index while the source's
#      Release file is the same; when it changes, apt-get update gets the
#      index again, and the cleaning makes it readable again.
#
# A flat repository is served on 127.0.0.1. Needs apt, python3 and a C
# compiler, as on Ubuntu. Runs without root.

set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
server=
cleanup() {
    [ -n "$server" ] && kill "$server" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

failures=0
checks=0
expect() {
    checks=$((checks + 1))
    if [ "$1" != "$2" ]; then
        failures=$((failures + 1))
        echo "not ok: $3 (expected $2, got $1)" >&2
    fi
}

cc -std=gnu11 -Wall -Wextra -Werror -Wno-format-truncation -I"$here/Helper" -o "$work/driver" \
    "$here/Helper/tests/lists_driver.c" "$here/Helper/repack.c" "$here/Helper/sha256.c"
mkdir "$work/files"
"$work/driver" "$work/files"

# The index of the test source on the branch test/broken-index: an empty
# line in the middle of a package.
mkdir -p "$work/srv/repo"
cat > "$work/srv/repo/Packages" <<'INDEX'
Package: readable-one
Version: 1.0
Architecture: all
Filename: ./readable-one.deb
Size: 1
Description: An entry apt can read.

Depiction: https://example.com/
Name: The rest of an entry, after an empty line

Package: readable-two
Version: 1.0
Architecture: all
Filename: ./readable-two.deb
Size: 1
Description: Another entry apt can read.
INDEX
python3 -I - "$work/srv/repo" <<'PY'
import hashlib, os, sys
directory = sys.argv[1]
packages = open(os.path.join(directory, "Packages"), "rb").read()
open(os.path.join(directory, "Release"), "w").write(
    "Origin: Test\nLabel: Test\nSuite: stable\nCodename: test\nArchitectures: all\n"
    "Date: Sat, 21 Nov 2026 00:00:00 UTC\nSHA256:\n %s %d Packages\n"
    % (hashlib.sha256(packages).hexdigest(), len(packages)))
PY

port=$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -I -m http.server "$port" --bind 127.0.0.1 --directory "$work/srv" > "$work/http.log" 2>&1 &
server=$!

root="$work/root"
lists="$root/var/lib/apt/lists"
mkdir -p "$root/etc/apt/apt.conf.d" "$root/etc/apt/preferences.d" "$root/etc/apt/sources.list.d" \
    "$root/etc/apt/trusted.gpg.d" "$lists/partial" "$root/var/cache/apt/archives/partial" "$root/var/lib/dpkg"
touch "$root/var/lib/dpkg/status"
cat > "$root/etc/apt/sources.list.d/test.sources" <<SOURCES
Types: deb
URIs: http://127.0.0.1:$port/repo/
Suites: ./
SOURCES
cat > "$work/apt.conf" <<CONF
Dir "$root/";
Dir::State::status "$root/var/lib/dpkg/status";
Debug::NoLocking "true";
APT::Sandbox::User "$(id -un)";
Acquire::Languages "none";
CONF
export APT_CONFIG="$work/apt.conf"

for _ in 1 2 3 4 5 6 7 8 9 10; do
    if python3 -I -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:$port/repo/Release')" \
        2> /dev/null; then
        break
    fi
    sleep 0.5
done

found() {
    if grep -q "$1" "$2"; then echo 0; else echo 1; fi
}
plan() {
    status=0
    apt-get install -s -q "$@" > "$work/plan.log" 2>&1 || status=$?
    echo "$status"
}
# apt-get update reads the lists it stored before it ends, so it fails too.
update() {
    status=0
    apt-get update -q -o Acquire::AllowInsecureRepositories=true > "$work/update.log" 2>&1 || status=$?
    echo "$status"
}

# 1. apt-get update keeps the index as it is, and apt stops.
expect "$(update)" 100 "apt-get update stops at the entry it stored"
expect "$(found "Problem with MergeList" "$work/update.log")" 0 "apt-get update names the list"
expect "$(plan readable-one)" 100 "apt stops at an entry with no Package field"
expect "$(found "Encountered a section with no Package: header" "$work/plan.log")" 0 "apt says why"
expect "$(found "Problem with MergeList" "$work/plan.log")" 0 "apt names the list"

# 2. The helper's cleaning: apt works again, with both readable packages.
"$work/driver" clean "$lists" > "$work/note.txt"
expect "$(found "apt cannot read 1 entry in 127.0.0.1:${port}_repo_\._Packages" "$work/note.txt")" 0 "the helper names the list"
expect "$(plan readable-one readable-two)" 0 "apt reads the cleaned list"
expect "$(found "^Inst readable-one " "$work/plan.log")" 0 "the first package is there"
expect "$(found "^Inst readable-two " "$work/plan.log")" 0 "the second package is there"

# 3. The next update keeps the cleaned index while the Release file is the
# same, so there is nothing to clean.
expect "$(update)" 0 "the next update reads the cleaned list"
"$work/driver" clean "$lists" > "$work/note.txt"
expect "$(wc -c < "$work/note.txt" | tr -d ' ')" 0 "there is nothing to clean"

# A new version of the source: apt-get update gets the index again, with
# the entry it cannot read, and the cleaning leaves it out again.
cat >> "$work/srv/repo/Packages" <<'INDEX'

Package: readable-three
Version: 1.0
Architecture: all
Filename: ./readable-three.deb
Size: 1
Description: A package the new version adds.
INDEX
python3 -I - "$work/srv/repo" <<'PY'
import hashlib, os, sys
directory = sys.argv[1]
packages = open(os.path.join(directory, "Packages"), "rb").read()
open(os.path.join(directory, "Release"), "w").write(
    "Origin: Test\nLabel: Test\nSuite: stable\nCodename: test\nArchitectures: all\n"
    "Date: Sun, 22 Nov 2026 00:00:00 UTC\nSHA256:\n %s %d Packages\n"
    % (hashlib.sha256(packages).hexdigest(), len(packages)))
# Newer by more than the second Last-Modified counts in, or the server
# answers Not Modified.
later = os.path.getmtime(os.path.join(directory, "Release")) + 120
for name in ("Packages", "Release"):
    os.utime(os.path.join(directory, name), (later, later))
PY
expect "$(update)" 100 "the new version stops apt-get update again"
"$work/driver" clean "$lists" > "$work/note.txt"
expect "$(found "apt cannot read 1 entry" "$work/note.txt")" 0 "the entry is left out again"
expect "$(plan readable-three)" 0 "apt reads the new version's list"

if [ "$failures" -ne 0 ]; then
    echo "$failures of $checks checks failed" >&2
    exit 1
fi
echo "$checks checks passed"
