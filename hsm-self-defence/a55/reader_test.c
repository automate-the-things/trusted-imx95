/* hsm-self-defence/a55/reader_test.c: host tests of the A55 detector's
 * reader (issue #291). Builds a fake root tree under the directory given as
 * argv[1] (an empty directory the caller owns) and reads it; nothing outside
 * that directory is opened, and nothing touches a device. */
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE /* setgroups */

#include "reader.h"

#include <fcntl.h>
#include <grp.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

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

static const char *root;
static char path[4096];
static struct hsd_reader_buffers B;
static char big[HSD_KERNEL_LOG_MAX + 64];

static const char *at(const char *rel)
{
	snprintf(path, sizeof(path), "%s/%s", root, rel);
	return path;
}

static void mkd(const char *rel)
{
	CHECK(mkdir(at(rel), 0700) == 0, rel);
}

static void put(const char *rel, const char *data, size_t n)
{
	int fd;

	fd = open(at(rel), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
	CHECK(fd >= 0, rel);
	if (fd < 0)
		return;
	CHECK(write(fd, data, n) == (ssize_t)n, rel);
	close(fd);
}

static void puts_(const char *rel, const char *s)
{
	put(rel, s, strlen(s));
}

/* The config of the fake tree: one file per input. */
static struct hsd_reader_config tree_cfg(void)
{
	struct hsd_reader_config c;

	c.root = root;
	c.kernel_log = "run/kernel-log";
	c.watchdog_bootstatus = "sys/wd/bootstatus";
	c.ele_timeout_count = "sys/ele_stats/timeout_count";
	c.ele_recovery_count = "sys/ele_stats/recovery_count";
	c.ele_circuit_breaker_state = "sys/ele_stats/circuit_breaker_state";
	c.dmsetup_status = "run/dmsetup-status";
	c.lockdown = "sys/lockdown";
	c.case_switch = "sys/case/value";
	return c;
}

#define PFX "[    0.512345] imx-sm-misc scmi_dev.5: "

static void write_full_tree(void)
{
	puts_("run/kernel-log", "[    0.100000] Booting Linux on physical CPU 0x0\n" PFX
		"SYS Boot reason: wdog3, origin: 2, errid: -1\n" PFX
		"SYS shutdown reason: wdog3, origin: 2, errid: -1\n" PFX
		"LM Boot reason: sw, origin: 7, errid: 0\n");
	puts_("sys/wd/bootstatus", "32\n");
	puts_("sys/ele_stats/timeout_count", "3\n");
	puts_("sys/ele_stats/recovery_count", "1\n");
	puts_("sys/ele_stats/circuit_breaker_state", "closed\n");
	puts_("run/dmsetup-status", "rootfs: 0 2097152 verity V\n");
	puts_("sys/lockdown", "none [integrity] confidentiality\n");
	puts_("sys/case/value", "1\n");
}

/* The detector's golden records (detector_test.c): the reader must hand the
 * detector exactly the text the files hold. */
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

static int all_status(enum hsd_read_status s)
{
	size_t i;

	for (i = 0; i < HSD_IN_COUNT; i++)
		if (B.status[i] != s)
			return 0;
	return 1;
}

static int all_absent(const struct hsd_inputs *in)
{
	return in->kernel_log.text == NULL && in->watchdog_bootstatus.text == NULL &&
	       in->ele_timeout_count.text == NULL &&
	       in->ele_recovery_count.text == NULL &&
	       in->ele_circuit_breaker_state.text == NULL &&
	       in->dmsetup_status.text == NULL && in->lockdown.text == NULL &&
	       in->case_switch.text == NULL;
}

/* Read the tree, then detect: the record text. */
static int record(const struct hsd_reader_config *c, struct hsd_record *r,
		  char *text, size_t cap)
{
	struct hsd_inputs in;
	int n;

	memset(&in, 0x5a, sizeof(in));
	n = hsd_read_inputs(c, &in, &B);
	hsd_detect(&in, r);
	if (hsd_record_format(r, text, cap) < 0)
		return -2;
	return n;
}

static void test_present_and_e2e(void)
{
	struct hsd_reader_config c = tree_cfg();
	struct hsd_record r;
	char text[HSD_RECORD_TEXT_MAX];

	write_full_tree();
	CHECK(record(&c, &r, text, sizeof(text)) == HSD_IN_COUNT,
	      "every input read");
	CHECK(all_status(HSD_READ_OK), "every status ok");
	CHECK(strcmp(text, golden_full) == 0,
	      "fake tree -> reader -> detector -> golden record");
}

/* Reads *c, runs the detector and marks the faults: the record text the
 * detector command writes. Returns hsd_read_inputs()'s result. */
static int marked(const struct hsd_reader_config *c, char *text, size_t cap)
{
	struct hsd_inputs in;
	struct hsd_record r;
	int n;

	memset(&in, 0x5a, sizeof(in));
	n = hsd_read_inputs(c, &in, &B);
	hsd_detect(&in, &r);
	hsd_reader_mark_faults(&B, &r);
	if (hsd_record_format(&r, text, cap) < 0)
		return -2;
	return n;
}

/* The number of lines of text that end in "=unreadable". */
static int unreadable_lines(const char *text)
{
	const char *p = text;
	int n = 0;

	while ((p = strstr(p, "=unreadable\n")) != NULL) {
		n++;
		p++;
	}
	return n;
}

static void test_absent(void)
{
	struct hsd_reader_config c = tree_cfg();
	struct hsd_inputs in;
	struct hsd_record r;
	char text[HSD_RECORD_TEXT_MAX];

	c.kernel_log = "run/no-such-file";
	c.watchdog_bootstatus = "nodir/bootstatus";
	c.ele_timeout_count = "sys/wd/bootstatus/notadir";
	c.ele_recovery_count = "missing";
	c.ele_circuit_breaker_state = "missing";
	c.dmsetup_status = "missing";
	c.lockdown = "missing";
	c.case_switch = "missing";
	memset(&in, 0x5a, sizeof(in));
	CHECK(hsd_read_inputs(&c, &in, &B) == 0, "no input read");
	CHECK(all_status(HSD_READ_MISSING), "missing files and dirs: missing");
	CHECK(all_absent(&in), "missing files are absent");
	hsd_detect(&in, &r);
	CHECK(hsd_record_format(&r, text, sizeof(text)) > 0 &&
		      strcmp(text, golden_absent) == 0,
	      "missing tree -> all-absent golden record");
	CHECK(marked(&c, text, sizeof(text)) == 0 &&
		      strcmp(text, golden_absent) == 0,
	      "missing is absent, not a fault: marking changes nothing");

	/* The defaults under an empty-ish tree: relative, and all missing. */
	{
		struct hsd_reader_config d = HSD_READER_CONFIG_DEFAULT;

		CHECK(strcmp(d.root, "/") == 0, "default root is /");
		CHECK(strstr(d.ele_timeout_count, HSD_READER_PLACEHOLDER_DIR) ==
				      d.ele_timeout_count,
		      "ELE stats defaults are placeholders");
		CHECK(strcmp(d.case_switch, "run/hsd-a55/case-switch") == 0,
		      "case switch default is the collector's file");
		d.root = root;
		CHECK(hsd_read_inputs(&d, &in, &B) == 0 &&
			      all_status(HSD_READ_MISSING) && all_absent(&in),
		      "default paths are relative and missing in the fake tree");
	}
}

/* A file that cannot be opened or read is a fault, never absent: the read
 * returns -1 and the record marks the input's fields unreadable. */
/* The mode-000 checks: c's watchdog input names a file of mode 000 that the
 * caller is refused (EACCES); the reader must report it unreadable. */
static void mode000_checks(const struct hsd_reader_config *c)
{
	struct hsd_inputs in;
	char text[HSD_RECORD_TEXT_MAX];

	memset(&in, 0x5a, sizeof(in));
	CHECK(hsd_read_inputs(c, &in, &B) == -1, "a mode-000 file: -1");
	CHECK(B.status[HSD_IN_WATCHDOG_BOOTSTATUS] == HSD_READ_UNREADABLE &&
		      in.watchdog_bootstatus.text == NULL,
	      "a mode-000 file is unreadable");
	CHECK(marked(c, text, sizeof(text)) == -1 &&
		      strstr(text, "watchdog.state=unreadable\n") != NULL,
	      "a mode-000 file: the record says unreadable");
}

#define NOBODY 65534

/* Root ignores the mode, so as root the mode-000 case runs in a child that
 * first drops to uid and gid 65534; a failed drop is a failure, never a skip.
 * The child reads the subtree m000/ (a readable root, directories searchable
 * by anyone) through its working directory, set before the drop, so the
 * caller's 0700 directories above it need not be searchable. */
static void test_mode000_as_nobody(void)
{
	struct hsd_reader_config c = tree_cfg();
	struct stat sb;
	pid_t pid;
	int st = 0;

	mkd("m000");
	mkd("m000/sys");
	mkd("m000/sys/wd");
	puts_("m000/sys/wd/unreadable", "7\n");
	CHECK(chmod(at("m000"), 0755) == 0 &&
		      chmod(at("m000/sys"), 0711) == 0 &&
		      chmod(at("m000/sys/wd"), 0711) == 0 &&
		      chmod(at("m000/sys/wd/unreadable"), 0) == 0,
	      "m000 tree modes");
	c.root = ".";
	c.watchdog_bootstatus = "sys/wd/unreadable";
	fflush(stdout);
	pid = fork();
	CHECK(pid >= 0, "fork the uid 65534 child");
	if (pid < 0)
		return;
	if (pid == 0) {
		fails = 0;
		CHECK(chdir(at("m000")) == 0, "child: chdir into m000");
		CHECK(setgroups(0, NULL) == 0, "child: setgroups(0, NULL)");
		CHECK(setgid(NOBODY) == 0, "child: setgid 65534");
		CHECK(setuid(NOBODY) == 0, "child: setuid 65534");
		if (fails == 0) {
			CHECK(getuid() == NOBODY && geteuid() == NOBODY &&
				      getgid() == NOBODY && getegid() == NOBODY &&
				      setuid(0) == -1,
			      "child: the drop to 65534 holds");
			/* The path is reachable, so a refusal is the
			 * file's own mode. */
			CHECK(stat("sys/wd/unreadable", &sb) == 0 &&
				      (sb.st_mode & 0777) == 0,
			      "child: the mode-000 file is reachable");
			mode000_checks(&c);
		}
		fflush(stdout);
		_exit(fails != 0 ? 1 : 0);
	}
	CHECK(waitpid(pid, &st, 0) == pid && WIFEXITED(st) &&
		      WEXITSTATUS(st) == 0,
	      "the mode-000 case as uid 65534 passed");
}

static void test_unreadable(void)
{
	struct hsd_reader_config c = tree_cfg();
	struct hsd_inputs in;
	char text[HSD_RECORD_TEXT_MAX];
	char longname[300];

	/* An open that fails with neither ENOENT nor ENOTDIR (here
	 * ENAMETOOLONG: runs as root too). */
	memset(longname, 'n', sizeof(longname) - 1u);
	longname[sizeof(longname) - 1u] = '\0';
	c.watchdog_bootstatus = longname;
	memset(&in, 0x5a, sizeof(in));
	CHECK(hsd_read_inputs(&c, &in, &B) == -1, "an open error: -1");
	CHECK(B.status[HSD_IN_WATCHDOG_BOOTSTATUS] == HSD_READ_UNREADABLE &&
		      in.watchdog_bootstatus.text == NULL,
	      "an open error is unreadable, no text");
	CHECK(B.status[HSD_IN_LOCKDOWN] == HSD_READ_OK, "others still read");
	CHECK(marked(&c, text, sizeof(text)) == -1 &&
		      strstr(text, "watchdog.state=unreadable\n") != NULL &&
		      strstr(text, "watchdog.state=absent") == NULL &&
		      unreadable_lines(text) == 1 &&
		      strstr(text, "lockdown.state=present\n") != NULL,
	      "an open error: the record says unreadable, not absent");

	if (geteuid() == 0) {
		test_mode000_as_nobody();
		return;
	}
	puts_("sys/wd/unreadable", "7\n");
	CHECK(chmod(at("sys/wd/unreadable"), 0) == 0, "chmod 000");
	c.watchdog_bootstatus = "sys/wd/unreadable";
	mode000_checks(&c);
	CHECK(chmod(at("sys/wd/unreadable"), 0600) == 0, "chmod back");
}

/* Only ok and missing are not faults; each fault status marks exactly its
 * input's record fields unreadable. */
static void test_fault_map(void)
{
	static const struct {
		enum hsd_reader_input in;
		const char *keys[4];
	} map[] = {
		{HSD_IN_KERNEL_LOG,
		 {"sm.lm_boot.state", "sm.lm_shutdown.state", "sm.sys_boot.state",
		  "sm.sys_shutdown.state"}},
		{HSD_IN_WATCHDOG_BOOTSTATUS, {"watchdog.state"}},
		{HSD_IN_ELE_TIMEOUT_COUNT, {"ele.timeout_count.state"}},
		{HSD_IN_ELE_RECOVERY_COUNT, {"ele.recovery_count.state"}},
		{HSD_IN_ELE_CIRCUIT_BREAKER_STATE, {"ele.circuit_breaker_state.state"}},
		{HSD_IN_DMSETUP_STATUS, {"verity.state"}},
		{HSD_IN_LOCKDOWN, {"lockdown.state"}},
		{HSD_IN_CASE_SWITCH, {"case_switch.state"}},
	};
	static const enum hsd_read_status faults[] = {
		HSD_READ_UNREADABLE, HSD_READ_SYMLINK, HSD_READ_NOT_REGULAR,
		HSD_READ_BAD_PATH, HSD_READ_NO_ROOT,
	};
	struct hsd_inputs none;
	struct hsd_record r;
	char text[HSD_RECORD_TEXT_MAX], want[64], what[96];
	size_t i, j, f;
	int nkeys;

	CHECK(!hsd_read_status_fault(HSD_READ_OK), "ok is not a fault");
	CHECK(!hsd_read_status_fault(HSD_READ_MISSING), "missing is not a fault");
	for (f = 0; f < sizeof(faults) / sizeof(faults[0]); f++) {
		snprintf(what, sizeof(what), "%s is a fault",
			 hsd_read_status_name(faults[f]));
		CHECK(hsd_read_status_fault(faults[f]), what);
	}

	memset(&none, 0, sizeof(none));
	CHECK(sizeof(map) / sizeof(map[0]) == HSD_IN_COUNT, "every input mapped");
	for (i = 0; i < sizeof(map) / sizeof(map[0]); i++) {
		for (f = 0; f < sizeof(faults) / sizeof(faults[0]); f++) {
			for (j = 0; j < HSD_IN_COUNT; j++)
				B.status[j] = HSD_READ_OK;
			B.status[map[i].in] = faults[f];
			hsd_detect(&none, &r);
			hsd_reader_mark_faults(&B, &r);
			CHECK(hsd_record_format(&r, text, sizeof(text)) > 0,
			      "formatted");
			nkeys = 0;
			for (j = 0; j < 4 && map[i].keys[j] != NULL; j++) {
				nkeys++;
				snprintf(want, sizeof(want), "%s=unreadable\n",
					 map[i].keys[j]);
				snprintf(what, sizeof(what), "%s %s -> %s",
					 hsd_reader_input_name(map[i].in),
					 hsd_read_status_name(faults[f]), want);
				CHECK(strstr(text, want) != NULL, what);
			}
			snprintf(what, sizeof(what), "%s %s: no other field marked",
				 hsd_reader_input_name(map[i].in),
				 hsd_read_status_name(faults[f]));
			CHECK(unreadable_lines(text) == nkeys, what);
		}
		/* Missing stays absent. */
		B.status[map[i].in] = HSD_READ_MISSING;
		hsd_detect(&none, &r);
		hsd_reader_mark_faults(&B, &r);
		CHECK(hsd_record_format(&r, text, sizeof(text)) > 0 &&
			      strcmp(text, golden_absent) == 0,
		      "missing: the all-absent golden record");
	}
	CHECK(strcmp(hsd_state_name(HSD_UNREADABLE), "unreadable") == 0,
	      "state name unreadable");
}

static void test_overlong(void)
{
	struct hsd_reader_config c = tree_cfg();
	struct hsd_record r;
	char text[HSD_RECORD_TEXT_MAX];
	static const char line[] = "SYS Boot reason: por, origin: 0, errid: 0\n";
	static const char dmline[] = "rootfs: 0 1 verity V\n";
	size_t n, l;

	/* A value of exactly HSD_VALUE_TEXT_MAX bytes is read whole. */
	memset(big, '0', HSD_VALUE_TEXT_MAX);
	big[HSD_VALUE_TEXT_MAX - 2] = '7';
	big[HSD_VALUE_TEXT_MAX - 1] = '\n';
	put("sys/wd/bootstatus", big, HSD_VALUE_TEXT_MAX);
	/* One valid value, then more: the prefix would parse; the whole must
	 * not. */
	memset(big, '0', HSD_LINE_MAX);
	memcpy(big + HSD_LINE_MAX, "\n5\n", 3);
	put("sys/ele_stats/timeout_count", big, HSD_LINE_MAX + 3);
	put("sys/case/value", "0\n1\n", 4);
	put("sys/lockdown", big, 0);

	/* Kernel log: a valid line inside the bound, the file one byte over. */
	memset(big, '\n', HSD_KERNEL_LOG_MAX + 1);
	memcpy(big, line, sizeof(line) - 1);
	put("run/kernel-log", big, HSD_KERNEL_LOG_MAX + 1);

	/* dmsetup: whole valid lines past the bound. */
	l = sizeof(dmline) - 1;
	for (n = 0; n <= HSD_DMSETUP_MAX; n += l)
		memcpy(big + n, dmline, l);
	put("run/dmsetup-status", big, n);

	CHECK(record(&c, &r, text, sizeof(text)) == HSD_IN_COUNT, "all read");
	CHECK(B.status[HSD_IN_WATCHDOG_BOOTSTATUS] == HSD_READ_OK &&
		      r.watchdog_bootstatus.state == HSD_PRESENT &&
		      r.watchdog_bootstatus.value == 7,
	      "value at the bound is present");
	CHECK(r.ele_timeout_count.state == HSD_MALFORMED,
	      "value over the bound is malformed, not cut");
	CHECK(r.case_switch.state == HSD_MALFORMED, "two case switch lines");
	CHECK(r.lockdown.state == HSD_MALFORMED, "empty lockdown file");
	CHECK(r.sm_sys_boot.state == HSD_MALFORMED &&
		      r.sm_lm_shutdown.state == HSD_MALFORMED,
	      "kernel log over the bound is malformed, not cut");
	CHECK(r.verity.state == HSD_MALFORMED,
	      "dmsetup over the bound is malformed, not cut");

	/* At exactly the bound, the kernel log is parsed. */
	memset(big, '\n', HSD_KERNEL_LOG_MAX);
	memcpy(big + HSD_KERNEL_LOG_MAX - (sizeof(line) - 1), line,
	       sizeof(line) - 1);
	put("run/kernel-log", big, HSD_KERNEL_LOG_MAX);
	record(&c, &r, text, sizeof(text));
	CHECK(r.sm_sys_boot.state == HSD_PRESENT, "kernel log at the bound");
	write_full_tree();
}

static void test_malformed(void)
{
	struct hsd_reader_config c = tree_cfg();
	struct hsd_record r;
	char text[HSD_RECORD_TEXT_MAX];

	puts_("sys/wd/bootstatus", "card\n");
	puts_("sys/lockdown", "none [integrity] secret\n");
	record(&c, &r, text, sizeof(text));
	CHECK(B.status[HSD_IN_WATCHDOG_BOOTSTATUS] == HSD_READ_OK &&
		      r.watchdog_bootstatus.state == HSD_MALFORMED,
	      "malformed watchdog text reaches the parser");
	CHECK(r.lockdown.state == HSD_MALFORMED, "malformed lockdown");
	write_full_tree();
}

static void test_case_switch(void)
{
	static const struct {
		const char *text;
		enum hsd_state state;
		uint32_t level;
	} cases[] = {
		{"0\n", HSD_PRESENT, 0}, {"1\n", HSD_PRESENT, 1},
		{"0", HSD_PRESENT, 0},   {"1", HSD_PRESENT, 1},
		{"2\n", HSD_MALFORMED, 0}, {"", HSD_MALFORMED, 0},
	};
	struct hsd_reader_config c = tree_cfg();
	struct hsd_record r;
	char text[HSD_RECORD_TEXT_MAX];
	size_t i;

	for (i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		puts_("sys/case/value", cases[i].text);
		record(&c, &r, text, sizeof(text));
		CHECK(B.status[HSD_IN_CASE_SWITCH] == HSD_READ_OK &&
			      r.case_switch.state == cases[i].state &&
			      r.case_switch.value == cases[i].level &&
			      r.case_switch.trust == HSD_TRUST_A55,
		      cases[i].text);
	}

	/* The default configuration reads the level the collector writes. */
	{
		struct hsd_reader_config d = HSD_READER_CONFIG_DEFAULT;

		d.root = root;
		mkd("run/hsd-a55");
		puts_("run/hsd-a55/case-switch", "0\n");
		CHECK(record(&d, &r, text, sizeof(text)) >= 0, "default read");
		CHECK(B.status[HSD_IN_CASE_SWITCH] == HSD_READ_OK &&
			      r.case_switch.state == HSD_PRESENT &&
			      r.case_switch.value == 0,
		      "default path reads run/hsd-a55/case-switch");
		CHECK(unlink(at("run/hsd-a55/case-switch")) == 0 &&
			      rmdir(at("run/hsd-a55")) == 0,
		      "default case switch file removed");
	}
	write_full_tree();
}

static void test_refused(void)
{
	static const char *const bad[] = {
		"..", "../sys/lockdown", "sys/../sys/lockdown", "sys/..",
		"/sys/lockdown", "", NULL,
	};
	struct hsd_reader_config c = tree_cfg();
	struct hsd_inputs in;
	char text[HSD_RECORD_TEXT_MAX];
	size_t i;

	/* A symlink as the last component is refused, even to a good file:
	 * every refusal is a fault, never absent. */
	CHECK(symlink("bootstatus", at("sys/wd/link")) == 0, "symlink made");
	c.watchdog_bootstatus = "sys/wd/link";
	CHECK(hsd_read_inputs(&c, &in, &B) == -1, "symlink: a fault, -1");
	CHECK(B.status[HSD_IN_WATCHDOG_BOOTSTATUS] == HSD_READ_SYMLINK &&
		      in.watchdog_bootstatus.text == NULL,
	      "symlink refused, no text");
	CHECK(marked(&c, text, sizeof(text)) == -1 &&
		      strstr(text, "watchdog.state=unreadable\n") != NULL &&
		      unreadable_lines(text) == 1,
	      "symlink: the record says unreadable, not absent");
	c.watchdog_bootstatus = "sys/wd/bootstatus";

	for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
		c.lockdown = bad[i];
		CHECK(hsd_read_inputs(&c, &in, &B) == -1,
		      bad[i] ? bad[i] : "NULL path");
		CHECK(B.status[HSD_IN_LOCKDOWN] == HSD_READ_BAD_PATH &&
			      in.lockdown.text == NULL,
		      bad[i] ? bad[i] : "NULL path");
		CHECK(marked(&c, text, sizeof(text)) == -1 &&
			      strstr(text, "lockdown.state=unreadable\n") != NULL,
		      "bad path: the record says unreadable");
	}
	/* ".." only as a whole component: "..x" is a name. */
	puts_("sys/..x", "[none]\n");
	c.lockdown = "sys/..x";
	hsd_read_inputs(&c, &in, &B);
	CHECK(B.status[HSD_IN_LOCKDOWN] == HSD_READ_OK, "'..x' is a file name");

	/* Not regular: a directory and a FIFO (which must not block). */
	c.lockdown = "sys";
	c.case_switch = "run/fifo";
	CHECK(mkfifo(at("run/fifo"), 0600) == 0, "fifo made");
	CHECK(hsd_read_inputs(&c, &in, &B) == -1, "not regular: a fault, -1");
	CHECK(B.status[HSD_IN_LOCKDOWN] == HSD_READ_NOT_REGULAR &&
		      in.lockdown.text == NULL,
	      "directory refused");
	CHECK(B.status[HSD_IN_CASE_SWITCH] == HSD_READ_NOT_REGULAR &&
		      in.case_switch.text == NULL,
	      "FIFO refused without blocking");
	CHECK(marked(&c, text, sizeof(text)) == -1 &&
		      strstr(text, "lockdown.state=unreadable\n") != NULL &&
		      strstr(text, "case_switch.state=unreadable\n") != NULL &&
		      unreadable_lines(text) == 2,
	      "not regular: the record says unreadable, not absent");
}

static void test_no_root(void)
{
	struct hsd_reader_config c = tree_cfg();
	struct hsd_inputs in;
	char missing[4096];

	snprintf(missing, sizeof(missing), "%s/no-such-root", root);
	c.root = missing;
	memset(&in, 0x5a, sizeof(in));
	CHECK(hsd_read_inputs(&c, &in, &B) == -1, "missing root: -1");
	CHECK(all_status(HSD_READ_NO_ROOT) && all_absent(&in),
	      "missing root: no-root, no text");
	{
		char text[HSD_RECORD_TEXT_MAX];

		CHECK(marked(&c, text, sizeof(text)) == -1 &&
			      unreadable_lines(text) == 11 &&
			      strstr(text, "=absent") == NULL,
		      "missing root: every field unreadable, none absent");
	}
	c.root = NULL;
	CHECK(hsd_read_inputs(&c, &in, &B) == -1 && all_absent(&in), "NULL root");
	c.root = at("sys/lockdown");
	CHECK(hsd_read_inputs(&c, &in, &B) == -1, "root that is a file");

	CHECK(strcmp(hsd_read_status_name(HSD_READ_OK), "ok") == 0 &&
		      strcmp(hsd_read_status_name(HSD_READ_MISSING), "missing") == 0 &&
		      strcmp(hsd_read_status_name(HSD_READ_UNREADABLE),
			     "unreadable") == 0 &&
		      strcmp(hsd_read_status_name(HSD_READ_SYMLINK), "symlink") == 0 &&
		      strcmp(hsd_read_status_name(HSD_READ_NOT_REGULAR),
			     "not-regular") == 0 &&
		      strcmp(hsd_read_status_name(HSD_READ_BAD_PATH), "bad-path") == 0 &&
		      strcmp(hsd_read_status_name(HSD_READ_NO_ROOT), "no-root") == 0,
	      "status names");
}

int main(int argc, char **argv)
{
	if (argc != 2) {
		fprintf(stderr, "usage: reader_test <empty directory>\n");
		return 2;
	}
	root = argv[1];
	mkd("run");
	mkd("sys");
	mkd("sys/wd");
	mkd("sys/ele_stats");
	mkd("sys/case");
	if (fails) {
		printf("FAIL cannot build the fake tree under %s\n", root);
		return 1;
	}
	test_present_and_e2e();
	test_absent();
	test_unreadable();
	test_fault_map();
	test_overlong();
	test_malformed();
	test_case_switch();
	test_refused();
	test_no_root();
	if (fails) {
		printf("FAIL %d of %d checks\n", fails, checks);
		return 1;
	}
	printf("reader_test: %d checks, all passed\n", checks);
	return 0;
}
