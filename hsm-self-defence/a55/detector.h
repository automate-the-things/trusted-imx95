/* Cortex-A55 tamper detector, first slice: parses the raw text of the A55
 * inputs of docs/hsm-self-defence/a55-self-defence-design.md into one fixed
 * record of observations. Format and grammar: docs/hsm-self-defence/
 * a55-detector.md; the note wins over this code if they disagree.
 *
 * Portable C99. No I/O, no device access, no allocation, no locale. The
 * record holds observations only: no verdict, no key action. Every field
 * carries its trust level (the design's table) and a state; malformed input
 * is reported as malformed, never guessed. */
#ifndef HSD_DETECTOR_H
#define HSD_DETECTOR_H

#include <stddef.h>
#include <stdint.h>

#define HSD_FORMAT_VERSION 4u
/* Longest line (without its newline) any parser accepts. */
#define HSD_LINE_MAX 512u
/* Reset-reason name buffer, including the terminating NUL. */
#define HSD_REASON_MAX 32u
/* Upper bound of hsd_record_format's output, including the NUL. */
#define HSD_RECORD_TEXT_MAX 2048u

/* Input bounds, in bytes. Text longer than its bound is malformed, never cut:
 * a reader reads at most bound + 1 bytes so an overlong input stays overlong.
 * A single-value input is one line plus an optional newline. */
#define HSD_VALUE_TEXT_MAX (HSD_LINE_MAX + 1u)
#define HSD_KERNEL_LOG_MAX 262144u
#define HSD_DMSETUP_MAX 65536u

enum hsd_state {
	HSD_ABSENT = 0, /* the caller had no text for this input */
	HSD_PRESENT,    /* parsed under the documented grammar */
	HSD_MALFORMED,  /* text given but not in the documented grammar */
	HSD_UNREADABLE  /* the reader could not read the input: a fault, set
			 * only by hsd_reader_mark_faults(), never absent */
};

enum hsd_trust {
	HSD_TRUST_A55 = 0, /* A55-self-reported: a compromised A55 can forge it */
	HSD_TRUST_SM       /* SM-reported, relayed by the A55 kernel */
};

enum hsd_lockdown_mode {
	HSD_LOCKDOWN_NONE = 0,
	HSD_LOCKDOWN_INTEGRITY,
	HSD_LOCKDOWN_CONFIDENTIALITY
};

/* ELE circuit breaker, as the kernel prints it: the word "open" or
 * "closed". */
enum hsd_breaker {
	HSD_BREAKER_CLOSED = 0,
	HSD_BREAKER_OPEN
};

/* One input as the caller read it. text == NULL means absent; len bytes are
 * read, no NUL terminator is needed, and an embedded NUL is just a byte. */
struct hsd_text {
	const char *text;
	size_t len;
};

struct hsd_inputs {
	struct hsd_text kernel_log;                /* SM reset-reason lines */
	struct hsd_text watchdog_bootstatus;       /* watchdog sysfs bootstatus */
	struct hsd_text ele_timeout_count;         /* ele_stats/timeout_count */
	struct hsd_text ele_recovery_count;        /* ele_stats/recovery_count */
	struct hsd_text ele_circuit_breaker_state; /* ele_stats/... */
	struct hsd_text dmsetup_status;            /* `dmsetup status` output */
	struct hsd_text lockdown;                  /* securityfs lockdown file */
	struct hsd_text case_switch;               /* case-open GPIO value */
};

struct hsd_u32_field {
	enum hsd_state state;
	enum hsd_trust trust;
	uint32_t value; /* 0 unless present */
};

/* One SM reset-reason line: SYS or LM, boot or shutdown. */
struct hsd_reason_field {
	enum hsd_state state;
	enum hsd_trust trust;
	char reason[HSD_REASON_MAX]; /* "" unless present */
	int32_t origin;              /* -1 is the kernel's "not valid" */
	int32_t errid;               /* -1 is the kernel's "not valid" */
};

struct hsd_verity_field {
	enum hsd_state state;
	enum hsd_trust trust;
	uint32_t targets;   /* verity targets listed */
	uint32_t corrupted; /* of those, status 'C' */
};

struct hsd_lockdown_field {
	enum hsd_state state;
	enum hsd_trust trust;
	enum hsd_lockdown_mode mode; /* NONE unless present */
};

struct hsd_breaker_field {
	enum hsd_state state;
	enum hsd_trust trust;
	enum hsd_breaker value; /* CLOSED unless present */
};

struct hsd_record {
	struct hsd_reason_field sm_sys_boot;
	struct hsd_reason_field sm_sys_shutdown;
	struct hsd_reason_field sm_lm_boot;
	struct hsd_reason_field sm_lm_shutdown;
	struct hsd_u32_field watchdog_bootstatus;
	struct hsd_u32_field ele_timeout_count;
	struct hsd_u32_field ele_recovery_count;
	struct hsd_breaker_field ele_circuit_breaker_state;
	struct hsd_verity_field verity;
	struct hsd_lockdown_field lockdown;
	/* The case-open switch's raw line level, 0 or 1. Which level means
	 * "open" is not decided here (wiring polarity is a board item). */
	struct hsd_u32_field case_switch;
};

/* Fill *out from *in. Always writes every field of *out. */
void hsd_detect(const struct hsd_inputs *in, struct hsd_record *out);

/* The per-input parsers hsd_detect uses; each writes its whole field. */
void hsd_parse_u32(struct hsd_text t, struct hsd_u32_field *out);
void hsd_parse_kernel_log(struct hsd_text t, struct hsd_record *out);
void hsd_parse_dmsetup_status(struct hsd_text t, struct hsd_verity_field *out);
void hsd_parse_lockdown(struct hsd_text t, struct hsd_lockdown_field *out);
void hsd_parse_case_switch(struct hsd_text t, struct hsd_u32_field *out);
/* "open" or "closed", one optional trailing newline; anything else, a
 * number included, is malformed. */
void hsd_parse_breaker(struct hsd_text t, struct hsd_breaker_field *out);

/* Stable names: "absent", "present", "malformed", "unreadable";
 * "a55-self-reported", "sm-reported"; "none", "integrity",
 * "confidentiality"; "closed", "open". */
const char *hsd_state_name(enum hsd_state s);
const char *hsd_trust_name(enum hsd_trust t);
const char *hsd_lockdown_name(enum hsd_lockdown_mode m);
const char *hsd_breaker_name(enum hsd_breaker b);

/* Write the record as sorted key=value lines, each ending in '\n', NUL
 * terminated. Returns the length without the NUL, or -1 if cap is too small
 * (buf then holds "" when cap > 0). */
int hsd_record_format(const struct hsd_record *r, char *buf, size_t cap);

#endif
