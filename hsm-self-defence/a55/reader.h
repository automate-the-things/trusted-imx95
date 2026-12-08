/* hsm-self-defence/a55/reader.h: the reader of the Cortex-A55 tamper
 * detector's inputs (issue #291, part of #283 and #26).
 *
 * Reads each input's file under a root directory into caller-owned buffers
 * and points struct hsd_inputs at them; hsd_detect() then parses them. See
 * docs/hsm-self-defence/a55-detector.md, which wins over this file.
 *
 * Rules: every file is opened with O_RDONLY | O_NOFOLLOW | O_CLOEXEC (and
 * O_NONBLOCK, so a FIFO cannot stall the reader) through openat() on the
 * root's directory fd; only regular files are read; a relative path that is
 * empty, absolute or has a ".." component is refused; at most the input's
 * detector bound + 1 bytes are read, so overlong text reaches the parser as
 * malformed, never cut. Only a missing file (ENOENT or ENOTDIR from the
 * open) is absent. Every other failure (a refused path, a symlink, not a
 * regular file, an open, stat or read error, EIO included, or no root) is a
 * fault: the read returns -1 and hsd_reader_mark_faults() makes the input's
 * record fields unreadable, never absent. No exec, no allocation, no
 * writes. */
#ifndef HSD_READER_H
#define HSD_READER_H

#include "detector.h"

/* Default root: the A55's own root filesystem. */
#define HSD_READER_DEFAULT_ROOT "/"

/* Default paths, relative to the root. The kernel log and the dmsetup status
 * are snapshot files a collector writes (the reader runs no command). */
#define HSD_READER_DEFAULT_KERNEL_LOG "run/hsd-a55/kernel-log"
#define HSD_READER_DEFAULT_WATCHDOG_BOOTSTATUS \
	"sys/class/watchdog/watchdog0/bootstatus"
#define HSD_READER_DEFAULT_DMSETUP_STATUS "run/hsd-a55/dmsetup-status"
#define HSD_READER_DEFAULT_LOCKDOWN "sys/kernel/security/lockdown"

/* The case-open switch's level, `0` or `1`, as detector-collect.sh writes it
 * from `gpioget` of the line named case-open. */
#define HSD_READER_DEFAULT_CASE_SWITCH "run/hsd-a55/case-switch"

/* PLACEHOLDERS: the board path of the ELE stats group is not known yet (a55
 * F1). These name a directory that does not exist on the platform image, so
 * the inputs read as absent until the real board path is set. */
#define HSD_READER_PLACEHOLDER_DIR "hsd-a55-placeholder"
#define HSD_READER_DEFAULT_ELE_TIMEOUT_COUNT \
	HSD_READER_PLACEHOLDER_DIR "/ele_stats/timeout_count"
#define HSD_READER_DEFAULT_ELE_RECOVERY_COUNT \
	HSD_READER_PLACEHOLDER_DIR "/ele_stats/recovery_count"
#define HSD_READER_DEFAULT_ELE_CIRCUIT_BREAKER_STATE \
	HSD_READER_PLACEHOLDER_DIR "/ele_stats/circuit_breaker_state"

/* One relative path per input of struct hsd_inputs. */
struct hsd_reader_config {
	const char *root; /* directory the paths are relative to */
	const char *kernel_log;
	const char *watchdog_bootstatus;
	const char *ele_timeout_count;
	const char *ele_recovery_count;
	const char *ele_circuit_breaker_state;
	const char *dmsetup_status;
	const char *lockdown;
	const char *case_switch;
};

/* The defaults above, in struct order. */
#define HSD_READER_CONFIG_DEFAULT                                          \
	{                                                                  \
		HSD_READER_DEFAULT_ROOT, HSD_READER_DEFAULT_KERNEL_LOG,    \
			HSD_READER_DEFAULT_WATCHDOG_BOOTSTATUS,            \
			HSD_READER_DEFAULT_ELE_TIMEOUT_COUNT,              \
			HSD_READER_DEFAULT_ELE_RECOVERY_COUNT,             \
			HSD_READER_DEFAULT_ELE_CIRCUIT_BREAKER_STATE,      \
			HSD_READER_DEFAULT_DMSETUP_STATUS,                 \
			HSD_READER_DEFAULT_LOCKDOWN,                       \
			HSD_READER_DEFAULT_CASE_SWITCH                     \
	}

/* Why an input was read or not. OK and MISSING are the only statuses that
 * are not faults: MISSING is absent; every other one is a fault. */
enum hsd_read_status {
	HSD_READ_OK = 0,      /* read; the text is in the buffer */
	HSD_READ_MISSING,     /* no such file (or a missing directory): absent */
	HSD_READ_UNREADABLE,  /* open, stat or read failed otherwise: a fault */
	HSD_READ_SYMLINK,     /* the last component is a symlink: a fault */
	HSD_READ_NOT_REGULAR, /* not a regular file: a fault */
	HSD_READ_BAD_PATH,    /* NULL, empty, absolute or "..": a fault */
	HSD_READ_NO_ROOT      /* the root could not be opened: a fault */
};

/* Index of each input in hsd_reader_buffers.status, in struct order. */
enum hsd_reader_input {
	HSD_IN_KERNEL_LOG = 0,
	HSD_IN_WATCHDOG_BOOTSTATUS,
	HSD_IN_ELE_TIMEOUT_COUNT,
	HSD_IN_ELE_RECOVERY_COUNT,
	HSD_IN_ELE_CIRCUIT_BREAKER_STATE,
	HSD_IN_DMSETUP_STATUS,
	HSD_IN_LOCKDOWN,
	HSD_IN_CASE_SWITCH,
	HSD_IN_COUNT
};

/* Caller-owned storage: each buffer holds its input's bound + 1 bytes. The
 * whole struct is about 330 KiB; give it static storage, not the stack. */
struct hsd_reader_buffers {
	char kernel_log[HSD_KERNEL_LOG_MAX + 1u];
	char watchdog_bootstatus[HSD_VALUE_TEXT_MAX + 1u];
	char ele_timeout_count[HSD_VALUE_TEXT_MAX + 1u];
	char ele_recovery_count[HSD_VALUE_TEXT_MAX + 1u];
	char ele_circuit_breaker_state[HSD_VALUE_TEXT_MAX + 1u];
	char dmsetup_status[HSD_DMSETUP_MAX + 1u];
	char lockdown[HSD_VALUE_TEXT_MAX + 1u];
	char case_switch[HSD_VALUE_TEXT_MAX + 1u];
	enum hsd_read_status status[HSD_IN_COUNT];
};

/* Read every input named by *cfg. Always writes every field of *out (an
 * input that was not read is {NULL, 0}) and every buf->status. The texts
 * point into *buf. Returns the number of inputs read when no input is a
 * fault, else -1 (the root not opened included: every input is then
 * HSD_READ_NO_ROOT). A caller that records the inputs must pass the record
 * through hsd_reader_mark_faults(), so a fault never reads as absent. */
int hsd_read_inputs(const struct hsd_reader_config *cfg, struct hsd_inputs *out,
		    struct hsd_reader_buffers *buf);

/* 1 when s is a fault (any status but HSD_READ_OK and HSD_READ_MISSING),
 * else 0. */
int hsd_read_status_fault(enum hsd_read_status s);

/* Sets the state of the record fields of every input whose buf->status is a
 * fault to HSD_UNREADABLE (the kernel log's four sm.* slots, the dmsetup
 * status's verity field, one field for each other input). Call it after
 * hsd_detect(); a faulted input was read as no text, so its fields carry no
 * value. Fields of other inputs are not changed. */
void hsd_reader_mark_faults(const struct hsd_reader_buffers *buf,
			    struct hsd_record *r);

/* Stable names: "ok", "missing", "unreadable", "symlink", "not-regular",
 * "bad-path", "no-root". */
const char *hsd_read_status_name(enum hsd_read_status s);

/* Stable input names, one per enum hsd_reader_input: "kernel-log",
 * "watchdog-bootstatus", "ele-timeout-count", "ele-recovery-count",
 * "ele-circuit-breaker-state", "dmsetup-status", "lockdown", "case-switch".
 * Out of range: "unknown". */
const char *hsd_reader_input_name(enum hsd_reader_input i);

/* The address of cfg's path for input i (NULL when i is out of range), so a
 * caller can replace one default path by input name. */
const char **hsd_reader_config_path(struct hsd_reader_config *cfg,
				    enum hsd_reader_input i);

/* 1 when the reader would try to open path p (not NULL, not empty, not
 * absolute, no ".." component), else 0: the reader's HSD_READ_BAD_PATH rule. */
int hsd_reader_path_ok(const char *p);

#endif /* HSD_READER_H */
