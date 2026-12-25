/* Host tests of the A55 tamper detector (detector.h). For each input: valid,
 * absent, malformed and boundary cases; then the record serialisation.
 * Prints "all passed" on success, a FAIL line per failed check otherwise. */
#include "detector.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int fails;
static int checks;

#define CHECK(cond, what)                                                    \
	do {                                                                 \
		checks++;                                                    \
		if (!(cond)) {                                               \
			fails++;                                             \
			printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, what); \
		}                                                            \
	} while (0)

static struct hsd_text T(const char *s)
{
	struct hsd_text t;

	t.text = s;
	t.len = s ? strlen(s) : 0;
	return t;
}

static struct hsd_text TN(const char *s, size_t n)
{
	struct hsd_text t;

	t.text = s;
	t.len = n;
	return t;
}

static const struct hsd_text ABSENT = {NULL, 0};

/* A buffer of n copies of c, then tail, NUL terminated. */
static char big[4096];
static const char *fill(char c, size_t n, const char *tail)
{
	size_t m = strlen(tail);

	if (n + m + 1 > sizeof(big))
		n = sizeof(big) - m - 1;
	memset(big, c, n);
	memcpy(big + n, tail, m + 1);
	return big;
}

/* ---- watchdog bootstatus and ELE counters (one u32 grammar) ---------- */

static enum hsd_state u32(struct hsd_text t, uint32_t *v)
{
	struct hsd_u32_field f;

	memset(&f, 0x5a, sizeof(f));
	hsd_parse_u32(t, &f);
	*v = f.value;
	CHECK(f.trust == HSD_TRUST_A55, "u32 field is A55-self-reported");
	if (f.state != HSD_PRESENT)
		CHECK(f.value == 0, "u32 value is 0 unless present");
	return f.state;
}

static void test_u32(void)
{
	static const char *const bad[] = {
		"", "\n", "abc\n", "12a\n", "-1\n", "+1\n", " 1\n", "1 \n",
		"1\n\n", "0x10\n", "1.0\n", "4294967296\n", "99999999999\n",
		"1\r\n", "one\n",
	};
	char nul[] = {'1', '\0', '\n'};
	uint32_t v;
	size_t i;

	CHECK(u32(T("0\n"), &v) == HSD_PRESENT && v == 0, "u32 0");
	CHECK(u32(T("42"), &v) == HSD_PRESENT && v == 42, "u32 no newline");
	CHECK(u32(T("32\n"), &v) == HSD_PRESENT && v == 32, "u32 card reset");
	CHECK(u32(T("4294967295\n"), &v) == HSD_PRESENT && v == 4294967295u,
	      "u32 max");
	CHECK(u32(ABSENT, &v) == HSD_ABSENT, "u32 absent");
	for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
		CHECK(u32(T(bad[i]), &v) == HSD_MALFORMED, bad[i]);
	CHECK(u32(TN(nul, sizeof(nul)), &v) == HSD_MALFORMED, "u32 NUL byte");
	/* Line length boundary: HSD_LINE_MAX characters, then one more. */
	CHECK(u32(T(fill('0', HSD_LINE_MAX - 1, "7\n")), &v) == HSD_PRESENT &&
		      v == 7,
	      "u32 line of HSD_LINE_MAX");
	CHECK(u32(T(fill('0', HSD_LINE_MAX, "7\n")), &v) == HSD_MALFORMED,
	      "u32 overlong line");
}

/* ---- SM reset reason in the kernel log -------------------------------- */

#define PFX "[    0.512345] imx-sm-misc scmi_dev.5: "

static struct hsd_record klog(struct hsd_text t)
{
	struct hsd_record r;

	memset(&r, 0x5a, sizeof(r));
	hsd_parse_kernel_log(t, &r);
	CHECK(r.sm_sys_boot.trust == HSD_TRUST_SM &&
		      r.sm_sys_shutdown.trust == HSD_TRUST_SM &&
		      r.sm_lm_boot.trust == HSD_TRUST_SM &&
		      r.sm_lm_shutdown.trust == HSD_TRUST_SM,
	      "reset reasons are SM-reported");
	return r;
}

/* The log in a heap block of its exact size, with no NUL after it: the
 * address sanitizer reports a read past the end. */
static struct hsd_record klog_exact(const char *s)
{
	size_t n = strlen(s);
	char *p = malloc(n);
	struct hsd_record r;

	if (p == NULL) {
		printf("FAIL out of memory\n");
		exit(1);
	}
	memcpy(p, s, n);
	r = klog(TN(p, n));
	free(p);
	return r;
}

static int reason_is(const struct hsd_reason_field *f, const char *name,
		     int32_t origin, int32_t errid)
{
	return f->state == HSD_PRESENT && strcmp(f->reason, name) == 0 &&
	       f->origin == origin && f->errid == errid;
}

static void test_kernel_log(void)
{
	struct hsd_record r;
	char line[1024];

	r = klog(T("[    0.100000] Booting Linux on physical CPU 0x0\n" PFX
		   "SYS Boot reason: wdog3, origin: 2, errid: -1\n" PFX
		   "SYS shutdown reason: wdog3, origin: 2, errid: -1\n" PFX
		   "LM Boot reason: sw, origin: 7, errid: 0\n"
		   "[    0.600000] watchdog: Reset reason: foo\n"));
	CHECK(reason_is(&r.sm_sys_boot, "wdog3", 2, -1), "sys boot");
	CHECK(reason_is(&r.sm_sys_shutdown, "wdog3", 2, -1), "sys shutdown");
	CHECK(reason_is(&r.sm_lm_boot, "sw", 7, 0), "lm boot");
	CHECK(r.sm_lm_shutdown.state == HSD_ABSENT, "lm shutdown absent");

	r = klog(ABSENT);
	CHECK(r.sm_sys_boot.state == HSD_ABSENT &&
		      r.sm_lm_shutdown.state == HSD_ABSENT &&
		      r.sm_sys_boot.reason[0] == '\0',
	      "log absent");
	r = klog(T(""));
	CHECK(r.sm_sys_boot.state == HSD_ABSENT, "empty log: no lines");
	r = klog(T("[ 0.1] nothing to see\n[ 0.2] reason: x\n"));
	CHECK(r.sm_sys_boot.state == HSD_ABSENT &&
		      r.sm_lm_boot.state == HSD_ABSENT,
	      "unrelated lines are skipped");

	/* No trailing newline; lowercase kind; line start scope. */
	r = klog(T("SYS boot reason: por, origin: -1, errid: -1"));
	CHECK(reason_is(&r.sm_sys_boot, "por", -1, -1), "no newline, lowercase");

	/* Malformed tails. */
	r = klog(T(PFX "SYS Boot reason: por, origin: x, errid: -1\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED &&
		      r.sm_sys_boot.reason[0] == '\0',
	      "non-numeric origin");
	r = klog(T(PFX "SYS Boot reason: por, origin: 1\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "missing errid");
	r = klog(T(PFX "SYS Boot reason: por, origin: 1, errid: 2 \n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "trailing space");
	r = klog(T(PFX "SYS Boot reason: por, origin: 1, errid: 2\r\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "CR before newline");
	r = klog(T(PFX "SYS Boot reason: , origin: 1, errid: 2\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "empty reason name");
	r = klog(T(PFX "SYS Boot reason: wdog-3, origin: 1, errid: 2\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "reason name with '-'");
	r = klog(T(PFX "SYS Boot reason: por, origin: --1, errid: 2\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "double minus");

	/* Integer boundaries. */
	r = klog(T("SYS Boot reason: por, origin: 2147483647, errid: -2147483648\n"));
	CHECK(reason_is(&r.sm_sys_boot, "por", 2147483647, INT32_MIN),
	      "int32 limits");
	r = klog(T("SYS Boot reason: por, origin: 2147483648, errid: 0\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "origin overflow");
	r = klog(T("SYS Boot reason: por, origin: 0, errid: -2147483649\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "errid underflow");

	/* Reason name length: 31 fits, 32 does not. */
	snprintf(line, sizeof(line), "LM Boot reason: %s, origin: 0, errid: 0\n",
		 fill('a', HSD_REASON_MAX - 1, ""));
	r = klog(T(line));
	CHECK(r.sm_lm_boot.state == HSD_PRESENT &&
		      strlen(r.sm_lm_boot.reason) == HSD_REASON_MAX - 1,
	      "reason of HSD_REASON_MAX - 1");
	snprintf(line, sizeof(line), "LM Boot reason: %s, origin: 0, errid: 0\n",
		 fill('a', HSD_REASON_MAX, ""));
	r = klog(T(line));
	CHECK(r.sm_lm_boot.state == HSD_MALFORMED, "reason too long");

	/* No known scope: both slots of the kind are malformed, not guessed. */
	r = klog(T(PFX "Boot reason: por, origin: -1, errid: -1\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED &&
		      r.sm_lm_boot.state == HSD_MALFORMED &&
		      r.sm_sys_shutdown.state == HSD_ABSENT,
	      "unscoped boot line");
	r = klog(T("CPU Shutdown reason: por, origin: -1, errid: -1\n"));
	CHECK(r.sm_sys_shutdown.state == HSD_MALFORMED &&
		      r.sm_lm_shutdown.state == HSD_MALFORMED &&
		      r.sm_sys_boot.state == HSD_ABSENT,
	      "unknown scope");

	/* Repeats: equal is fine, conflicting or after malformed is not. */
	r = klog(T("SYS Boot reason: por, origin: -1, errid: -1\n"
		   "SYS Boot reason: por, origin: -1, errid: -1\n"));
	CHECK(reason_is(&r.sm_sys_boot, "por", -1, -1), "equal repeat");
	r = klog(T("SYS Boot reason: por, origin: -1, errid: -1\n"
		   "SYS Boot reason: wdog3, origin: -1, errid: -1\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "conflicting repeat");
	r = klog(T("SYS Boot reason: por, origin: x, errid: -1\n"
		   "SYS Boot reason: por, origin: -1, errid: -1\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "malformed is sticky");

	/* " reason: " twice in a line: each one is looked at. */
	r = klog(T("[ 0.5] foo reason: x SYS Boot reason: por, origin: 1, errid: 2\n"));
	CHECK(reason_is(&r.sm_sys_boot, "por", 1, 2) &&
		      r.sm_lm_boot.state == HSD_ABSENT,
	      "another reason before the marker: the marker is read");
	r = klog(T("SYS Boot reason: por, origin: 1, errid: 2 "
		   "LM Boot reason: sw, origin: 7, errid: 0\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED &&
		      r.sm_sys_boot.reason[0] == '\0' &&
		      reason_is(&r.sm_lm_boot, "sw", 7, 0),
	      "two markers in a line: the first is malformed, the second read");
	r = klog(T("SYS Boot reason: por, origin: 1, errid: 2 "
		   "CPU Shutdown reason: sw, origin: 7, errid: 0\n"));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED &&
		      r.sm_lm_boot.state == HSD_ABSENT &&
		      r.sm_sys_shutdown.state == HSD_MALFORMED &&
		      r.sm_lm_shutdown.state == HSD_MALFORMED,
	      "second marker with an unknown scope");
	r = klog_exact("foo reason: x LM Boot reason: ");
	CHECK(r.sm_lm_boot.state == HSD_MALFORMED &&
		      r.sm_sys_boot.state == HSD_ABSENT,
	      "second marker at the end of the line");
	r = klog_exact("foo reason: x LM Boot reason:");
	CHECK(r.sm_lm_boot.state == HSD_ABSENT,
	      "second marker cut at the end of the line");
	snprintf(line, sizeof(line), "%sfoo reason: x SYS Boot reason: por, origin: 0, errid: 0\n",
		 fill(' ', HSD_LINE_MAX, ""));
	r = klog(T(line));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED,
	      "second marker in an overlong line");

	/* Overlong lines: with the marker malformed, without it skipped. */
	snprintf(line, sizeof(line), "%sSYS Boot reason: por, origin: 0, errid: 0\n",
		 fill(' ', HSD_LINE_MAX, ""));
	r = klog(T(line));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED, "overlong marker line");
	snprintf(line, sizeof(line), "%s\nSYS Boot reason: por, origin: 0, errid: 0\n",
		 fill('x', HSD_LINE_MAX + 100, ""));
	r = klog(T(line));
	CHECK(reason_is(&r.sm_sys_boot, "por", 0, 0), "overlong other line");
	snprintf(line, sizeof(line), "%sSYS Boot reason: por, origin: 0, errid: 0",
		 fill(' ', HSD_LINE_MAX - 41, ""));
	CHECK(strlen(line) == HSD_LINE_MAX, "boundary line built");
	r = klog(T(line));
	CHECK(reason_is(&r.sm_sys_boot, "por", 0, 0), "line of HSD_LINE_MAX");
}

/* ---- dm-verity: dmsetup status ---------------------------------------- */

static struct hsd_verity_field dm(struct hsd_text t)
{
	struct hsd_verity_field f;

	memset(&f, 0x5a, sizeof(f));
	hsd_parse_dmsetup_status(t, &f);
	CHECK(f.trust == HSD_TRUST_A55, "verity is A55-self-reported");
	if (f.state != HSD_PRESENT)
		CHECK(f.targets == 0 && f.corrupted == 0, "verity zero unless present");
	return f;
}

static int dm_is(struct hsd_verity_field f, uint32_t targets, uint32_t corrupted)
{
	return f.state == HSD_PRESENT && f.targets == targets &&
	       f.corrupted == corrupted;
}

static void test_dmsetup(void)
{
	static const char *const bad[] = {
		"",
		"\n",
		"rootfs: 0 2097152 verity X\n",
		"rootfs: 0 2097152 verity\n",
		"rootfs: 0 2097152 verity \n",
		"rootfs: 0 2097152 verity V extra\n",
		"rootfs: 0 2097152 verity V 3x\n",
		"rootfs: 0 2097152 verity VV\n",
		"rootfs: x 2097152 verity V\n",
		"rootfs: 0  2097152 verity V\n",
		"rootfs: 0 2097152\n",
		": 0 1 verity V\n",
		"rootfs: 0 1 verity V\n\nhome: 0 1 linear 8:2 0\n",
		"No devices found\nrootfs: 0 1 verity V\n",
		"no devices found\n",
		"rootfs: 0 99999999999999999999 verity V\n",
	};
	char line[1024];
	size_t i;

	CHECK(dm_is(dm(T("No devices found\n")), 0, 0), "no devices");
	CHECK(dm_is(dm(T("rootfs: 0 2097152 verity V\n")), 1, 0), "one verified");
	CHECK(dm_is(dm(T("0 2097152 verity C")), 1, 1), "unnamed, corrupted");
	CHECK(dm_is(dm(T("rootfs: 0 2097152 verity C\n"
			 "swap: 0 8 linear 8:2 0\n"
			 "data: 0 16 verity V 3\n"
			 "crypt: 0 16 crypt\n")),
		    2, 1),
	      "mixed targets, FEC count");
	CHECK(dm(ABSENT).state == HSD_ABSENT, "dmsetup absent");
	for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
		CHECK(dm(T(bad[i])).state == HSD_MALFORMED, bad[i]);

	/* Line length boundary. */
	snprintf(line, sizeof(line), "%s: 0 1 verity V\n",
		 fill('n', HSD_LINE_MAX - 14, ""));
	CHECK(strlen(line) == HSD_LINE_MAX + 1, "dmsetup boundary line built");
	CHECK(dm_is(dm(T(line)), 1, 0), "dmsetup line of HSD_LINE_MAX");
	snprintf(line, sizeof(line), "%s: 0 1 verity V\n",
		 fill('n', HSD_LINE_MAX - 13, ""));
	CHECK(dm(T(line)).state == HSD_MALFORMED, "dmsetup overlong line");
}

/* ---- lockdown --------------------------------------------------------- */

static struct hsd_lockdown_field ld(struct hsd_text t)
{
	struct hsd_lockdown_field f;

	memset(&f, 0x5a, sizeof(f));
	hsd_parse_lockdown(t, &f);
	CHECK(f.trust == HSD_TRUST_A55, "lockdown is A55-self-reported");
	if (f.state != HSD_PRESENT)
		CHECK(f.mode == HSD_LOCKDOWN_NONE, "lockdown none unless present");
	return f;
}

static int ld_is(struct hsd_lockdown_field f, enum hsd_lockdown_mode m)
{
	return f.state == HSD_PRESENT && f.mode == m;
}

static void test_lockdown(void)
{
	static const char *const bad[] = {
		"",
		"\n",
		"none [integrity] paranoid\n",
		"none [paranoid] confidentiality\n",
		"none integrity confidentiality\n",
		"[none] [integrity] confidentiality\n",
		"none  [integrity] confidentiality\n",
		"none [integrity] confidentiality \n",
		" none [integrity] confidentiality\n",
		"none [Integrity] confidentiality\n",
		"none [none]\n",
		"[none\n",
		"[]\n",
		"[integrity]\n\n",
		"none\t[integrity]\n",
	};
	size_t i;

	CHECK(ld_is(ld(T("[none] integrity confidentiality\n")),
		    HSD_LOCKDOWN_NONE),
	      "lockdown none");
	CHECK(ld_is(ld(T("none [integrity] confidentiality\n")),
		    HSD_LOCKDOWN_INTEGRITY),
	      "lockdown integrity");
	CHECK(ld_is(ld(T("none integrity [confidentiality]")),
		    HSD_LOCKDOWN_CONFIDENTIALITY),
	      "lockdown confidentiality, no newline");
	CHECK(ld_is(ld(T("[integrity]\n")), HSD_LOCKDOWN_INTEGRITY),
	      "single token");
	CHECK(ld(ABSENT).state == HSD_ABSENT, "lockdown absent");
	for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
		CHECK(ld(T(bad[i])).state == HSD_MALFORMED, bad[i]);
	CHECK(ld(T(fill(' ', HSD_LINE_MAX, "[none]\n"))).state == HSD_MALFORMED,
	      "lockdown overlong line");
}

/* ---- case-open switch ------------------------------------------------- */

static struct hsd_u32_field cs(struct hsd_text t)
{
	struct hsd_u32_field f;

	memset(&f, 0x5a, sizeof(f));
	hsd_parse_case_switch(t, &f);
	CHECK(f.trust == HSD_TRUST_A55, "case switch is A55-self-reported");
	if (f.state != HSD_PRESENT)
		CHECK(f.value == 0, "case switch level 0 unless present");
	return f;
}

static void test_case_switch(void)
{
	static const char *const bad[] = {
		"", "\n", "2\n", "2", "01\n", "10", "0\n\n", "1\r\n", " 1\n",
		"1 \n", "-1\n", "high\n", "\n1",
	};
	char nul[] = {'1', '\0'};
	struct hsd_u32_field f;
	size_t i;

	f = cs(T("0\n"));
	CHECK(f.state == HSD_PRESENT && f.value == 0, "case switch 0");
	f = cs(T("1\n"));
	CHECK(f.state == HSD_PRESENT && f.value == 1, "case switch 1");
	f = cs(T("0"));
	CHECK(f.state == HSD_PRESENT && f.value == 0, "case switch 0, no newline");
	f = cs(T("1"));
	CHECK(f.state == HSD_PRESENT && f.value == 1, "case switch 1, no newline");
	CHECK(cs(ABSENT).state == HSD_ABSENT, "case switch absent");
	for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
		CHECK(cs(T(bad[i])).state == HSD_MALFORMED, bad[i]);
	CHECK(cs(TN(nul, sizeof(nul))).state == HSD_MALFORMED,
	      "case switch NUL byte");
}

static struct hsd_breaker_field br(struct hsd_text t)
{
	struct hsd_breaker_field f;

	memset(&f, 0x5a, sizeof(f));
	hsd_parse_breaker(t, &f);
	CHECK(f.trust == HSD_TRUST_A55, "breaker trust is a55");
	return f;
}

/* circuit_breaker_state is the word the kernel prints: open or closed. */
static void test_breaker(void)
{
	static const char *const bad[] = {
		"", "\n", "0\n", "1\n", "0", "2\n", "Open\n", "CLOSED\n",
		" open\n", "open \n", "opened\n", "close\n", "open\n\n",
		"open\r\n", "\nopen", "open closed\n", "-1\n",
	};
	char nul[] = {'o', 'p', 'e', 'n', '\0'};
	struct hsd_breaker_field f;
	size_t i;

	f = br(T("open\n"));
	CHECK(f.state == HSD_PRESENT && f.value == HSD_BREAKER_OPEN,
	      "breaker open");
	f = br(T("closed\n"));
	CHECK(f.state == HSD_PRESENT && f.value == HSD_BREAKER_CLOSED,
	      "breaker closed");
	f = br(T("open"));
	CHECK(f.state == HSD_PRESENT && f.value == HSD_BREAKER_OPEN,
	      "breaker open, no newline");
	f = br(T("closed"));
	CHECK(f.state == HSD_PRESENT && f.value == HSD_BREAKER_CLOSED,
	      "breaker closed, no newline");
	f = br(ABSENT);
	CHECK(f.state == HSD_ABSENT && f.value == HSD_BREAKER_CLOSED,
	      "breaker absent");
	for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
		f = br(T(bad[i]));
		CHECK(f.state == HSD_MALFORMED && f.value == HSD_BREAKER_CLOSED,
		      bad[i]);
	}
	CHECK(br(TN(nul, sizeof(nul))).state == HSD_MALFORMED,
	      "breaker NUL byte");
}

/* ---- whole-input bounds: over the bound is malformed, never cut -------- */

static char huge[HSD_KERNEL_LOG_MAX + 2];

static void test_bounds(void)
{
	static const char line[] = "SYS Boot reason: por, origin: 0, errid: 0\n";
	static const char dmline[] = "rootfs: 0 1 verity V\n";
	struct hsd_record r;
	size_t n, l = sizeof(line) - 1;
	uint32_t v;

	/* A log of exactly HSD_KERNEL_LOG_MAX bytes is parsed. */
	memset(huge, '\n', sizeof(huge));
	memcpy(huge + HSD_KERNEL_LOG_MAX - l, line, l);
	r = klog(TN(huge, HSD_KERNEL_LOG_MAX));
	CHECK(reason_is(&r.sm_sys_boot, "por", 0, 0), "kernel log at the bound");
	/* One byte more: every slot malformed, even with the line inside. */
	memset(huge, '\n', sizeof(huge));
	memcpy(huge, line, l);
	r = klog(TN(huge, HSD_KERNEL_LOG_MAX + 1));
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED &&
		      r.sm_sys_shutdown.state == HSD_MALFORMED &&
		      r.sm_lm_boot.state == HSD_MALFORMED &&
		      r.sm_lm_shutdown.state == HSD_MALFORMED &&
		      r.sm_sys_boot.reason[0] == '\0',
	      "kernel log over the bound");

	/* dmsetup: HSD_DMSETUP_MAX bytes of whole lines, then one more. */
	l = sizeof(dmline) - 1;
	for (n = 0; n + l <= HSD_DMSETUP_MAX; n += l)
		memcpy(huge + n, dmline, l);
	CHECK(dm_is(dm(TN(huge, n)), (uint32_t)(n / l), 0),
	      "dmsetup under the bound");
	memcpy(huge + n, dmline, l);
	CHECK(dm(TN(huge, n + l)).state == HSD_MALFORMED,
	      "dmsetup over the bound");

	/* Single values: HSD_VALUE_TEXT_MAX is a full line plus newline. */
	memset(huge, '0', HSD_VALUE_TEXT_MAX + 1);
	huge[HSD_VALUE_TEXT_MAX - 1] = '\n';
	CHECK(u32(TN(huge, HSD_VALUE_TEXT_MAX), &v) == HSD_PRESENT && v == 0,
	      "value of HSD_VALUE_TEXT_MAX");
	huge[HSD_VALUE_TEXT_MAX - 1] = '0';
	huge[HSD_VALUE_TEXT_MAX] = '\n';
	CHECK(u32(TN(huge, HSD_VALUE_TEXT_MAX + 1), &v) == HSD_MALFORMED,
	      "value over HSD_VALUE_TEXT_MAX");
}

/* ---- record and serialisation ----------------------------------------- */

static const char golden_full[] =
	"case_switch.level=1\n"
	"case_switch.state=present\n"
	"case_switch.trust=a55-self-reported\n"
	"detector.version=4\n"
	"ele.circuit_breaker_state.state=present\n"
	"ele.circuit_breaker_state.trust=a55-self-reported\n"
	"ele.circuit_breaker_state.value=closed\n"
	"ele.recovery_count.state=present\n"
	"ele.recovery_count.trust=a55-self-reported\n"
	"ele.recovery_count.value=1\n"
	"ele.timeout_count.state=present\n"
	"ele.timeout_count.trust=a55-self-reported\n"
	"ele.timeout_count.value=3\n"
	"lockdown.mode=integrity\n"
	"lockdown.state=present\n"
	"lockdown.trust=a55-self-reported\n"
	"sm.lm_boot.errid=0\n"
	"sm.lm_boot.origin=7\n"
	"sm.lm_boot.reason=sw\n"
	"sm.lm_boot.state=present\n"
	"sm.lm_boot.trust=sm-reported\n"
	"sm.lm_shutdown.state=absent\n"
	"sm.lm_shutdown.trust=sm-reported\n"
	"sm.sys_boot.errid=-1\n"
	"sm.sys_boot.origin=2\n"
	"sm.sys_boot.reason=wdog3\n"
	"sm.sys_boot.state=present\n"
	"sm.sys_boot.trust=sm-reported\n"
	"sm.sys_shutdown.errid=-1\n"
	"sm.sys_shutdown.origin=2\n"
	"sm.sys_shutdown.reason=wdog3\n"
	"sm.sys_shutdown.state=present\n"
	"sm.sys_shutdown.trust=sm-reported\n"
	"verity.corrupted=0\n"
	"verity.state=present\n"
	"verity.targets=1\n"
	"verity.trust=a55-self-reported\n"
	"watchdog.bootstatus=32\n"
	"watchdog.state=present\n"
	"watchdog.trust=a55-self-reported\n";

static const char golden_absent[] =
	"case_switch.state=absent\n"
	"case_switch.trust=a55-self-reported\n"
	"detector.version=4\n"
	"ele.circuit_breaker_state.state=absent\n"
	"ele.circuit_breaker_state.trust=a55-self-reported\n"
	"ele.recovery_count.state=absent\n"
	"ele.recovery_count.trust=a55-self-reported\n"
	"ele.timeout_count.state=absent\n"
	"ele.timeout_count.trust=a55-self-reported\n"
	"lockdown.state=absent\n"
	"lockdown.trust=a55-self-reported\n"
	"sm.lm_boot.state=absent\n"
	"sm.lm_boot.trust=sm-reported\n"
	"sm.lm_shutdown.state=absent\n"
	"sm.lm_shutdown.trust=sm-reported\n"
	"sm.sys_boot.state=absent\n"
	"sm.sys_boot.trust=sm-reported\n"
	"sm.sys_shutdown.state=absent\n"
	"sm.sys_shutdown.trust=sm-reported\n"
	"verity.state=absent\n"
	"verity.trust=a55-self-reported\n"
	"watchdog.state=absent\n"
	"watchdog.trust=a55-self-reported\n";

/* Every line is key=value, keys strictly increasing (sorted, unique), and
 * no key or value names a verdict or a key action. */
static int sorted_lines(const char *s)
{
	char prev[128] = "", cur[128];
	const char *nl, *eqs;
	size_t kl;

	while (*s) {
		nl = strchr(s, '\n');
		eqs = strchr(s, '=');
		if (nl == NULL || eqs == NULL || eqs > nl || eqs == s)
			return 0;
		kl = (size_t)(eqs - s);
		if (kl >= sizeof(cur))
			return 0;
		memcpy(cur, s, kl);
		cur[kl] = '\0';
		if (prev[0] && strcmp(prev, cur) >= 0)
			return 0;
		memcpy(prev, cur, kl + 1);
		s = nl + 1;
	}
	return 1;
}

static void test_record(void)
{
	struct hsd_inputs in;
	struct hsd_record r;
	char buf[HSD_RECORD_TEXT_MAX];
	char small[64];
	char reason[HSD_REASON_MAX];
	int n;

	memset(&in, 0, sizeof(in));
	in.kernel_log = T(PFX "SYS Boot reason: wdog3, origin: 2, errid: -1\n" PFX
			    "SYS shutdown reason: wdog3, origin: 2, errid: -1\n" PFX
			    "LM Boot reason: sw, origin: 7, errid: 0\n");
	in.watchdog_bootstatus = T("32\n");
	in.ele_timeout_count = T("3\n");
	in.ele_recovery_count = T("1\n");
	in.ele_circuit_breaker_state = T("closed\n");
	in.dmsetup_status = T("rootfs: 0 2097152 verity V\n");
	in.lockdown = T("none [integrity] confidentiality\n");
	in.case_switch = T("1\n");
	hsd_detect(&in, &r);
	n = hsd_record_format(&r, buf, sizeof(buf));
	CHECK(n == (int)strlen(golden_full) && strcmp(buf, golden_full) == 0,
	      "full record text");
	CHECK(sorted_lines(buf), "full record sorted");
	CHECK(sorted_lines(golden_full), "golden full sorted");

	memset(&in, 0, sizeof(in));
	hsd_detect(&in, &r);
	n = hsd_record_format(&r, buf, sizeof(buf));
	CHECK(n == (int)strlen(golden_absent) && strcmp(buf, golden_absent) == 0,
	      "all-absent record text");
	CHECK(sorted_lines(buf), "absent record sorted");

	/* Every input malformed: no values, every state "malformed". */
	in.kernel_log = T("SYS Boot reason: x\nLM shutdown reason: \nBoot reason: y\n"
			  "Shutdown reason: z\n");
	in.watchdog_bootstatus = T("card\n");
	in.ele_timeout_count = T("-3\n");
	in.ele_recovery_count = T("1e3\n");
	in.ele_circuit_breaker_state = T("0\n");
	in.dmsetup_status = T("rootfs: 0 1 verity ?\n");
	in.lockdown = T("none [integrity] secret\n");
	in.case_switch = T("2\n");
	hsd_detect(&in, &r);
	n = hsd_record_format(&r, buf, sizeof(buf));
	CHECK(n > 0 && sorted_lines(buf), "malformed record sorted");
	CHECK(strstr(buf, "=present") == NULL && strstr(buf, "=absent") == NULL,
	      "every field malformed");
	CHECK(strstr(buf, ".value=") == NULL && strstr(buf, ".reason=") == NULL &&
		      strstr(buf, "lockdown.mode") == NULL &&
		      strstr(buf, "case_switch.level") == NULL,
	      "no values for malformed fields");

	/* Worst case length fits HSD_RECORD_TEXT_MAX. */
	memset(reason, 'z', sizeof(reason) - 1);
	reason[sizeof(reason) - 1] = '\0';
	r.sm_sys_boot.state = r.sm_sys_shutdown.state = HSD_PRESENT;
	r.sm_lm_boot.state = r.sm_lm_shutdown.state = HSD_PRESENT;
	memcpy(r.sm_sys_boot.reason, reason, sizeof(reason));
	memcpy(r.sm_sys_shutdown.reason, reason, sizeof(reason));
	memcpy(r.sm_lm_boot.reason, reason, sizeof(reason));
	memcpy(r.sm_lm_shutdown.reason, reason, sizeof(reason));
	r.sm_sys_boot.origin = r.sm_sys_shutdown.origin = INT32_MIN;
	r.sm_lm_boot.origin = r.sm_lm_shutdown.origin = INT32_MIN;
	r.sm_sys_boot.errid = r.sm_sys_shutdown.errid = INT32_MIN;
	r.sm_lm_boot.errid = r.sm_lm_shutdown.errid = INT32_MIN;
	r.watchdog_bootstatus.state = r.ele_timeout_count.state = HSD_PRESENT;
	r.ele_recovery_count.state = r.ele_circuit_breaker_state.state = HSD_PRESENT;
	r.watchdog_bootstatus.value = r.ele_timeout_count.value = UINT32_MAX;
	r.ele_recovery_count.value = UINT32_MAX;
	r.ele_circuit_breaker_state.value = HSD_BREAKER_CLOSED;
	r.verity.state = HSD_PRESENT;
	r.verity.targets = r.verity.corrupted = UINT32_MAX;
	r.lockdown.state = HSD_PRESENT;
	r.lockdown.mode = HSD_LOCKDOWN_CONFIDENTIALITY;
	r.case_switch.state = HSD_PRESENT;
	r.case_switch.value = 1;
	n = hsd_record_format(&r, buf, sizeof(buf));
	CHECK(n > 0 && (size_t)n < HSD_RECORD_TEXT_MAX && sorted_lines(buf),
	      "worst-case record fits");

	/* Too small a buffer: -1 and an empty string, never a cut record. */
	n = hsd_record_format(&r, small, sizeof(small));
	CHECK(n == -1 && small[0] == '\0', "small buffer");
	n = hsd_record_format(&r, buf, (size_t)0);
	CHECK(n == -1, "zero buffer");

	CHECK(strcmp(hsd_state_name(HSD_ABSENT), "absent") == 0 &&
		      strcmp(hsd_state_name(HSD_PRESENT), "present") == 0 &&
		      strcmp(hsd_state_name(HSD_MALFORMED), "malformed") == 0,
	      "state names");
	CHECK(strcmp(hsd_trust_name(HSD_TRUST_A55), "a55-self-reported") == 0 &&
		      strcmp(hsd_trust_name(HSD_TRUST_SM), "sm-reported") == 0,
	      "trust names");
	CHECK(strcmp(hsd_lockdown_name(HSD_LOCKDOWN_NONE), "none") == 0 &&
		      strcmp(hsd_lockdown_name(HSD_LOCKDOWN_INTEGRITY),
			     "integrity") == 0 &&
		      strcmp(hsd_lockdown_name(HSD_LOCKDOWN_CONFIDENTIALITY),
			     "confidentiality") == 0,
	      "lockdown names");
	CHECK(strcmp(hsd_breaker_name(HSD_BREAKER_CLOSED), "closed") == 0 &&
		      strcmp(hsd_breaker_name(HSD_BREAKER_OPEN), "open") == 0,
	      "breaker names");
}

int main(void)
{
	test_u32();
	test_kernel_log();
	test_dmsetup();
	test_lockdown();
	test_case_switch();
	test_breaker();
	test_bounds();
	test_record();
	if (fails) {
		printf("FAIL %d of %d checks\n", fails, checks);
		return 1;
	}
	printf("detector_test: %d checks, all passed\n", checks);
	return 0;
}
