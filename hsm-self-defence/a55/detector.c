/* Cortex-A55 tamper detector, first slice: see detector.h and
 * docs/hsm-self-defence/a55-detector.md. ASCII only, no <ctype.h>, no
 * strtol, no allocation: nothing here depends on the locale. */
#include "detector.h"

#include <stdio.h>
#include <string.h>

/* ---- small ASCII helpers ---------------------------------------------- */

static int is_digit(char c) { return c >= '0' && c <= '9'; }

static int is_name_char(char c)
{
	return is_digit(c) || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
	       c == '_';
}

static char ascii_lower(char c)
{
	return (c >= 'A' && c <= 'Z') ? (char)(c - 'A' + 'a') : c;
}

/* s[0..n) equals the NUL-terminated lit, exactly. */
static int eq(const char *s, size_t n, const char *lit)
{
	return strlen(lit) == n && memcmp(s, lit, n) == 0;
}

/* s[0..n) equals lit, ASCII case-insensitive. */
static int eq_nocase(const char *s, size_t n, const char *lit)
{
	size_t i;

	if (strlen(lit) != n)
		return 0;
	for (i = 0; i < n; i++)
		if (ascii_lower(s[i]) != lit[i])
			return 0;
	return 1;
}

/* First occurrence of lit in s[0..n), or -1. */
static long find(const char *s, size_t n, const char *lit)
{
	size_t m = strlen(lit), i;

	if (m > n)
		return -1;
	for (i = 0; i + m <= n; i++)
		if (memcmp(s + i, lit, m) == 0)
			return (long)i;
	return -1;
}

/* Decimal digits at s[*pos..n) into *out, at most max. At least one digit. */
static int take_u64(const char *s, size_t n, size_t *pos, uint64_t max,
		    uint64_t *out)
{
	uint64_t v = 0;
	size_t i = *pos;

	if (i >= n || !is_digit(s[i]))
		return 0;
	for (; i < n && is_digit(s[i]); i++) {
		unsigned d = (unsigned)(s[i] - '0');

		if (v > (max - d) / 10u)
			return 0;
		v = v * 10u + d;
	}
	*pos = i;
	*out = v;
	return 1;
}

/* Optional '-', then decimal digits, within int32_t. */
static int take_i32(const char *s, size_t n, size_t *pos, int32_t *out)
{
	size_t i = *pos;
	int neg = 0;
	uint64_t v;

	if (i < n && s[i] == '-') {
		neg = 1;
		i++;
	}
	if (!take_u64(s, n, &i, neg ? 2147483648u : 2147483647u, &v))
		return 0;
	*out = neg ? (v == 2147483648u ? INT32_MIN : -(int32_t)v) : (int32_t)v;
	*pos = i;
	return 1;
}

/* s[*pos..) starts with lit: consume it. */
static int take_lit(const char *s, size_t n, size_t *pos, const char *lit)
{
	size_t m = strlen(lit);

	if (n - *pos < m || memcmp(s + *pos, lit, m) != 0)
		return 0;
	*pos += m;
	return 1;
}

/* Length of the line starting at s[i], without its '\n'. */
static size_t line_len(const char *s, size_t n, size_t i)
{
	size_t j = i;

	while (j < n && s[j] != '\n')
		j++;
	return j - i;
}

/* ---- single-value sysfs files ----------------------------------------- */

void hsd_parse_u32(struct hsd_text t, struct hsd_u32_field *out)
{
	size_t n = t.len, pos = 0;
	uint64_t v;

	out->trust = HSD_TRUST_A55;
	out->value = 0;
	if (t.text == NULL) {
		out->state = HSD_ABSENT;
		return;
	}
	out->state = HSD_MALFORMED;
	if (n > 0 && t.text[n - 1] == '\n')
		n--;
	if (n == 0 || n > HSD_LINE_MAX)
		return;
	if (!take_u64(t.text, n, &pos, UINT32_MAX, &v) || pos != n)
		return;
	out->state = HSD_PRESENT;
	out->value = (uint32_t)v;
}

/* ---- SM reset reason in the kernel log -------------------------------- */

static void reason_init(struct hsd_reason_field *f)
{
	memset(f, 0, sizeof(*f));
	f->state = HSD_ABSENT;
	f->trust = HSD_TRUST_SM;
}

static void reason_bad(struct hsd_reason_field *f)
{
	f->state = HSD_MALFORMED;
	f->reason[0] = '\0';
	f->origin = 0;
	f->errid = 0;
}

/* Merge one parsed line into its slot: malformed stays malformed, a repeat
 * must agree, a disagreeing repeat makes the slot malformed. */
static void reason_merge(struct hsd_reason_field *f,
			 const struct hsd_reason_field *v)
{
	if (f->state == HSD_MALFORMED)
		return;
	if (f->state == HSD_PRESENT) {
		if (strcmp(f->reason, v->reason) != 0 || f->origin != v->origin ||
		    f->errid != v->errid)
			reason_bad(f);
		return;
	}
	*f = *v;
}

/* "<name>, origin: <int>, errid: <int>" to the end of the line. */
static int reason_tail(const char *s, size_t n, struct hsd_reason_field *v)
{
	size_t pos = 0, k = 0;

	while (pos < n && is_name_char(s[pos])) {
		if (k + 1 >= HSD_REASON_MAX)
			return 0;
		v->reason[k++] = s[pos++];
	}
	v->reason[k] = '\0';
	if (k == 0)
		return 0;
	if (!take_lit(s, n, &pos, ", origin: ") ||
	    !take_i32(s, n, &pos, &v->origin) ||
	    !take_lit(s, n, &pos, ", errid: ") ||
	    !take_i32(s, n, &pos, &v->errid))
		return 0;
	return pos == n;
}

/* One " reason: ", at offset kend of a line of n bytes. It is ours only when the
 * word before it is boot or shutdown, in any ASCII case. */
static void reason_marker(const char *s, size_t n, size_t kend,
			  struct hsd_record *out)
{
	size_t kbeg = kend, send, sbeg;
	int shutdown;
	struct hsd_reason_field *slot = NULL, *other, v;

	while (kbeg > 0 && s[kbeg - 1] != ' ')
		kbeg--;
	if (eq_nocase(s + kbeg, kend - kbeg, "boot"))
		shutdown = 0;
	else if (eq_nocase(s + kbeg, kend - kbeg, "shutdown"))
		shutdown = 1;
	else
		return;

	/* Scope word before the kind: SYS or LM. */
	if (kbeg > 0) {
		send = kbeg - 1;
		sbeg = send;
		while (sbeg > 0 && s[sbeg - 1] != ' ')
			sbeg--;
		if (eq(s + sbeg, send - sbeg, "SYS"))
			slot = shutdown ? &out->sm_sys_shutdown : &out->sm_sys_boot;
		else if (eq(s + sbeg, send - sbeg, "LM"))
			slot = shutdown ? &out->sm_lm_shutdown : &out->sm_lm_boot;
	}
	if (slot == NULL) {
		/* A reset-reason line without a scope we know: both slots of
		 * its kind are malformed, never assigned by guess. */
		slot = shutdown ? &out->sm_sys_shutdown : &out->sm_sys_boot;
		other = shutdown ? &out->sm_lm_shutdown : &out->sm_lm_boot;
		reason_bad(slot);
		reason_bad(other);
		return;
	}
	if (n > HSD_LINE_MAX) {
		reason_bad(slot);
		return;
	}
	reason_init(&v);
	v.state = HSD_PRESENT;
	kend += strlen(" reason: ");
	if (!reason_tail(s + kend, n - kend, &v)) {
		reason_bad(slot);
		return;
	}
	reason_merge(slot, &v);
}

/* One kernel log line: every " reason: " in it, from left to right. */
static void kernel_log_line(const char *s, size_t n, struct hsd_record *out)
{
	size_t pos = 0;
	long r;

	while ((r = find(s + pos, n - pos, " reason: ")) >= 0) {
		pos += (size_t)r;
		reason_marker(s, n, pos, out);
		pos++;
	}
}

void hsd_parse_kernel_log(struct hsd_text t, struct hsd_record *out)
{
	size_t i = 0, l;

	reason_init(&out->sm_sys_boot);
	reason_init(&out->sm_sys_shutdown);
	reason_init(&out->sm_lm_boot);
	reason_init(&out->sm_lm_shutdown);
	if (t.text == NULL)
		return;
	if (t.len > HSD_KERNEL_LOG_MAX) {
		/* Over the bound: never parse a cut log (it may hide a line). */
		reason_bad(&out->sm_sys_boot);
		reason_bad(&out->sm_sys_shutdown);
		reason_bad(&out->sm_lm_boot);
		reason_bad(&out->sm_lm_shutdown);
		return;
	}
	while (i < t.len) {
		l = line_len(t.text, t.len, i);
		kernel_log_line(t.text + i, l, out);
		i += l + 1;
	}
}

/* ---- dm-verity: `dmsetup status` -------------------------------------- */

/* "[<name>: ]<start> <length> <type>[ <params>]". Returns 0 if malformed,
 * else 1, and adds a verity target to *f. */
static int dmsetup_line(const char *s, size_t n, struct hsd_verity_field *f)
{
	long c = find(s, n, ": ");
	size_t pos = 0, tbeg;
	uint64_t v;
	char st;

	if (c == 0)
		return 0;
	if (c > 0) {
		s += (size_t)c + 2;
		n -= (size_t)c + 2;
	}
	if (!take_u64(s, n, &pos, UINT64_MAX, &v) || !take_lit(s, n, &pos, " ") ||
	    !take_u64(s, n, &pos, UINT64_MAX, &v) || !take_lit(s, n, &pos, " "))
		return 0;
	tbeg = pos;
	while (pos < n && (is_name_char(s[pos]) || s[pos] == '-'))
		pos++;
	if (pos == tbeg || pos - tbeg > 31 || (pos < n && s[pos] != ' '))
		return 0;
	if (!eq(s + tbeg, pos - tbeg, "verity"))
		return 1; /* another target type: listed, not ours */
	if (!take_lit(s, n, &pos, " ") || pos >= n)
		return 0;
	st = s[pos++];
	if (st != 'V' && st != 'C')
		return 0;
	if (pos < n) { /* optional FEC corrected count */
		if (!take_lit(s, n, &pos, " ") ||
		    !take_u64(s, n, &pos, UINT64_MAX, &v) || pos != n)
			return 0;
	}
	if (f->targets == UINT32_MAX)
		return 0;
	f->targets++;
	if (st == 'C')
		f->corrupted++;
	return 1;
}

void hsd_parse_dmsetup_status(struct hsd_text t, struct hsd_verity_field *out)
{
	size_t i = 0, l, n = t.len, lines = 0;
	int nodev = 0;

	out->trust = HSD_TRUST_A55;
	out->targets = 0;
	out->corrupted = 0;
	if (t.text == NULL) {
		out->state = HSD_ABSENT;
		return;
	}
	out->state = HSD_MALFORMED;
	if (n > 0 && t.text[n - 1] == '\n')
		n--;
	if (n == 0 || t.len > HSD_DMSETUP_MAX)
		goto bad;
	while (i <= n) {
		l = line_len(t.text, n, i);
		lines++;
		if (l == 0 || l > HSD_LINE_MAX)
			goto bad;
		if (eq(t.text + i, l, "No devices found"))
			nodev = 1;
		else if (!dmsetup_line(t.text + i, l, out))
			goto bad;
		i += l + 1;
	}
	if (nodev && lines != 1)
		goto bad;
	out->state = HSD_PRESENT;
	return;
bad:
	out->targets = 0;
	out->corrupted = 0;
}

/* ---- lockdown --------------------------------------------------------- */

static const char *const lockdown_names[] = {"none", "integrity",
					     "confidentiality"};

void hsd_parse_lockdown(struct hsd_text t, struct hsd_lockdown_field *out)
{
	const char *s = t.text;
	size_t n = t.len, i = 0, j, k;
	unsigned seen = 0, current = 0, m;

	out->trust = HSD_TRUST_A55;
	out->mode = HSD_LOCKDOWN_NONE;
	if (s == NULL) {
		out->state = HSD_ABSENT;
		return;
	}
	out->state = HSD_MALFORMED;
	if (n > 0 && s[n - 1] == '\n')
		n--;
	if (n == 0 || n > HSD_LINE_MAX)
		return;
	while (i <= n) {
		const char *tok;
		size_t tl;
		int br;

		j = i;
		while (j < n && s[j] != ' ')
			j++;
		tok = s + i;
		tl = j - i;
		br = tl >= 2 && tok[0] == '[' && tok[tl - 1] == ']';
		if (br) {
			tok++;
			tl -= 2;
		}
		for (k = 0; k < 3; k++)
			if (eq(tok, tl, lockdown_names[k]))
				break;
		if (k == 3 || (seen & (1u << k)))
			return; /* unknown, empty or repeated token */
		seen |= 1u << k;
		if (br) {
			if (current)
				return; /* two selected modes */
			current = (unsigned)k + 1u;
		}
		i = j + 1;
	}
	if (!current)
		return;
	m = current - 1u;
	out->state = HSD_PRESENT;
	out->mode = (enum hsd_lockdown_mode)m;
}

/* ---- record ----------------------------------------------------------- */

void hsd_detect(const struct hsd_inputs *in, struct hsd_record *out)
{
	memset(out, 0, sizeof(*out));
	hsd_parse_kernel_log(in->kernel_log, out);
	hsd_parse_u32(in->watchdog_bootstatus, &out->watchdog_bootstatus);
	hsd_parse_u32(in->ele_timeout_count, &out->ele_timeout_count);
	hsd_parse_u32(in->ele_recovery_count, &out->ele_recovery_count);
	hsd_parse_breaker(in->ele_circuit_breaker_state,
			  &out->ele_circuit_breaker_state);
	hsd_parse_dmsetup_status(in->dmsetup_status, &out->verity);
	hsd_parse_lockdown(in->lockdown, &out->lockdown);
	hsd_parse_case_switch(in->case_switch, &out->case_switch);
}

void hsd_parse_case_switch(struct hsd_text t, struct hsd_u32_field *out)
{
	size_t n = t.len;

	out->trust = HSD_TRUST_A55;
	out->value = 0;
	if (t.text == NULL) {
		out->state = HSD_ABSENT;
		return;
	}
	out->state = HSD_MALFORMED;
	if (n == 2 && t.text[1] == '\n')
		n = 1;
	if (n != 1 || (t.text[0] != '0' && t.text[0] != '1'))
		return;
	out->state = HSD_PRESENT;
	out->value = (uint32_t)(t.text[0] - '0');
}

static const char *const breaker_names[] = {"closed", "open"};

void hsd_parse_breaker(struct hsd_text t, struct hsd_breaker_field *out)
{
	size_t n = t.len;
	unsigned k;

	out->trust = HSD_TRUST_A55;
	out->value = HSD_BREAKER_CLOSED;
	if (t.text == NULL) {
		out->state = HSD_ABSENT;
		return;
	}
	out->state = HSD_MALFORMED;
	if (n > 0 && t.text[n - 1] == '\n')
		n--;
	for (k = 0; k < 2u; k++) {
		if (eq(t.text, n, breaker_names[k])) {
			out->state = HSD_PRESENT;
			out->value = (enum hsd_breaker)k;
			return;
		}
	}
}

const char *hsd_state_name(enum hsd_state s)
{
	switch (s) {
	case HSD_ABSENT:
		return "absent";
	case HSD_PRESENT:
		return "present";
	case HSD_MALFORMED:
		return "malformed";
	case HSD_UNREADABLE:
		return "unreadable";
	}
	return "malformed";
}

const char *hsd_trust_name(enum hsd_trust t)
{
	return t == HSD_TRUST_SM ? "sm-reported" : "a55-self-reported";
}

const char *hsd_lockdown_name(enum hsd_lockdown_mode m)
{
	if ((unsigned)m < 3u)
		return lockdown_names[m];
	return "none";
}

const char *hsd_breaker_name(enum hsd_breaker b)
{
	if ((unsigned)b < 2u)
		return breaker_names[b];
	return "closed";
}

struct out {
	char *buf;
	size_t cap, off;
	int full;
};

static void put(struct out *o, const char *key, const char *val)
{
	int w;

	if (o->full)
		return;
	w = snprintf(o->buf + o->off, o->cap - o->off, "%s=%s\n", key, val);
	if (w < 0 || (size_t)w >= o->cap - o->off) {
		o->full = 1;
		return;
	}
	o->off += (size_t)w;
}

static void put_u(struct out *o, const char *key, uint32_t v)
{
	char num[16];

	snprintf(num, sizeof(num), "%lu", (unsigned long)v);
	put(o, key, num);
}

static void put_i(struct out *o, const char *key, int32_t v)
{
	char num[16];

	snprintf(num, sizeof(num), "%ld", (long)v);
	put(o, key, num);
}

/* prefix + "." + leaf into a bounded key buffer. */
static const char *key(char *k, size_t cap, const char *prefix,
		       const char *leaf)
{
	snprintf(k, cap, "%s.%s", prefix, leaf);
	return k;
}

static void put_u32_field(struct out *o, const char *p,
			  const struct hsd_u32_field *f)
{
	char k[64];

	put(o, key(k, sizeof(k), p, "state"), hsd_state_name(f->state));
	put(o, key(k, sizeof(k), p, "trust"), hsd_trust_name(f->trust));
	if (f->state == HSD_PRESENT)
		put_u(o, key(k, sizeof(k), p, "value"), f->value);
}

static void put_breaker_field(struct out *o, const char *p,
			      const struct hsd_breaker_field *f)
{
	char k[64];

	put(o, key(k, sizeof(k), p, "state"), hsd_state_name(f->state));
	put(o, key(k, sizeof(k), p, "trust"), hsd_trust_name(f->trust));
	if (f->state == HSD_PRESENT)
		put(o, key(k, sizeof(k), p, "value"), hsd_breaker_name(f->value));
}

static void put_reason(struct out *o, const char *p,
		       const struct hsd_reason_field *f)
{
	char k[64];

	if (f->state == HSD_PRESENT) {
		put_i(o, key(k, sizeof(k), p, "errid"), f->errid);
		put_i(o, key(k, sizeof(k), p, "origin"), f->origin);
		put(o, key(k, sizeof(k), p, "reason"), f->reason);
	}
	put(o, key(k, sizeof(k), p, "state"), hsd_state_name(f->state));
	put(o, key(k, sizeof(k), p, "trust"), hsd_trust_name(f->trust));
}

int hsd_record_format(const struct hsd_record *r, char *buf, size_t cap)
{
	struct out o;

	o.buf = buf;
	o.cap = cap;
	o.off = 0;
	o.full = cap == 0;
	if (cap > 0)
		buf[0] = '\0';
	/* Emission order is the sorted (byte-wise) order of the keys. */
	if (r->case_switch.state == HSD_PRESENT)
		put_u(&o, "case_switch.level", r->case_switch.value);
	put(&o, "case_switch.state", hsd_state_name(r->case_switch.state));
	put(&o, "case_switch.trust", hsd_trust_name(r->case_switch.trust));
	put_u(&o, "detector.version", HSD_FORMAT_VERSION);
	put_breaker_field(&o, "ele.circuit_breaker_state",
			  &r->ele_circuit_breaker_state);
	put_u32_field(&o, "ele.recovery_count", &r->ele_recovery_count);
	put_u32_field(&o, "ele.timeout_count", &r->ele_timeout_count);
	if (r->lockdown.state == HSD_PRESENT)
		put(&o, "lockdown.mode", hsd_lockdown_name(r->lockdown.mode));
	put(&o, "lockdown.state", hsd_state_name(r->lockdown.state));
	put(&o, "lockdown.trust", hsd_trust_name(r->lockdown.trust));
	put_reason(&o, "sm.lm_boot", &r->sm_lm_boot);
	put_reason(&o, "sm.lm_shutdown", &r->sm_lm_shutdown);
	put_reason(&o, "sm.sys_boot", &r->sm_sys_boot);
	put_reason(&o, "sm.sys_shutdown", &r->sm_sys_shutdown);
	if (r->verity.state == HSD_PRESENT)
		put_u(&o, "verity.corrupted", r->verity.corrupted);
	put(&o, "verity.state", hsd_state_name(r->verity.state));
	if (r->verity.state == HSD_PRESENT)
		put_u(&o, "verity.targets", r->verity.targets);
	put(&o, "verity.trust", hsd_trust_name(r->verity.trust));
	if (r->watchdog_bootstatus.state == HSD_PRESENT)
		put_u(&o, "watchdog.bootstatus", r->watchdog_bootstatus.value);
	put(&o, "watchdog.state", hsd_state_name(r->watchdog_bootstatus.state));
	put(&o, "watchdog.trust", hsd_trust_name(r->watchdog_bootstatus.trust));
	if (o.full) {
		if (cap > 0)
			buf[0] = '\0';
		return -1;
	}
	return (int)o.off;
}
