#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
set -eu
cd "$(dirname "$0")/.."
node --test tests/*.cjs
./tests/native.sh
./build.sh
node scripts/update-manifest.cjs
