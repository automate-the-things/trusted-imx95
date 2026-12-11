/* hsm-self-defence/a55/reader.c: reads the A55 tamper detector's inputs
 * (issue #291). See reader.h and docs/hsm-self-defence/a55-detector.md. */
#define _POSIX_C_SOURCE 200809L

#include "reader.h"

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

/* The flags of every input open: read only, never through a final symlink,
 * not inherited across exec, and a FIFO cannot block the open. */
#define HSD_OPEN_FLAGS (O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)

/* A relative path under the root: not NULL, not empty, not absolute, and no
 * component is "..". */
static int path_ok(const char *p)
{
	size_t i = 0, start;

	if (p == NULL || p[0] == '\0' || p[0] == '/')
		return 0;
	while (p[i] != '\0') {
		start = i;
		while (p[i] != '\0' && p[i] != '/')
			i++;
		if (i - start == 2 && p[start] == '.' && p[start + 1] == '.')
			return 0;
		if (p[i] == '/')
			i++;
	}
	return 1;
}

/* Read up to cap bytes; returns the count, or -1 on a read error. */
static long read_upto(int fd, char *buf, size_t cap)
{
	size_t got = 0;
	ssize_t r;

	while (got < cap) {
		r = read(fd, buf + got, cap - got);
		if (r < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (r == 0)
			break;
		got += (size_t)r;
	}
	return (long)got;
}

/* Read one input. bound is the detector's bound for it; buf holds
 * bound + 1 bytes, so text over the bound stays over it. */
static enum hsd_read_status read_one(int rootfd, const char *path, char *buf,
				     size_t bound, struct hsd_text *out)
{
	struct stat st;
	long n;
	int fd;

	out->text = NULL;
	out->len = 0;
	if (!path_ok(path))
		return HSD_READ_BAD_PATH;
	fd = openat(rootfd, path, HSD_OPEN_FLAGS);
	if (fd < 0) {
		if (errno == ELOOP)
			return HSD_READ_SYMLINK;
		if (errno == ENOENT || errno == ENOTDIR)
			return HSD_READ_MISSING;
		return HSD_READ_UNREADABLE;
	}
	if (fstat(fd, &st) != 0) {
		close(fd);
		return HSD_READ_UNREADABLE;
	}
	if (!S_ISREG(st.st_mode)) {
		close(fd);
		return HSD_READ_NOT_REGULAR;
	}
	n = read_upto(fd, buf, bound + 1u);
	close(fd);
	if (n < 0)
		return HSD_READ_UNREADABLE;
	out->text = buf;
	out->len = (size_t)n;
	return HSD_READ_OK;
}

int hsd_read_inputs(const struct hsd_reader_config *cfg, struct hsd_inputs *out,
		    struct hsd_reader_buffers *buf)
{
	struct {
		const char *path;
		char *buf;
		size_t bound;
		struct hsd_text *text;
	} in[HSD_IN_COUNT];
	int rootfd, count = 0, fault = 0;
	size_t i;

	in[HSD_IN_KERNEL_LOG].path = cfg->kernel_log;
	in[HSD_IN_KERNEL_LOG].buf = buf->kernel_log;
	in[HSD_IN_KERNEL_LOG].bound = HSD_KERNEL_LOG_MAX;
	in[HSD_IN_KERNEL_LOG].text = &out->kernel_log;
	in[HSD_IN_WATCHDOG_BOOTSTATUS].path = cfg->watchdog_bootstatus;
	in[HSD_IN_WATCHDOG_BOOTSTATUS].buf = buf->watchdog_bootstatus;
	in[HSD_IN_WATCHDOG_BOOTSTATUS].bound = HSD_VALUE_TEXT_MAX;
	in[HSD_IN_WATCHDOG_BOOTSTATUS].text = &out->watchdog_bootstatus;
	in[HSD_IN_ELE_TIMEOUT_COUNT].path = cfg->ele_timeout_count;
	in[HSD_IN_ELE_TIMEOUT_COUNT].buf = buf->ele_timeout_count;
	in[HSD_IN_ELE_TIMEOUT_COUNT].bound = HSD_VALUE_TEXT_MAX;
	in[HSD_IN_ELE_TIMEOUT_COUNT].text = &out->ele_timeout_count;
	in[HSD_IN_ELE_RECOVERY_COUNT].path = cfg->ele_recovery_count;
	in[HSD_IN_ELE_RECOVERY_COUNT].buf = buf->ele_recovery_count;
	in[HSD_IN_ELE_RECOVERY_COUNT].bound = HSD_VALUE_TEXT_MAX;
	in[HSD_IN_ELE_RECOVERY_COUNT].text = &out->ele_recovery_count;
	in[HSD_IN_ELE_CIRCUIT_BREAKER_STATE].path = cfg->ele_circuit_breaker_state;
	in[HSD_IN_ELE_CIRCUIT_BREAKER_STATE].buf = buf->ele_circuit_breaker_state;
	in[HSD_IN_ELE_CIRCUIT_BREAKER_STATE].bound = HSD_VALUE_TEXT_MAX;
	in[HSD_IN_ELE_CIRCUIT_BREAKER_STATE].text = &out->ele_circuit_breaker_state;
	in[HSD_IN_DMSETUP_STATUS].path = cfg->dmsetup_status;
	in[HSD_IN_DMSETUP_STATUS].buf = buf->dmsetup_status;
	in[HSD_IN_DMSETUP_STATUS].bound = HSD_DMSETUP_MAX;
	in[HSD_IN_DMSETUP_STATUS].text = &out->dmsetup_status;
	in[HSD_IN_LOCKDOWN].path = cfg->lockdown;
	in[HSD_IN_LOCKDOWN].buf = buf->lockdown;
	in[HSD_IN_LOCKDOWN].bound = HSD_VALUE_TEXT_MAX;
	in[HSD_IN_LOCKDOWN].text = &out->lockdown;
	in[HSD_IN_CASE_SWITCH].path = cfg->case_switch;
	in[HSD_IN_CASE_SWITCH].buf = buf->case_switch;
	in[HSD_IN_CASE_SWITCH].bound = HSD_VALUE_TEXT_MAX;
	in[HSD_IN_CASE_SWITCH].text = &out->case_switch;

	for (i = 0; i < HSD_IN_COUNT; i++) {
		in[i].text->text = NULL;
		in[i].text->len = 0;
		buf->status[i] = HSD_READ_NO_ROOT;
	}
	if (cfg->root == NULL || cfg->root[0] == '\0')
		return -1;
	rootfd = open(cfg->root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (rootfd < 0)
		return -1;
	for (i = 0; i < HSD_IN_COUNT; i++) {
		buf->status[i] = read_one(rootfd, in[i].path, in[i].buf,
					  in[i].bound, in[i].text);
		if (buf->status[i] == HSD_READ_OK)
			count++;
		else if (hsd_read_status_fault(buf->status[i]))
			fault = 1;
	}
	close(rootfd);
	return fault ? -1 : count;
}

int hsd_read_status_fault(enum hsd_read_status s)
{
	return s != HSD_READ_OK && s != HSD_READ_MISSING;
}

void hsd_reader_mark_faults(const struct hsd_reader_buffers *buf,
			    struct hsd_record *r)
{
	const enum hsd_read_status *s = buf->status;

	if (hsd_read_status_fault(s[HSD_IN_KERNEL_LOG])) {
		r->sm_sys_boot.state = HSD_UNREADABLE;
		r->sm_sys_shutdown.state = HSD_UNREADABLE;
		r->sm_lm_boot.state = HSD_UNREADABLE;
		r->sm_lm_shutdown.state = HSD_UNREADABLE;
	}
	if (hsd_read_status_fault(s[HSD_IN_WATCHDOG_BOOTSTATUS]))
		r->watchdog_bootstatus.state = HSD_UNREADABLE;
	if (hsd_read_status_fault(s[HSD_IN_ELE_TIMEOUT_COUNT]))
		r->ele_timeout_count.state = HSD_UNREADABLE;
	if (hsd_read_status_fault(s[HSD_IN_ELE_RECOVERY_COUNT]))
		r->ele_recovery_count.state = HSD_UNREADABLE;
	if (hsd_read_status_fault(s[HSD_IN_ELE_CIRCUIT_BREAKER_STATE]))
		r->ele_circuit_breaker_state.state = HSD_UNREADABLE;
	if (hsd_read_status_fault(s[HSD_IN_DMSETUP_STATUS]))
		r->verity.state = HSD_UNREADABLE;
	if (hsd_read_status_fault(s[HSD_IN_LOCKDOWN]))
		r->lockdown.state = HSD_UNREADABLE;
	if (hsd_read_status_fault(s[HSD_IN_CASE_SWITCH]))
		r->case_switch.state = HSD_UNREADABLE;
}

const char *hsd_read_status_name(enum hsd_read_status s)
{
	switch (s) {
	case HSD_READ_OK:
		return "ok";
	case HSD_READ_MISSING:
		return "missing";
	case HSD_READ_UNREADABLE:
		return "unreadable";
	case HSD_READ_SYMLINK:
		return "symlink";
	case HSD_READ_NOT_REGULAR:
		return "not-regular";
	case HSD_READ_BAD_PATH:
		return "bad-path";
	case HSD_READ_NO_ROOT:
		return "no-root";
	}
	return "unknown";
}

const char *hsd_reader_input_name(enum hsd_reader_input i)
{
	switch (i) {
	case HSD_IN_KERNEL_LOG:
		return "kernel-log";
	case HSD_IN_WATCHDOG_BOOTSTATUS:
		return "watchdog-bootstatus";
	case HSD_IN_ELE_TIMEOUT_COUNT:
		return "ele-timeout-count";
	case HSD_IN_ELE_RECOVERY_COUNT:
		return "ele-recovery-count";
	case HSD_IN_ELE_CIRCUIT_BREAKER_STATE:
		return "ele-circuit-breaker-state";
	case HSD_IN_DMSETUP_STATUS:
		return "dmsetup-status";
	case HSD_IN_LOCKDOWN:
		return "lockdown";
	case HSD_IN_CASE_SWITCH:
		return "case-switch";
	case HSD_IN_COUNT:
		break;
	}
	return "unknown";
}

const char **hsd_reader_config_path(struct hsd_reader_config *cfg,
				    enum hsd_reader_input i)
{
	switch (i) {
	case HSD_IN_KERNEL_LOG:
		return &cfg->kernel_log;
	case HSD_IN_WATCHDOG_BOOTSTATUS:
		return &cfg->watchdog_bootstatus;
	case HSD_IN_ELE_TIMEOUT_COUNT:
		return &cfg->ele_timeout_count;
	case HSD_IN_ELE_RECOVERY_COUNT:
		return &cfg->ele_recovery_count;
	case HSD_IN_ELE_CIRCUIT_BREAKER_STATE:
		return &cfg->ele_circuit_breaker_state;
	case HSD_IN_DMSETUP_STATUS:
		return &cfg->dmsetup_status;
	case HSD_IN_LOCKDOWN:
		return &cfg->lockdown;
	case HSD_IN_CASE_SWITCH:
		return &cfg->case_switch;
	case HSD_IN_COUNT:
		break;
	}
	return NULL;
}

int hsd_reader_path_ok(const char *p)
{
	return path_ok(p);
}
