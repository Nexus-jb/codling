#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
#
# Tests the root helper's time limit for apt-get update and downloads
# (run_collect_within in Helper/codling-helper.c) with a driver that
# includes it. Needs a C compiler, as on Ubuntu.

set -eu

here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cc -std=gnu11 -Wall -Wextra -Werror -Wno-format-truncation -I"$here/Helper" -o "$work/driver" \
    "$here/Helper/tests/run_driver.c" "$here/Helper/repack.c" "$here/Helper/sha256.c"
"$work/driver"
