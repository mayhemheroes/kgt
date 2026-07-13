/*
 * mayhem/fuzz_kgt.c — in-process libFuzzer harness for kgt.
 *
 * WHY a harness (not the raw CLI): kgt is a stdin batch converter. Run as a raw ASan CLI
 * binary under Mayhem it executes but yields 0 coverage edges (ASan's shadow map defeats
 * Mayhem's QEMU-mode coverage; ~22 exec/s). This harness drives the SAME parser entry
 * points (io[].in) in-process with SanitizerCoverage instrumentation → fast, real edges.
 *
 * It exercises every parser kgt exposes: the first input byte selects one of the input
 * languages (bnf/wsn/abnf/iso-ebnf/rbnf); the rest is the grammar text. On a clean parse
 * it also runs a couple of output backends over the resulting AST, covering the render
 * paths too. The parse path is byte-for-byte the one main() takes (kgt_fgetc-style
 * callback over the input). kgt leaks by design (allocate-and-exit) — detect_leaks=0 is
 * baked into the binary, so we intentionally do not free the AST here.
 */
#include <stddef.h>
#include <stdint.h>
#include <setjmp.h>

#include "parsing_error.h"

struct ast_rule;

/* input parsers (io[].in): fgetc-style callback + opaque + error queue */
struct ast_rule *bnf_input(int (*f)(void *), void *, parsing_error_queue *);
struct ast_rule *wsn_input(int (*f)(void *), void *, parsing_error_queue *);
struct ast_rule *abnf_input(int (*f)(void *), void *, parsing_error_queue *);
struct ast_rule *iso_ebnf_input(int (*f)(void *), void *, parsing_error_queue *);
struct ast_rule *rbnf_input(int (*f)(void *), void *, parsing_error_queue *);

/* a couple of output backends to cover the render paths on a clean parse */
int bnf_output(const struct ast_rule *);
int wsn_output(const struct ast_rule *);
int rrtext_output(const struct ast_rule *);

/* kgt globals (defined in main.c, which we do NOT link — provide them here) */
int debug = 0;
int prettify = 1;
int allow_undefined = 1;
const char *css_file = NULL;

/*
 * kgt's parsers (and xalloc) call exit() directly on a syntax/OOM error instead of returning —
 * fine for the CLI, but in-process that would abort the whole fuzzer. Intercept exit() via the
 * linker (-Wl,--wrap=exit): while a parse is in flight, longjmp back and abandon the input;
 * otherwise (e.g. libFuzzer's own final exit) defer to the real exit.
 */
static jmp_buf g_jb;
static volatile int g_active = 0;

void __real_exit(int code);
void __wrap_exit(int code);

void
__wrap_exit(int code)
{
	if (g_active) {
		g_active = 0;
		longjmp(g_jb, 1);
	}
	__real_exit(code);
}

struct membuf {
	const uint8_t *p;
	size_t len;
	size_t pos;
};

static int
buf_fgetc(void *opaque)
{
	struct membuf *m = opaque;
	if (m->pos >= m->len) {
		return -1; /* EOF */
	}
	return (int) m->p[m->pos++];
}

int
LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	struct ast_rule *(*in)(int (*)(void *), void *, parsing_error_queue *);
	struct ast_rule *g;
	parsing_error_queue errors = NULL;
	struct membuf m;
	uint8_t sel;

	if (size == 0) {
		return 0;
	}

	sel = data[0] % 5u;
	data++; size--;

	switch (sel) {
	case 0:  in = bnf_input;      break;
	case 1:  in = wsn_input;      break;
	case 2:  in = abnf_input;     break;
	case 3:  in = iso_ebnf_input; break;
	default: in = rbnf_input;     break;
	}

	m.p = data; m.len = size; m.pos = 0;

	/* a parse-error/OOM exit() inside the parser longjmps back here (see __wrap_exit) */
	if (setjmp(g_jb)) {
		g_active = 0;
		return 0;
	}
	g_active = 1;

	g = in(buf_fgetc, &m, &errors);

	/* drain the error queue exactly like main() does */
	while (errors) {
		parsing_error e;
		parsing_error_queue_pop(&errors, &e);
	}

	/* on a clean parse, exercise the render backends too */
	if (g != NULL) {
		bnf_output(g);
		wsn_output(g);
		rrtext_output(g);
	}

	g_active = 0;
	return 0;
}
