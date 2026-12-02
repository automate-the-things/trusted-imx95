#!/usr/bin/env python3
"""Offline check that the IMA policy parses under the pinned kernel's rule grammar.

Issue #346, part of the ima-policy-check doc, on the IMA log of #284.
It reads the policy file and the kernel config fragment only; it changes
neither and loads nothing into a kernel. the ima-policy-check doc
gives the sources, the checks and the grammar entries left unsettled.

The grammar below comes from linux-imx tag lf-6.18.37-2.1.0, commit
6e694eda40aabd6671fca82b5416dbd76beeebb9. Cites name a file and a function or symbol in it at that commit:
  ima_policy.c = security/integrity/ima/ima_policy.c
  ima_template.c = security/integrity/ima/ima_template.c
  ima.h = security/integrity/ima/ima.h
  Kconfig = security/integrity/ima/Kconfig
  the ABI = Documentation/ABI/testing/ima_policy
  hash_info.c = lib/crypto/hash_info.c
Only keyword, value, template, algorithm and config symbol names are taken
from those files.

Output lines are "PASS|FAIL|INFO <check> <line>: <detail>"; the last line is
"SUMMARY ima-policy-check: PASS|FAIL". Exit 0 on pass, 1 on any FAIL, 2 on a
usage error or a file it cannot read.
"""

import argparse
import os
import re
import sys

POLICY = "platform-image/recipes-security/ima/files/ima-policy"
KCONFIG = "platform-image/recipes-kernel/linux/files/ima.cfg"

# Actions: the ABI "action:" line; the Opt_measure..Opt_dont_hash cases of
# ima_parse_rule and enum policy_opt (ima_policy.c). A second action in one rule
# is refused (each action case of ima_parse_rule); a rule with none is refused by
# ima_validate_rule (ima_policy.c, action UNKNOWN).
ACTIONS = ("measure", "dont_measure", "appraise", "dont_appraise", "audit", "hash", "dont_hash")

# func= values the parser takes (Opt_func case of ima_parse_rule; the ABI "func:"
# line). PATH_CHECK is an alias of FILE_CHECK and FILE_MMAP of MMAP_CHECK (same
# case). KEY_CHECK only when CONFIG_IMA_MEASURE_ASYMMETRIC_KEYS is on (same case;
# that symbol in Kconfig).
FUNCS = {
    "FILE_CHECK": "FILE_CHECK", "PATH_CHECK": "FILE_CHECK",
    "MODULE_CHECK": "MODULE_CHECK", "FIRMWARE_CHECK": "FIRMWARE_CHECK",
    "FILE_MMAP": "MMAP_CHECK", "MMAP_CHECK": "MMAP_CHECK",
    "MMAP_CHECK_REQPROT": "MMAP_CHECK_REQPROT", "BPRM_CHECK": "BPRM_CHECK",
    "CREDS_CHECK": "CREDS_CHECK", "KEXEC_KERNEL_CHECK": "KEXEC_KERNEL_CHECK",
    "KEXEC_INITRAMFS_CHECK": "KEXEC_INITRAMFS_CHECK", "POLICY_CHECK": "POLICY_CHECK",
    "KEXEC_CMDLINE": "KEXEC_CMDLINE", "KEY_CHECK": "KEY_CHECK",
    "CRITICAL_DATA": "CRITICAL_DATA", "SETXATTR_CHECK": "SETXATTR_CHECK",
}

# mask= values, each with an optional "^" prefix (Opt_mask case of
# ima_parse_rule; the ABI "mask:" line).
MASKS = ("MAY_EXEC", "MAY_WRITE", "MAY_READ", "MAY_APPEND")

# appraise_type= values and the rule flags each sets (Opt_appraise_type case
# of ima_parse_rule; the ABI "appraise_type:" lines). "imasig|modsig" needs
# CONFIG_IMA_APPRAISE_MODSIG (same case; that symbol in Kconfig).
APPRAISE_TYPES = {
    "imasig": {"DIGSIG", "BLACKLIST"},
    "sigv3": {"DIGSIG", "BLACKLIST"},
    "imasig|modsig": {"DIGSIG", "MODSIG", "BLACKLIST"},
}

# appraise_algos= is a ","-separated list; ima_parse_appraise_algos (ima_policy.c)
# refuses the rule on an item that is not exactly one of these names, an empty
# item included (match_string on hash_algo_name, hash_info.c). It also refuses an
# algorithm the running kernel lacks (crypto_has_alg), which is not checked here.
HASH_ALGOS = ("md4", "md5", "sha1", "rmd160", "sha256", "sha384", "sha512", "sha224",
              "rmd128", "rmd256", "rmd320", "wp256", "wp384", "wp512", "tgr128", "tgr160",
              "tgr192", "sm3", "streebog256", "streebog512", "sha3-256", "sha3-384",
              "sha3-512")

# template= takes a defined template by name or by format (lookup_template_desc,
# ima_template.c): the built-in ones in builtin_templates, name -> format (the
# "ima" pair is IMA_TEMPLATE_IMA_NAME and IMA_TEMPLATE_IMA_FMT, ima.h). The
# placeholder entry takes its format from the ima_template_fmt= boot parameter;
# this check does not read the kernel command line and refuses such a format.
TEMPLATES = {
    "ima": "d|n",
    "ima-ng": "d-ng|n-ng",
    "ima-sig": "d-ng|n-ng|sig",
    "ima-ngv2": "d-ngv2|n-ng",
    "ima-sigv2": "d-ngv2|n-ng|sig",
    "ima-buf": "d-ng|n-ng|buf",
    "ima-modsig": "d-ng|n-ng|sig|d-modsig|modsig",
    "evm-sig": "d-ng|n-ng|evmsig|xattrnames|xattrlengths|xattrvalues|iuid|igid|imode",
}

# Option keywords: keyword -> (operators, value kind, rule flag, duplicate slot).
# Keyword spellings: the ABI and the policy_tokens table (ima_policy.c); the "<"
# and ">" forms: the Opt_*_gt and Opt_*_lt members of enum policy_opt and
# ima_log_string_op (ima_policy.c); a value is required after the operator
# (match_one "%s", lib/parser.c).
# Duplicate slots: the parser refuses a second option that fills the same slot
# (each case's "already set" test in ima_parse_rule; ima_lsm_rule_init). uid
# and euid share one slot, gid and egid another. Slot None: the parser takes the
# option again. "fsmagic" and "fsuuid" are refused again only when the first
# value was not zero or the null UUID (their cases).
OPTIONS = {
    "func": ("=", "func", "FUNC", "func"),
    "mask": ("=", "mask", "MASK", "mask"),
    "fsmagic": ("=", "hex", "FSMAGIC", "fsmagic"),
    "fsname": ("=", "str", "FSNAME", None),
    "fsuuid": ("=", "uuid", "FSUUID", "fsuuid"),
    "uid": ("=<>", "id", "UID", "uid"),
    "euid": ("=<>", "id", "EUID", "uid"),
    "gid": ("=<>", "id", "GID", "gid"),
    "egid": ("=<>", "id", "EGID", "gid"),
    "fowner": ("=<>", "id", "FOWNER", "fowner"),
    "fgroup": ("=<>", "id", "FGROUP", "fgroup"),
    "obj_user": ("=", "lsm", None, "obj_user"),
    "obj_role": ("=", "lsm", None, "obj_role"),
    "obj_type": ("=", "lsm", None, "obj_type"),
    "subj_user": ("=", "lsm", None, "subj_user"),
    "subj_role": ("=", "lsm", None, "subj_role"),
    "subj_type": ("=", "lsm", None, "subj_type"),
    "digest_type": ("=", "digest", "VERITY", None),
    "appraise_type": ("=", "appraise_type", None, None),
    "appraise_flag": ("=", "deprecated", None, None),
    "appraise_algos": ("=", "algos", "ALGOS", "appraise_algos"),
    "pcr": ("=", "pcr", "PCR", None),
    "template": ("=", "template", None, "template"),
    "keyrings": ("=", "list", "KEYRINGS", "keyrings"),
    "label": ("=", "list", "LABEL", "label"),
}
# permit_directio takes no value (Opt_permit_directio case of ima_parse_rule; the
# ABI "option:" line).
FLAG_WORDS = {"permit_directio": "DIRECTIO"}

# Rule flags each func= group takes (ima_validate_rule, ima_policy.c). A func
# outside every group (none here) and a flag outside its group's set refuse the rule.
_FILE = {"FUNC", "MASK", "FSMAGIC", "UID", "FOWNER", "FSUUID", "INMASK", "EUID", "PCR",
         "FSNAME", "GID", "EGID", "FGROUP", "DIGSIG", "DIRECTIO", "ALGOS", "BLACKLIST",
         "VERITY"}
_KEXEC = (_FILE - {"VERITY"}) | {"MODSIG"}
GROUPS = {
    None: _FILE, "FILE_CHECK": _FILE, "MMAP_CHECK": _FILE, "MMAP_CHECK_REQPROT": _FILE,
    "BPRM_CHECK": _FILE, "CREDS_CHECK": _FILE, "FIRMWARE_CHECK": _FILE, "POLICY_CHECK": _FILE,
    "MODULE_CHECK": _KEXEC, "KEXEC_KERNEL_CHECK": _KEXEC, "KEXEC_INITRAMFS_CHECK": _KEXEC,
    "KEXEC_CMDLINE": {"FUNC", "FSMAGIC", "UID", "FOWNER", "FSUUID", "EUID", "PCR", "FSNAME",
                      "GID", "EGID", "FGROUP"},
    "KEY_CHECK": {"FUNC", "UID", "GID", "PCR", "KEYRINGS"},
    "CRITICAL_DATA": {"FUNC", "UID", "GID", "PCR", "LABEL"},
    "SETXATTR_CHECK": {"FUNC", "ALGOS"},
}
# func= values whose rule is measure or dont_measure only, and which take no
# LSM condition (ima_validate_rule, ima_policy.c).
MEASURE_ONLY_FUNCS = ("KEXEC_CMDLINE", "KEY_CHECK", "CRITICAL_DATA")
NO_LSM_FUNCS = ("KEY_CHECK", "CRITICAL_DATA")

# Config symbols an option or value needs: symbol -> (Kconfig cite, the symbols
# it depends on, all of which have to be on). Every IMA symbol is inside
# "if IMA" (Kconfig).
# The config symbols the policy needs, as security/integrity/ima/Kconfig defines
# them: (has a prompt, default, dependencies). The IMA symbols sit inside
# "if IMA". Dependencies are clauses that must all hold; a clause holds when
# any one of its (symbol, needs exactly y) pairs is on. Kconfig gives a symbol
# that the fragment leaves unset its default, and gives a symbol with no prompt
# its default whatever the fragment says, once its dependencies hold. Symbols
# outside this table come from the base config when the fragment leaves them
# unset, so the check cannot settle them.
KSYMS = {
    "IMA": (True, "n", ()),
    "IMA_APPRAISE": (True, "n", ((("IMA", False),),)),
    "IMA_APPRAISE_MODSIG": (True, "n", ((("IMA", False),), (("IMA_APPRAISE", False),),
                                        (("INTEGRITY_ASYMMETRIC_KEYS", False),))),
    "IMA_MEASURE_ASYMMETRIC_KEYS": (False, "y", ((("IMA", False),),
                                                 (("ASYMMETRIC_PUBLIC_KEY_SUBTYPE", True),))),
    # Without it ima_filter_rule_init is a stub that fails (ima.h), and the
    # first policy written refuses the rule (ima_lsm_rule_init, ima_policy.c).
    "IMA_LSM_RULES": (False, "y", ((("IMA", False),), (("AUDIT", False),),
                                   (("SECURITY_SELINUX", False), ("SECURITY_SMACK", False),
                                    ("SECURITY_APPARMOR", False)))),
}
NEEDS_FUNC = {"KEY_CHECK": "IMA_MEASURE_ASYMMETRIC_KEYS"}
NEEDS_OPTION = {"keyrings": "IMA_MEASURE_ASYMMETRIC_KEYS",
                "obj_user": "IMA_LSM_RULES", "obj_role": "IMA_LSM_RULES",
                "obj_type": "IMA_LSM_RULES", "subj_user": "IMA_LSM_RULES",
                "subj_role": "IMA_LSM_RULES", "subj_type": "IMA_LSM_RULES"}
NEEDS_VALUE = {("appraise_type", "imasig|modsig"): "IMA_APPRAISE_MODSIG"}

UUID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
NULL_UUID = "00000000-0000-0000-0000-000000000000"
# uid_t and gid_t are 32 bits and (uid_t)-1 is the invalid id the parser refuses
# (uid_valid / gid_valid tests in the uid, gid, fowner and fgroup cases of
# ima_parse_rule).
ID_MAX = 0xFFFFFFFE
ULONG_MAX = 0xFFFFFFFFFFFFFFFF  # unsigned long on arm64, kstrtoul
# pcr= is read by kstrtoint base 10, which takes one leading "+" or "-", then
# refused when INVALID_PCR (a macro in ima_policy.c) holds: below 0, or not below
# the bit width of measured_pcrs in struct ima_iint_cache (ima.h), an unsigned
# long, 64 bits on arm64. So the index is 0 to 63, and "+10" is PCR 10.
PCR_MAX = 63


def kstrtoul(text, base):
    """The value kstrtoul takes: an optional "+", for base 16 an optional "0x",
    then digits only (_parse_integer_fixup_radix and kstrtoull, lib/kstrtox.c).
    None when it refuses."""
    s = text[1:] if text.startswith("+") else text
    if base == 16 and s[:2].lower() == "0x":
        s = s[2:]
    digits = "0123456789abcdefABCDEF" if base == 16 else "0123456789"
    if not s or any(c not in digits for c in s):
        return None
    v = int(s, base)
    return v if v <= ULONG_MAX else None


def kstrtoint(text):
    """kstrtoint base 10: an optional sign, digits, within int (kstrtoint and
    kstrtoll, lib/kstrtox.c)."""
    m = re.fullmatch(r"[+-]?[0-9]+", text)
    if not m:
        return None
    v = int(text)
    return v if -2**31 <= v < 2**31 else None


def read_kconfig(lines):
    """CONFIG_X=v and "# CONFIG_X is not set" lines -> {X: value}; "n" for off."""
    cfg = {}
    for line in lines:
        line = line.strip()
        m = re.fullmatch(r"# CONFIG_(\w+) is not set", line)
        if m:
            cfg[m.group(1)] = "n"
            continue
        m = re.fullmatch(r"CONFIG_(\w+)=(.*)", line)
        if m:
            cfg[m.group(1)] = m.group(2)
    return cfg


def kval(cfg, sym, exact=False):
    """("y"|"n"|"?", why): the symbol in a kernel built with the fragment, "?"
    when the base config decides. why says what turns it off or leaves it open.
    exact: only =y counts (a "depends on X=y" line); otherwise m counts as on."""
    v = cfg.get(sym)
    if sym not in KSYMS:
        if v is None:
            return "?", f"the fragment does not set CONFIG_{sym}"
        if v == "n":
            return "n", f"the fragment turns CONFIG_{sym} off"
        if exact and v != "y":
            return "n", f"the fragment sets CONFIG_{sym}={v}, and only =y counts"
        return "y", ""
    prompt, default, deps = KSYMS[sym]
    unknown = ""
    for clause in deps:
        got = [(d, kval(cfg, d, ex)) for d, ex in clause]
        if any(s == "y" for _, (s, _) in got):
            continue
        names = ", ".join(f"CONFIG_{d}" for d, _ in got)
        if all(s == "n" for _, (s, _) in got):
            if len(got) == 1:
                return "n", f"CONFIG_{sym} depends on CONFIG_{got[0][0]}: {got[0][1][1]}"
            return "n", f"CONFIG_{sym} depends on one of {names}, and each is off"
        if not unknown:
            unknown = (f"the fragment turns none of {names} on" if len(got) > 1
                       else got[0][1][1])
    if prompt and v is not None:
        own, why = ("n" if v == "n" else "y"), f"the fragment turns CONFIG_{sym} off"
    else:
        own, why = default, f"the fragment does not set CONFIG_{sym}, whose Kconfig default is n"
    if own == "n":
        return "n", why
    return ("?", unknown) if unknown else ("y", "")


def split_rule(line):
    """Tokens as the kernel splits them: ima_parse_add_rule takes one line and
    skips leading spaces and tabs, a "#" line and an empty line (ima_policy.c);
    ima_parse_rule splits on space and tab, skips empty tokens and stops at a
    token that starts with "#" (ima_policy.c). Other whitespace is not a separator."""
    body = line.lstrip(" \t")
    if not body or body.startswith("#"):
        return []
    toks = []
    for t in re.split(r"[ \t]", body):
        if t.startswith("#"):
            break
        if t:
            toks.append(t)
    return toks


def match_option(tok):
    """(keyword, operator, value) for a token the table knows, else None."""
    if tok in FLAG_WORDS:
        return tok, "", ""
    m = re.match(r"([a-z_]+)([=<>])(.*)", tok, re.S)
    if not m or m.group(1) not in OPTIONS or m.group(2) not in OPTIONS[m.group(1)][0]:
        return None
    return m.group(1), m.group(2), m.group(3)


class Report:
    def __init__(self):
        self.failed = False

    def out(self, kind, check, line, detail):
        if kind == "FAIL":
            self.failed = True
        print(f"{kind} {check} {line}: {detail}")


def check_value(r, n, key, op, val, rule):
    """The option check for one keyword=value; returns the flags it sets or None."""
    tok = f"{key}{op}{val}"
    kind = OPTIONS[key][1] if key in OPTIONS else "flag"
    flag = OPTIONS[key][2] if key in OPTIONS else FLAG_WORDS[key]
    if kind == "flag":
        return {flag}
    if val == "":
        r.out("FAIL", "option", n, f"'{tok}' has no value (the kernel's token table needs one)")
        return None
    if kind == "func":
        if val not in FUNCS:
            r.out("FAIL", "option", n, f"unknown func= value '{val}'")
            return None
        rule["func"] = FUNCS[val]
        rule["func_word"] = val
    elif kind == "mask":
        if val.lstrip("^") not in MASKS or val.count("^") > 1 or ("^" in val and val[0] != "^"):
            r.out("FAIL", "option", n, f"unknown mask= value '{val}'")
            return None
        return {"INMASK" if val.startswith("^") else "MASK"}
    elif kind == "hex":
        v = kstrtoul(val, 16)
        if v is None:
            r.out("FAIL", "option", n, f"{key}= value '{val}' is not a hex number kstrtoul takes")
            return None
        rule.setdefault("values", {})[key] = v
    elif kind == "uuid":
        if not UUID_RE.match(val):
            r.out("FAIL", "option", n, f"fsuuid= value '{val}' is not a UUID uuid_parse takes "
                  "(8-4-4-4-12 hex digits; uuid_parse, lib/uuid.c)")
            return None
        if len(val) > 36:
            r.out("INFO", "option", n, f"fsuuid= value '{val}': the kernel reads the first 36 "
                  "characters and ignores the rest (uuid_parse, lib/uuid.c)")
        rule.setdefault("values", {})[key] = val[:36].lower()
    elif kind == "id":
        v = kstrtoul(val, 10)
        if v is None or v > ID_MAX:
            r.out("FAIL", "option", n, f"{key}{op} value '{val}' is not a decimal id from 0 to {ID_MAX}")
            return None
    elif kind == "pcr":
        v = kstrtoint(val)
        if v is None or not 0 <= v <= PCR_MAX:
            r.out("FAIL", "option", n, f"pcr= value '{val}' is not a decimal PCR index from 0 to "
                  f"{PCR_MAX} (kstrtoint base 10, then INVALID_PCR, ima_policy.c)")
            return None
        rule["pcr"] = v
    elif kind == "digest":
        if val != "verity":
            r.out("FAIL", "option", n, f"unknown digest_type= value '{val}'")
            return None
        if "DIGSIG" in rule["flags"]:
            r.out("FAIL", "option", n, "digest_type= after appraise_type= is refused (Opt_digest_type)")
            return None
    elif kind == "appraise_type":
        if val not in APPRAISE_TYPES:
            r.out("FAIL", "option", n, f"unknown appraise_type= value '{val}'")
            return None
        verity = "VERITY" in rule["flags"]
        if val == "sigv3" and not verity:
            r.out("FAIL", "option", n, "appraise_type=sigv3 needs digest_type=verity before it")
            return None
        if val != "sigv3" and verity:
            r.out("FAIL", "option", n, f"appraise_type={val} after digest_type=verity is refused")
            return None
        return set(APPRAISE_TYPES[val])
    elif kind == "deprecated":
        # Stricter than the kernel: the Opt_appraise_flag case of ima_parse_rule
        # logs the value and sets no flag (the ABI marks the option deprecated:
        # every appraisal checks the blacklist), so the kernel takes it on any
        # action with any value and the rule does not do what it says.
        r.out("FAIL", "option", n, f"{tok}: appraise_flag= is deprecated and the kernel ignores "
              "it (Opt_appraise_flag sets no flag); drop it (appraise_type= sets the "
              "blacklist check on appraise rules)")
        return None
    elif kind == "list":
        if "" in val.split("|"):
            r.out("FAIL", "option", n, f"{key}= value '{val}' has an empty item between '|' "
                  "(ima_alloc_rule_opt_list refuses it)")
            return None
    elif kind == "algos":
        bad = [a for a in val.split(",") if a not in HASH_ALGOS]
        if bad:
            r.out("FAIL", "option", n, f"appraise_algos= value '{val}' has an item that is not a "
                  f"hash algorithm name: {', '.join(repr(a) for a in bad)} "
                  "(ima_parse_appraise_algos, hash_algo_name)")
            return None
        r.out("INFO", "option", n, f"{tok}: whether the running kernel has each algorithm "
              "(crypto_has_alg) is not checked offline")
    elif kind == "template":
        if val not in TEMPLATES and val not in TEMPLATES.values():
            r.out("FAIL", "option", n, f"template= value '{val}' is neither a built-in template "
                  "name nor a built-in format (lookup_template_desc, ima_template.c)")
            return None
    elif kind == "lsm":
        r.out("INFO", "option", n, f"{tok}: whether the running LSM knows the label is not checked "
              "offline; on the first policy written an unknown label refuses the rule "
              "(ima_lsm_rule_init, ima_policy.c)")
    return {flag} if flag else set()


def check_rule(r, n, toks, cfg):
    rule = {"flags": set(), "func": None, "func_word": None, "action": None, "values": {}}
    canon = []
    slots = {}
    first = True
    for tok in toks:
        if tok in ACTIONS:
            if rule["action"]:
                r.out("FAIL", "action", n, f"second action '{tok}' after '{rule['action']}'")
            else:
                rule["action"] = tok
                if not first:
                    r.out("INFO", "action", n, f"action '{tok}' is not the first word (the kernel takes it)")
            canon.insert(0, tok)
            first = False
            continue
        opt = match_option(tok)
        if opt is None:
            if first and not re.search(r"[=<>]", tok):
                r.out("FAIL", "action", n, f"unknown action '{tok}'")
            else:
                word = re.split(r"[=<>]", tok, maxsplit=1)[0]
                r.out("FAIL", "option", n, f"unknown keyword '{word}' in '{tok}'")
            first = False
            canon.append(tok)
            continue
        first = False
        key, op, val = opt
        canon.append(tok)
        if key == "template" and rule["action"] != "measure":
            r.out("FAIL", "action-option", n, "template= is taken only after a measure action "
                  "(Opt_template)")
        slot = OPTIONS[key][3] if key in OPTIONS else None
        prev = slots.get(slot) if slot else None
        if prev is not None:
            refused = True
            if key == "fsmagic":
                refused = rule["values"].get("fsmagic", 1) != 0
            if key == "fsuuid":
                refused = rule["values"].get("fsuuid") != NULL_UUID
            if refused:
                what = "given twice" if prev == key else f"after {prev}= (one slot per rule)"
                r.out("FAIL", "duplicate", n, f"{key}{op} {what}")
        flags = check_value(r, n, key, op, val, rule)
        if flags is None:
            continue
        if slot:
            slots[slot] = key
        rule["flags"] |= flags
        rule.setdefault("tokens", {}).update({f: tok for f in flags})
        sym = NEEDS_OPTION.get(key) or NEEDS_VALUE.get((key, val))
        if key == "func":
            sym = NEEDS_FUNC.get(val)
        if sym:
            check_symbol(r, n, cfg, sym, tok)
        if key in OPTIONS and OPTIONS[key][1] == "lsm":
            rule["lsm"] = tok
    if rule["action"] is None and not any(t for t in toks if t not in ACTIONS and
                                          not match_option(t) and not re.search(r"[=<>]", t)):
        r.out("FAIL", "action", n, "no action: ima_validate_rule refuses a rule without one")
    check_action_options(r, n, rule, cfg)
    r.out("INFO", "summary", n, " ".join(canon))


def check_symbol(r, n, cfg, sym, tok):
    cite = f"Kconfig {sym}"
    state, why = kval(cfg, sym)
    if state == "n":
        r.out("FAIL", "kconfig", n, f"{tok} needs CONFIG_{sym}, which is off: {why} ({cite})")
    elif state == "?":
        r.out("INFO", "kconfig", n, f"{tok} needs CONFIG_{sym}, which the base config decides: "
              f"{why} ({cite})")
    if not KSYMS[sym][0] and sym in cfg:
        r.out("INFO", "kconfig", n, f"the fragment's CONFIG_{sym} line has no effect: the "
              f"symbol has no prompt, so Kconfig sets it from its dependencies ({cite})")


def check_action_options(r, n, rule, cfg):
    """ima_validate_rule (ima_policy.c): the rule's flags against its action and func."""
    action, flags, func = rule["action"], rule["flags"], rule["func"]
    toks = rule.get("tokens", {})
    if action is None:
        return
    if action != "measure" and "PCR" in flags:
        r.out("FAIL", "action-option", n, f"{toks['PCR']} is refused on a {action} rule (measure only)")
    for f in ("DIGSIG", "MODSIG", "BLACKLIST", "ALGOS"):
        if action != "appraise" and f in flags:
            r.out("FAIL", "action-option", n, f"{toks[f]} is refused on a {action} rule (appraise only)")
            break
    allowed = GROUPS[func]
    for f in sorted(flags - allowed):
        r.out("FAIL", "action-option", n, f"{toks[f]} is refused with func={rule['func_word'] or 'none'}")
    if func in MEASURE_ONLY_FUNCS and action not in ("measure", "dont_measure"):
        r.out("FAIL", "action-option", n, f"func={rule['func_word']} is refused on a {action} rule")
    if func in NO_LSM_FUNCS and rule.get("lsm"):
        r.out("FAIL", "action-option", n, f"{rule['lsm']} is refused with func={rule['func_word']}")
    if func == "SETXATTR_CHECK":
        if action != "appraise":
            r.out("FAIL", "action-option", n, f"func=SETXATTR_CHECK is refused on a {action} rule")
        if "ALGOS" not in flags:
            r.out("FAIL", "action-option", n, "func=SETXATTR_CHECK needs appraise_algos=")
    if action == "appraise" and "VERITY" in flags and "DIGSIG" not in flags:
        r.out("FAIL", "action-option", n, "an appraise rule with digest_type=verity needs appraise_type=sigv3")


def main(argv):
    ap = argparse.ArgumentParser(
        description="Check offline that the IMA policy parses under the pinned kernel's rule "
                    "grammar (linux-imx lf-6.18.37-2.1.0) and that the config symbols each "
                    "option needs are on in the kernel fragment. Reads both files, changes neither.")
    ap.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                    help="repository root (default: this script's repository)")
    ap.add_argument("--policy", help=f"policy file (default: <root>/{POLICY})")
    ap.add_argument("--kconfig", help=f"kernel config fragment (default: <root>/{KCONFIG})")
    args = ap.parse_args(argv)
    policy = args.policy or os.path.join(args.root, POLICY)
    kconfig = args.kconfig or os.path.join(args.root, KCONFIG)
    try:
        with open(policy, "rb") as f:
            text = f.read().decode("utf-8", "surrogateescape")
        with open(kconfig, encoding="utf-8", errors="surrogateescape") as f:
            cfg = read_kconfig(f.read().splitlines())
    except OSError as e:
        print(f"ima-policy-check: cannot read {e.filename}: {e.strerror}", file=sys.stderr)
        return 2
    r = Report()
    state, why = kval(cfg, "IMA")
    if state == "n":
        r.out("FAIL", "kconfig", 0, f"{why}: the kernel has no policy file (Kconfig IMA)")
    rules = 0
    # One rule per "\n"-ended line (ima_read_policy, ima_fs.c; ima_parse_add_rule, ima_policy.c).
    for n, line in enumerate(text.split("\n"), 1):
        toks = split_rule(line)
        if toks:
            rules += 1
            check_rule(r, n, toks, cfg)
    if rules == 0:
        r.out("FAIL", "rules", 0, "no rules: the kernel refuses an empty policy when the file is "
              "closed (ima_check_policy, ima_policy.c) and keeps its boot policy")
    print(f"SUMMARY ima-policy-check: {'FAIL' if r.failed else 'PASS'}")
    return 1 if r.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
