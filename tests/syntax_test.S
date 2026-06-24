/* SPDX-License-Identifier: GPL-2.0 */
/*
 * syntax_test.S - standalone assembler check for the new no-FSGSBASE switcher
 * sequences.  Stubs mirror the kernel definitions so the new instructions can
 * be assembled without a kernel tree:
 *
 *     cc -c syntax_test.S -o syntax_test.o
 *
 * The ALTERNATIVE stub emits the "oldinstr" (the no-FSGSBASE default path),
 * which is exactly what a host without the feature executes.
 */
#define MSR_KERNEL_GS_BASE   0xc0000102
#define __VIRTUAL_MASK_SHIFT 47
#define X86_FEATURE_FSGSBASE 121
#define PVCS_user_gsbase     16

.macro ALTERNATIVE oldinstr, newinstr, feature
	\oldinstr
.endm

.macro canonical_rcx
	shl	$(64 - (__VIRTUAL_MASK_SHIFT+1)), %rcx
	sar	$(64 - (__VIRTUAL_MASK_SHIFT+1)), %rcx
.endm

.text

/* ---- SITE 1: umod -> smod direct switch ---- */
.globl test_site1_umod_to_smod
test_site1_umod_to_smod:
	movq	$0, %r11			/* stand-in for TSS_extra(smod_gsbase) */
	ALTERNATIVE "jmp .L_ds_to_smod_no_fsgsbase", "", X86_FEATURE_FSGSBASE

	/* FSGSBASE fast path */
	swapgs
	rdgsbase %rcx
	movq	%rcx, PVCS_user_gsbase(%rdi)
	wrgsbase %r11
	jmp	.L_ds_to_smod_gsbase_done

.L_ds_to_smod_no_fsgsbase:
	pushq	%rax
	pushq	%rdx
	movl	$MSR_KERNEL_GS_BASE, %ecx
	rdmsr
	shlq	$32, %rdx
	orq	%rdx, %rax
	movq	%rax, PVCS_user_gsbase(%rdi)
	movq	%r11, %rdx
	movl	%r11d, %eax
	shrq	$32, %rdx
	movl	$MSR_KERNEL_GS_BASE, %ecx
	wrmsr
	popq	%rdx
	popq	%rax
	swapgs
.L_ds_to_smod_gsbase_done:
	ret

/* ---- SITE 2: smod -> umod direct switch ---- */
.globl test_site2_smod_to_umod
test_site2_smod_to_umod:
	ALTERNATIVE "jmp .L_ds_to_umod_no_fsgsbase", "", X86_FEATURE_FSGSBASE

	/* FSGSBASE fast path */
	swapgs
	movq	PVCS_user_gsbase(%rdi), %rcx
	canonical_rcx
	wrgsbase %rcx
	jmp	.L_ds_to_umod_gsbase_done

.L_ds_to_umod_no_fsgsbase:
	pushq	%rax
	pushq	%rdx
	movq	PVCS_user_gsbase(%rdi), %rcx
	canonical_rcx
	movq	%rcx, %rdx
	movl	%ecx, %eax
	shrq	$32, %rdx
	movl	$MSR_KERNEL_GS_BASE, %ecx
	wrmsr
	popq	%rdx
	popq	%rax
	swapgs
.L_ds_to_umod_gsbase_done:
	ret
