# pvm-no-fsgsbase

Make the **PVM** (Pagetable-based Virtual Machine) hypervisor — the KVM x86
software vendor proposed in
[KVM: x86/PVM: Introduce a new hypervisor](https://lwn.net/Articles/963718/)
— run on hosts **without** the x86 `FSGSBASE` feature (and on hosts booted with
`nofsgsbase`).

This repository contains a single self-contained kernel patch plus the tooling
used to verify it.

## The problem

PVM's host-side *switcher* (`arch/x86/entry/entry_64_switcher.S`) performs
*direct switching* between the guest's user mode (`umod`) and supervisor mode
(`smod`) without a full VM exit. To move the guest GS base across that
transition it uses the `RDGSBASE`/`WRGSBASE` instructions, which require
`X86_FEATURE_FSGSBASE`. Accordingly, `pvm_init()` hard-refuses to load when the
feature is absent:

```c
if (!boot_cpu_has(X86_FEATURE_FSGSBASE)) {
        pr_warn("FSGSBASE is required per PVM specification.\n");
        return -EOPNOTSUPP;
}
```

So PVM cannot be used on CPUs that lack FSGSBASE, nor on otherwise-capable
hosts booted with `nofsgsbase`.

## The fix

The switcher runs in **host ring 0**, where the active GS base can be
read/written with `SWAPGS` + `MSR_KERNEL_GS_BASE` instead of the FSGSBASE
instructions. Both direct-switch GS-base sequences are wrapped in an
`ALTERNATIVE` keyed on `X86_FEATURE_FSGSBASE`, mirroring the kernel's own
`paranoid_entry` idiom:

* **feature present** → the leading `jmp <fallback>` is patched to NOPs at boot,
  so the fast `RDGSBASE`/`WRGSBASE` path runs — **zero added overhead**;
* **feature absent** → the `jmp` stays and an MSR-based fallback runs.

Unlike `paranoid_entry`, the direct-switch paths deliberately pass the guest's
general-purpose registers straight through. `RD/WRMSR` clobber `RAX`/`RCX`/`RDX`,
and on these paths `RAX`/`RDX` carry live guest state (syscall number / 3rd
argument on entry; return value on exit), so the fallback saves and restores
`RAX`/`RDX` around the MSR accesses. `RCX` is already reloaded by the
surrounding code.

`hardware_cap_check()` is downgraded from a hard `-EOPNOTSUPP` to an
informational note.

Both fallback paths reproduce the **exact** architectural end state of the
FSGSBASE fast path: the active GS base and `MSR_KERNEL_GS_BASE` end identical,
and the guest GP registers are preserved.

Diffstat: `2 files changed, 78 insertions(+), 10 deletions(-)`.

## Layout

```
patches/0001-KVM-x86-PVM-support-hosts-without-FSGSBASE.patch   the change (git am-able)
tests/logic_test.c     state-machine model: fallback ≡ FSGSBASE fast path + GPR preservation
tests/syntax_test.S    assembles the new sequences standalone (no kernel tree needed)
tests/run-tests.sh     runs both tests
scripts/fetch-and-apply.sh   download virt-pvm/linux@pvm and apply the patch
scripts/verify-build.sh      configure + build the switcher object and run objtool
```

## Quick start

```sh
# 1. fast, local checks — need only gcc + binutils, no kernel tree
make test

# 2. fetch the PVM kernel tree and apply the patch
./scripts/fetch-and-apply.sh /path/to/workdir

# 3. build the modified switcher object and validate it with objtool
./scripts/verify-build.sh /path/to/workdir/linux-pvm
```

## Applying to a kernel tree

```sh
cd linux-pvm                 # a virt-pvm/linux @ pvm checkout
git am  /path/to/patches/0001-KVM-x86-PVM-support-hosts-without-FSGSBASE.patch
# or, without git:
patch -p1 < /path/to/patches/0001-KVM-x86-PVM-support-hosts-without-FSGSBASE.patch
```

## Verification performed

* **Assembles** in a real kernel build (`gcc -Werror -D__ASSEMBLY__`).
* **objtool** per-object and at the `vmlinux.o` link stage (`--ibt` + noinstr
  validation): **zero new warnings** vs. the pristine tree (confirmed by a
  patched-vs-pristine diff).
* **`.altinstructions`** decode: exactly two entries gated on
  `X86_FEATURE_FSGSBASE` (`cpuid=0x120`), each a 2-byte `jmp` replaced by NOPs
  when the feature is present.
* **Logic**: a 3,000,000-iteration state-machine simulation shows the fallback
  is bit-identical to the FSGSBASE fast path and preserves the guest `RAX`/`RDX`;
  a negative control (fallback without the register saves) fails the same test.
* A full `bzImage` links with `CONFIG_KVM_PVM=y`.

**Not** done here: booting the result on real non-FSGSBASE hardware (or a
`nofsgsbase` boot) under an actual PVM/KVM guest. Everything short of that live
boot is verified.

## Base

The patch applies to the PVM development tree:
<https://github.com/virt-pvm/linux> branch `pvm` (Linux 6.7.0 base).

## License

GPL-2.0, matching the Linux kernel. See [LICENSE](LICENSE).
# pagetable-vm-linux-kernel
