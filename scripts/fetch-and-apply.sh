#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
#
# fetch-and-apply.sh [WORKDIR] [REF]
#
# Download the PVM development tree (virt-pvm/linux) and apply the
# no-FSGSBASE patch to it.
#
#   WORKDIR   where to place the tree   (default: ./work)
#   REF       branch/tag to fetch       (default: pvm)
#
# Prefers `git clone`; falls back to the GitHub codeload tarball when git or
# github.com is unreachable (e.g. behind an egress proxy that allows
# codeload.github.com but not github.com).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/.." && pwd)"
patch="$repo_root/patches/0001-KVM-x86-PVM-support-hosts-without-FSGSBASE.patch"

workdir="${1:-$PWD/work}"
ref="${2:-pvm}"
dest="$workdir/linux-pvm"

mkdir -p "$workdir"

if [ -d "$dest/.git" ] || [ -f "$dest/Makefile" ]; then
	echo "== tree already present at $dest, skipping download =="
elif git clone --depth 1 --single-branch --branch "$ref" \
		https://github.com/virt-pvm/linux.git "$dest" 2>/dev/null; then
	echo "== cloned via git =="
else
	echo "== git clone failed; falling back to codeload tarball =="
	tgz="$workdir/linux-pvm-$ref.tar.gz"
	curl -fSL --retry 3 -o "$tgz" \
		"https://codeload.github.com/virt-pvm/linux/tar.gz/refs/heads/$ref"
	mkdir -p "$dest"
	tar xzf "$tgz" -C "$dest" --strip-components=1
fi

echo "== applying patch =="
cd "$dest"
if [ -d .git ]; then
	git am "$patch" || { git am --abort 2>/dev/null || true; git apply "$patch"; \
		echo "   (applied with git apply; no commit recorded)"; }
else
	patch -p1 < "$patch"
fi

echo
echo "DONE: PVM tree with the no-FSGSBASE patch is at:"
echo "   $dest"
echo "Next: ./scripts/verify-build.sh \"$dest\""
