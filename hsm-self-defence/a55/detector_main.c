/* hsd-a55-detect: runs the Cortex-A55 tamper detector once (issue #297, part
 * of #283 and #26). Reads every input with the reader, turns them into
 * the detector's record and writes the record text atomically to one file,
 * then prints one summary line on stderr. Rung 1 of the design's response
 * ladder ("log only"): no verdict, no key action, no channel to the M7 or
 * go-xkms. See docs/hsm-self-defence/a55-detector.md, which wins over this
 * file.
 *
 *   hsd-a55-detect [--root DIR] [--set INPUT=RELPATH]... [--out PATH]
 *
 * Exit codes: 0 record written; 1 usage error (nothing written); 2 record not
 * written; 3 record written, but an input was a fault (not read for any
 * reason but a missing file, the root not opened included): its fields are
 * unreadable in the record, never absent. */
#define _POSIX_C_SOURCE 200809L

#include "reader.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define HSD_DEFAULT_OUT "/run/hsd-a55/record"
#define HSD_OUT_MODE 0640
#define HSD_DIR_FLAGS (O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
#define HSD_TMP_FLAGS (O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)
#define HSD_PATH_CAP 4096u
#define HSD_NAME_CAP 256u

/* Static: the buffers are about 330 KiB. */
static struct hsd_reader_buffers bufs;
static struct hsd_inputs inputs;
static struct hsd_record record;
static char text[HSD_RECORD_TEXT_MAX];
static char out_dir[HSD_PATH_CAP];
static char out_name[HSD_NAME_CAP];
static char tmp_name[HSD_NAME_CAP + 64u];

static int usage(const char *why)
{
	fprintf(stderr, "hsd-a55-detect: usage error: %s\n"
		"usage: hsd-a55-detect [--root DIR] [--set INPUT=RELPATH]... "
		"[--out PATH]\n", why);
	return 1;
}

/* Splits path into out_dir and out_name. 0 on success, -1 when the path is
 * empty, too long, or does not end in a file name. */
static int split_out(const char *path)
{
	const char *slash = strrchr(path, '/');
	const char *name = slash ? slash + 1 : path;
	size_t dlen;

	if (path[0] == '\0' || name[0] == '\0' || strcmp(name, ".") == 0 ||
	    strcmp(name, "..") == 0 || strlen(name) >= HSD_NAME_CAP)
		return -1;
	memcpy(out_name, name, strlen(name) + 1u);
	if (slash == NULL) {
		memcpy(out_dir, ".", 2);
		return 0;
	}
	dlen = (size_t)(slash - path);
	if (dlen == 0)
		dlen = 1; /* "/name": the parent is "/" */
	if (dlen >= HSD_PATH_CAP)
		return -1;
	memcpy(out_dir, path, dlen);
	out_dir[dlen] = '\0';
	return 0;
}

static int write_all(int fd, const char *p, size_t n)
{
	ssize_t w;

	while (n > 0) {
		w = write(fd, p, n);
		if (w < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		p += w;
		n -= (size_t)w;
	}
	return 0;
}

/* Writes len bytes of s to out_dir/out_name through a temp file in out_dir
 * and renameat, so a reader sees the old record or the new one, never part of
 * one. A symlink at the final name is replaced, never followed. Returns 0, or
 * an errno value. */
static int write_record(const char *s, size_t len)
{
	int dfd, fd, err = 0;

	dfd = open(out_dir, HSD_DIR_FLAGS);
	if (dfd < 0)
		return errno;
	snprintf(tmp_name, sizeof tmp_name, ".%s.%ld.tmp", out_name, (long)getpid());
	fd = openat(dfd, tmp_name, HSD_TMP_FLAGS, HSD_OUT_MODE);
	if (fd < 0) {
		err = errno;
		close(dfd);
		return err;
	}
	if (fchmod(fd, HSD_OUT_MODE) != 0 || write_all(fd, s, len) != 0 ||
	    fsync(fd) != 0)
		err = errno;
	if (close(fd) != 0 && err == 0)
		err = errno;
	if (err == 0 && renameat(dfd, tmp_name, dfd, out_name) != 0)
		err = errno;
	if (err != 0) {
		unlinkat(dfd, tmp_name, 0);
	} else if (fsync(dfd) != 0) {
		err = errno;
	}
	close(dfd);
	return err;
}

static void count_state(enum hsd_state s, unsigned n[4])
{
	if (s == HSD_PRESENT)
		n[0]++;
	else if (s == HSD_ABSENT)
		n[1]++;
	else if (s == HSD_UNREADABLE)
		n[3]++;
	else
		n[2]++;
}

/* The one stderr line: no input text, only states and reader statuses. */
static void summary(int err)
{
	unsigned n[4] = {0, 0, 0, 0};
	size_t i;

	count_state(record.sm_sys_boot.state, n);
	count_state(record.sm_sys_shutdown.state, n);
	count_state(record.sm_lm_boot.state, n);
	count_state(record.sm_lm_shutdown.state, n);
	count_state(record.watchdog_bootstatus.state, n);
	count_state(record.ele_timeout_count.state, n);
	count_state(record.ele_recovery_count.state, n);
	count_state(record.ele_circuit_breaker_state.state, n);
	count_state(record.verity.state, n);
	count_state(record.lockdown.state, n);
	count_state(record.case_switch.state, n);
	fprintf(stderr, "hsd-a55-detect: version=%u present=%u absent=%u malformed=%u"
		" unreadable=%u",
		HSD_FORMAT_VERSION, n[0], n[1], n[2], n[3]);
	for (i = 0; i < HSD_IN_COUNT; i++)
		fprintf(stderr, " %s=%s", hsd_reader_input_name((enum hsd_reader_input)i),
			hsd_read_status_name(bufs.status[i]));
	if (err == 0)
		fprintf(stderr, " record=written\n");
	else
		fprintf(stderr, " record=not-written errno=%d\n", err);
}

/* Applies one "INPUT=RELPATH". 0, or -1 with *why set. */
static int apply_set(struct hsd_reader_config *cfg, const char *arg,
		     int seen[HSD_IN_COUNT], const char **why)
{
	const char *eq = strchr(arg, '=');
	const char *name;
	size_t i, nlen;

	if (eq == NULL) {
		*why = "--set needs INPUT=RELPATH";
		return -1;
	}
	nlen = (size_t)(eq - arg);
	for (i = 0; i < HSD_IN_COUNT; i++) {
		name = hsd_reader_input_name((enum hsd_reader_input)i);
		if (strlen(name) == nlen && memcmp(name, arg, nlen) == 0)
			break;
	}
	if (i == HSD_IN_COUNT) {
		*why = "--set: unknown input";
		return -1;
	}
	if (seen[i]) {
		*why = "--set: input given twice";
		return -1;
	}
	if (!hsd_reader_path_ok(eq + 1)) {
		*why = "--set: path empty, absolute or with ..";
		return -1;
	}
	seen[i] = 1;
	*hsd_reader_config_path(cfg, (enum hsd_reader_input)i) = eq + 1;
	return 0;
}

int main(int argc, char **argv)
{
	struct hsd_reader_config cfg = HSD_READER_CONFIG_DEFAULT;
	const char *out = HSD_DEFAULT_OUT;
	const char *why = NULL;
	int seen[HSD_IN_COUNT] = {0};
	int have_root = 0, have_out = 0, i, nread, err, len;

	for (i = 1; i < argc; i++) {
		if (i + 1 >= argc)
			return usage("missing option or value");
		if (strcmp(argv[i], "--root") == 0) {
			if (have_root++ || argv[i + 1][0] == '\0')
				return usage("--root given twice or empty");
			cfg.root = argv[++i];
		} else if (strcmp(argv[i], "--out") == 0) {
			if (have_out++)
				return usage("--out given twice");
			out = argv[++i];
		} else if (strcmp(argv[i], "--set") == 0) {
			if (apply_set(&cfg, argv[++i], seen, &why) != 0)
				return usage(why);
		} else {
			return usage("unknown option");
		}
	}
	if (split_out(out) != 0)
		return usage("--out must name a file");

	nread = hsd_read_inputs(&cfg, &inputs, &bufs);
	hsd_detect(&inputs, &record);
	hsd_reader_mark_faults(&bufs, &record);
	len = hsd_record_format(&record, text, sizeof text);
	err = len < 0 ? EOVERFLOW : write_record(text, (size_t)len);
	summary(err);
	if (err != 0)
		return 2;
	return nread < 0 ? 3 : 0;
}
