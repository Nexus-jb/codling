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
#      index again, and the cleaning makes it readable again;
#
# and its filling in of indexes apt skipped (fill_lists):
#
#   4. apt-get update skips the index of a source whose Release file lists
#      only compressed copies of it, as the ichitaso repository's does, so
#      apt does not know its packages;
#   5. the helper gets the compressed copy apt prefers, checked against the
#      Release file's hash, and apt can then plan and download the source's
#      packages, also from a source with suites and components;
#   6. a copy that does not match the hash is not used.
#
# Repositories are served on 127.0.0.1. Needs apt, python3 and a C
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

# 4. Sources whose Release files list only compressed copies of their
# indexes: a flat one, as the ichitaso repository, and one with a suite and a
# component.
architecture=$(dpkg --print-architecture)
python3 -I - "$work/srv" "$architecture" <<'PY'
import bz2, gzip, hashlib, lzma, os, subprocess, sys
srv, architecture = sys.argv[1], sys.argv[2]

def deb(directory, package):
    build = os.path.join(srv, "build-" + package)
    os.makedirs(os.path.join(build, "DEBIAN"))
    with open(os.path.join(build, "DEBIAN", "control"), "w") as control:
        control.write("Package: %s\nVersion: 1.0\nArchitecture: all\nMaintainer: Test <test@example.com>\n"
                      "Description: A package from a source that lists only compressed indexes.\n" % package)
    path = os.path.join(directory, package + ".deb")
    subprocess.run(["dpkg-deb", "--root-owner-group", "-b", build, path], check=True, stdout=subprocess.DEVNULL)
    data = open(path, "rb").read()
    return ("Package: %s\nVersion: 1.0\nArchitecture: all\nFilename: %%s%s.deb\nSize: %d\nSHA256: %s\n"
            "Description: A package from a source that lists only compressed indexes.\n"
            % (package, package, len(data), hashlib.sha256(data).hexdigest()))

def release(directory, files, extra=""):
    lines = ["Origin: Test", "Label: Test", "Suite: stable", "Codename: test", "Architectures: " + architecture,
             "Date: Sat, 12 Dec 2026 00:00:00 UTC" + extra, "MD5Sum:"]
    for name, data in files:
        lines.append(" %s %d %s" % (hashlib.md5(data).hexdigest(), len(data), name))
    lines.append("SHA256:")
    for name, data in files:
        lines.append(" %s %d %s" % (hashlib.sha256(data).hexdigest(), len(data), name))
    open(os.path.join(directory, "Release"), "w").write("\n".join(lines) + "\n")

flat = os.path.join(srv, "compressed")
os.makedirs(os.path.join(flat, "debs"))
index = (deb(os.path.join(flat, "debs"), "compressed-one") % "./debs/").encode()
packed = [("Packages.gz", gzip.compress(index)), ("Packages.bz2", bz2.compress(index))]
for name, data in packed:
    open(os.path.join(flat, name), "wb").write(data)
release(flat, packed)

dists = os.path.join(srv, "components")
suite = os.path.join(dists, "dists", "stable")
binary = os.path.join(suite, "main", "binary-" + architecture)
os.makedirs(binary)
os.makedirs(os.path.join(dists, "pool"))
index = (deb(os.path.join(dists, "pool"), "component-one") % "pool/").encode()
packed = [("main/binary-%s/Packages.xz" % architecture, lzma.compress(index)),
          ("main/binary-%s/Packages.gz" % architecture, gzip.compress(index))]
for name, data in packed:
    open(os.path.join(suite, name), "wb").write(data)
release(suite, packed)
PY
cat > "$root/etc/apt/sources.list.d/compressed.sources" <<SOURCES
Types: deb
URIs: http://127.0.0.1:$port/compressed/
Suites: ./
Trusted: yes

Types: deb
URIs: http://127.0.0.1:$port/components/
Suites: stable
Components: main
Trusted: yes
SOURCES
flat_list="127.0.0.1:${port}_compressed_._Packages"
component_list="127.0.0.1:${port}_components_dists_stable_main_binary-${architecture}_Packages"
download() {
    status=0
    apt-get install -q -y --download-only "$@" > "$work/download.log" 2>&1 || status=$?
    echo "$status"
}

expect "$(update)" 0 "apt-get update reads the sources"
expect "$(found "Skipping acquire of configured file 'Packages' as repository 'http://127.0.0.1:$port/compressed ./ InRelease' does not seem to provide it" "$work/update.log")" 0 \
    "apt-get update skips the flat source's index"
expect "$(found "does not seem to provide it" "$work/update.log")" 0 "and the component's"
expect "$(plan compressed-one)" 100 "apt does not know the flat source's package"
expect "$(found "Unable to locate package compressed-one" "$work/plan.log")" 0 "apt says so"

# 5. The helper fills them in.
"$work/driver" fill "$lists" > "$work/note.txt"
expect "$(found "apt skipped $flat_list, as its source's Release file lists only compressed copies of it, so Codling gave apt Packages.bz2, checked" "$work/note.txt")" 0 \
    "the helper gives apt the flat source's bz2 copy, which apt prefers to gz"
expect "$(found "apt skipped $component_list, .* so Codling gave apt main/binary-$architecture/Packages.xz" "$work/note.txt")" 0 \
    "and the component's xz copy"
expect "$(plan compressed-one component-one)" 0 "apt plans both packages"
expect "$(found "^Inst compressed-one " "$work/plan.log")" 0 "the flat source's package is there"
expect "$(found "^Inst component-one " "$work/plan.log")" 0 "the component's package is there"
expect "$(download compressed-one component-one)" 0 "apt downloads both, checked against the filled lists"
expect "$([ -f "$root/var/cache/apt/archives/compressed-one_1.0_all.deb" ] && echo 0 || echo 1)" 0 "the flat package was downloaded"
expect "$([ -f "$root/var/cache/apt/archives/component-one_1.0_all.deb" ] && echo 0 || echo 1)" 0 "the component's package was downloaded"
expect "$(ls -A "$lists/partial" | grep -c codling || true)" 0 "the helper leaves nothing in partial"
"$work/driver" fill "$lists" > "$work/note.txt"
expect "$(wc -c < "$work/note.txt" | tr -d ' ')" 0 "a second fill finds nothing to do"

# The next apt-get update takes the filled lists away again, and the helper
# fills them in again.
expect "$(update)" 0 "the next update"
expect "$([ -e "$lists/$flat_list" ] && echo 0 || echo 1)" 1 "apt took the filled list away"
"$work/driver" fill "$lists" > "$work/note.txt"
expect "$(plan compressed-one component-one)" 0 "the helper fills them in again"

# 6. A copy that does not match the Release file's hash is not used.
printf 'Package: compressed-two\nVersion: 1.0\nArchitecture: all\nFilename: ./debs/compressed-one.deb\n' \
    | bzip2 > "$work/srv/compressed/Packages.bz2"
expect "$(update)" 0 "an update with a changed copy"
"$work/driver" fill "$lists" > "$work/note.txt"
expect "$(found "and Codling could not give apt Packages.bz2: the download failed or did not match the hash in the Release file" "$work/note.txt")" 0 \
    "the helper says why it did not use it"
expect "$([ -e "$lists/$flat_list" ] && echo 0 || echo 1)" 1 "and leaves the list out"
expect "$(plan compressed-two)" 100 "apt does not know what the copy added"
expect "$(plan component-one)" 0 "and the other source is still filled in"

if [ "$failures" -ne 0 ]; then
    echo "$failures of $checks checks failed" >&2
    exit 1
fi
echo "$checks checks passed"
