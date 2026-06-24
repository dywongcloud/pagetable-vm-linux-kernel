// SPDX-License-Identifier: GPL-2.0
/*
 * logic_test.c - prove the no-FSGSBASE switcher fallback is equivalent to the
 * FSGSBASE fast path.
 *
 * The PVM switcher's two direct-switch GS-base sequences are modelled here as
 * operations on the architectural pair (active GS base, MSR_KERNEL_GS_BASE)
 * plus the live guest registers RAX/RDX.  Each C routine below is a
 * line-by-line translation of the corresponding assembly.
 *
 * For both switch directions (umod->smod, smod->umod) we check, over millions
 * of randomized inputs (including non-canonical addresses), that:
 *
 *   1. the MSR fallback leaves (active, kmsr, saved_user_gsbase) identical to
 *      the FSGSBASE fast path;
 *   2. the fallback preserves the guest RAX/RDX (the saves/restores matter);
 *   3. the post-state matches the PVM design;
 *   4. a full umod->smod->umod round trip preserves the guest GS base and the
 *      guest registers.
 *
 * Build & run:  cc -O2 -o logic_test logic_test.c && ./logic_test
 */
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>

typedef uint64_t u64;
typedef uint32_t u32;

/* guest-visible machine subset + a tiny stack to model push/pop faithfully */
typedef struct {
	u64 active, kmsr, pvcs;       /* gsbase state + saved-user-gsbase slot */
	u64 rax, rcx, rdx, r11, rdi;  /* GP regs the sequences touch/carry */
	u64 stack[8];
	int sp;
} M;

static void push(M *m, u64 v) { m->stack[++m->sp] = v; }
static u64  pop(M *m)         { return m->stack[m->sp--]; }
static void swapgs(M *m)      { u64 t = m->active; m->active = m->kmsr; m->kmsr = t; }
/* sign-extend from bit 47 -- matches canonical_rcx (shl 16; sar 16) */
static u64  canon(u64 v)      { return (u64)(((int64_t)(v << 16)) >> 16); }

/* ===== SITE 1: umod->smod.  r11 = smod gsbase; rax/rdx live (nr/arg3) ===== */
static void s1_fast(M *m)
{
	swapgs(m);
	m->rcx = m->active;		/* rdgsbase %rcx */
	m->pvcs = m->rcx;		/* movq %rcx, PVCS_user_gsbase */
	m->active = m->r11;		/* wrgsbase %r11 */
}

static void s1_fallback(M *m)
{
	push(m, m->rax); push(m, m->rdx);		/* pushq %rax; pushq %rdx */
	{ u32 eax = (u32)m->kmsr, edx = (u32)(m->kmsr >> 32); /* movl $MSR,%ecx; rdmsr */
	  m->rax = eax; m->rdx = edx; }
	m->rdx <<= 32;					/* shlq $32, %rdx */
	m->rax |= m->rdx;				/* orq  %rdx, %rax */
	m->pvcs = m->rax;				/* movq %rax, PVCS_user_gsbase */
	m->rdx = m->r11;				/* movq %r11, %rdx */
	{ u32 eax = (u32)m->r11; m->rax = eax; }		/* movl %r11d, %eax */
	m->rdx >>= 32;					/* shrq $32, %rdx */
	{ u32 eax = (u32)m->rax, edx = (u32)m->rdx;	/* movl $MSR,%ecx; wrmsr */
	  m->kmsr = ((u64)edx << 32) | eax; }
	m->rdx = pop(m); m->rax = pop(m);		/* popq %rdx; popq %rax */
	swapgs(m);					/* swapgs */
}

/* ===== SITE 2: smod->umod.  pvcs = saved user gsbase; rax/rdx live (retval) ===== */
static void s2_fast(M *m)
{
	swapgs(m);
	m->rcx = canon(m->pvcs);	/* movq PVCS_user_gsbase,%rcx; canonical_rcx */
	m->active = m->rcx;		/* wrgsbase %rcx */
}

static void s2_fallback(M *m)
{
	push(m, m->rax); push(m, m->rdx);
	m->rcx = canon(m->pvcs);			/* movq pvcs,%rcx; canonical_rcx */
	m->rdx = m->rcx;				/* movq %rcx, %rdx */
	{ u32 eax = (u32)m->rcx; m->rax = eax; }		/* movl %ecx, %eax */
	m->rdx >>= 32;					/* shrq $32, %rdx */
	{ u32 eax = (u32)m->rax, edx = (u32)m->rdx;	/* movl $MSR,%ecx; wrmsr */
	  m->kmsr = ((u64)edx << 32) | eax; }
	m->rdx = pop(m); m->rax = pop(m);
	swapgs(m);
}

static unsigned long seed = 0x9e3779b97f4a7c15UL;
static u64 rnd(void)
{
	/* xorshift64* - deterministic, no libc rand() state assumptions */
	seed ^= seed >> 12; seed ^= seed << 25; seed ^= seed >> 27;
	return seed * 0x2545F4914F6CDD1DUL;
}

#define CHK(c, msg) do { if (!(c)) { bad++; if (bad < 5) printf("FAIL: %s\n", msg); } } while (0)

int main(void)
{
	long N = 3000000, bad = 0;

	for (long i = 0; i < N; i++) {
		u64 H = rnd(), U = rnd(), S = rnd(), Sg = rnd(), A = rnd(), D = rnd();

		/* ---- SITE 1: fast vs fallback, identical inputs ---- */
		M f = {.active = H, .kmsr = U, .pvcs = 0xdead, .rax = A, .rdx = D, .r11 = S, .sp = -1};
		M g = f;
		s1_fast(&f); s1_fallback(&g);
		CHK(f.active == g.active && f.kmsr == g.kmsr && f.pvcs == g.pvcs, "S1 gsbase-state differs");
		CHK(f.rax == A && f.rdx == D, "S1 fast clobbered guest rax/rdx");
		CHK(g.rax == A && g.rdx == D, "S1 fallback clobbered guest rax/rdx");
		CHK(g.active == S && g.kmsr == H && g.pvcs == U, "S1 wrong post-state");
		CHK(g.sp == -1, "S1 stack imbalance");

		/* ---- SITE 2: fast vs fallback ---- */
		M p = {.active = H, .kmsr = Sg, .pvcs = U, .rax = A, .rdx = D, .sp = -1};
		M q = p;
		s2_fast(&p); s2_fallback(&q);
		CHK(p.active == q.active && p.kmsr == q.kmsr, "S2 gsbase-state differs");
		CHK(p.rax == A && p.rdx == D, "S2 fast clobbered guest rax/rdx");
		CHK(q.rax == A && q.rdx == D, "S2 fallback clobbered guest rax/rdx");
		CHK(q.active == canon(U) && q.kmsr == H, "S2 wrong post-state");
		CHK(q.sp == -1, "S2 stack imbalance");

		/* ---- FULL ROUND TRIP on the fallback impl ---- */
		u64 Uc = canon(U);
		M r = {.active = Uc, .kmsr = H, .pvcs = 0, .rax = A, .rdx = D, .sp = -1};
		swapgs(&r);		/* host SYSCALL entry */
		s1_fallback(&r);	/* -> smod */
		CHK(r.rax == A && r.rdx == D, "RT syscall nr/arg corrupted entering smod");
		swapgs(&r);		/* smod issues retu SYSCALL -> host entry */
		s2_fallback(&r);	/* -> umod */
		CHK(r.active == Uc && r.kmsr == H, "RT user gsbase/kmsr not restored");
		CHK(r.rax == A && r.rdx == D, "RT return value corrupted entering umod");
	}

	printf("iterations=%ld  failures=%ld\n", N, bad);
	printf(bad ? "OVERALL: FAIL\n" : "OVERALL: PASS\n");
	return bad ? 1 : 0;
}
