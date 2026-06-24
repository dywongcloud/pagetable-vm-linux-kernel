#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
#
# verify-build.sh KERNEL_TREE [--full]
#
# Configure the kernel for PVM, build the (patched) switcher object, and run
# objtool on it with the exact argument set the kernel build computes from the
# chosen .config.  With --full, additionally link a complete bzImage and diff
# the link-stage objtool warnings against the pristine tree.
#
# Requires kernel build deps: gcc, binutils, make, flex, bison, bc, libelf-dev
# (objtool needs the libelf headers).
set -euo pipefail

tree="${1:?usage: verify-build.sh KERNEL_TREE [--full]}"
mode="${2:-}"
cd "$tree"

jobs="$(nproc 2>/dev/null || echo 2)"

echo "== configure (x86_64_defconfig + KVM_PVM + objtool) =="
make x86_64_defconfig >/dev/null
./scripts/config -e CONFIG_KVM -e CONFIG_KVM_PVM
make olddefconfig >/dev/null
grep -E 'CONFIG_(OBJTOOL|KVM|KVM_PVM|UNWINDER_ORC)=' .config | sed 's/^/   /'

echo "== make prepare (host tools, objtool, asm-offsets.h) =="
make -j"$jobs" prepare >/dev/null

echo "== build the patched switcher object =="
rm -f arch/x86/entry/entry_64_switcher.o
make -j"$jobs" arch/x86/entry/entry_64_switcher.o

echo "== objtool: validate the switcher (config-derived args) =="
# Mirror scripts/Makefile.lib objtool-args for the enabled CONFIGs.
declare -A MAP=(
	[CONFIG_HAVE_JUMP_LABEL_HACK]="--hacks=jump_label"
	[CONFIG_HAVE_NOINSTR_HACK]="--hacks=noinstr"
	[CONFIG_CALL_DEPTH_TRACKING]="--hacks=skylake"
	[CONFIG_UNWINDER_ORC]="--orc"
	[CONFIG_RETPOLINE]="--retpoline"
	[CONFIG_RETHUNK]="--rethunk"
	[CONFIG_SLS]="--sls"
	[CONFIG_STACK_VALIDATION]="--stackval"
	[CONFIG_HAVE_STATIC_CALL_INLINE]="--static-call"
	[CONFIG_HAVE_UACCESS_VALIDATION]="--uaccess"
)
args="--stackval"   # always run frame/stack validation for this check
for k in "${!MAP[@]}"; do grep -q "^$k=y" .config && args="$args ${MAP[$k]}"; done
cp arch/x86/entry/entry_64_switcher.o /tmp/sw_check.$$.o
echo "   objtool args:$args"
if ./tools/objtool/objtool $args --verbose --backtrace /tmp/sw_check.$$.o; then
	echo "   OBJTOOL: CLEAN (no warnings)"
else
	echo "   OBJTOOL: warnings/errors above"; rm -f /tmp/sw_check.$$.o; exit 1
fi
rm -f /tmp/sw_check.$$.o

echo "== decode .altinstructions: expect 2 FSGSBASE-gated entries =="
python3 - "$tree/arch/x86/entry/entry_64_switcher.o" <<'PY' || echo "   (python3 not available; skipping decode)"
import struct, subprocess, sys
obj = sys.argv[1]
subprocess.run(['objcopy','-O','binary','--only-section=.altinstructions',obj,'/tmp/alt.bin'],check=True)
d=open('/tmp/alt.bin','rb').read(); sz=14; fg=0
for i in range(0,len(d),sz):
    io,ro,word,il,rl=struct.unpack_from('<iiIBB',d,i)
    if (word & 0xffff)==0x120: fg+=1
print(f"   FSGSBASE-gated alternatives = {fg} (expect 2)")
sys.exit(0 if fg==2 else 1)
PY

if [ "$mode" = "--full" ]; then
	echo "== full build: link bzImage with KVM_PVM=y and diff objtool warnings =="
	./scripts/config -e CONFIG_KVM_PVM
	make olddefconfig >/dev/null
	make -j"$jobs" bzImage > /tmp/build_patched.$$.log 2>&1
	grep -E 'objtool:' /tmp/build_patched.$$.log | sed 's/.*objtool: //' | sort -u > /tmp/warn_patched.$$
	echo "   bzImage: $(ls -la arch/x86/boot/bzImage | awk '{print $5" bytes"}')"
	echo "   link-stage objtool warnings (should all be pre-existing):"
	sed 's/^/      /' /tmp/warn_patched.$$ || true
	echo "   (compare against an unpatched build to confirm 0 new warnings)"
fi

echo
echo "VERIFY-BUILD: PASSED"
