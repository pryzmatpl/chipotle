#!/usr/bin/env python3
"""Check a generated hardening script for undefined shell expansions.

The hardening scripts are generated into a bash script that runs under
`set -euo pipefail`, so ANY `$name` that bash cannot resolve is a fatal
error at run time -- and it is a fatal error that only shows up when the
whole EDA flow has been launched.

This scanner finds them before the flow is launched.

Usage:
    python3 scan-shell-vars.py <script> [allowed,vars]
"""

from __future__ import annotations

import re
import sys

# A shell expansion: `$name` or `${name}`. An escaped one (`\$name`) is
# a literal dollar sign and is NOT an expansion.
EXPANSION = re.compile(r"(?<!\\)\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))")

# The names bash itself provides.
BASH_BUILTINS = {
    "BASH",
    "BASHOPTS",
    "BASHPID",
    "EUID",
    "FUNCNAME",
    "GROUPS",
    "HOSTNAME",
    "HOSTTYPE",
    "IFS",
    "LINENO",
    "MACHTYPE",
    "OPTARG",
    "OPTERR",
    "OPTIND",
    "OSTYPE",
    "PIPESTATUS",
    "PPID",
    "PS4",
    "PWD",
    "RANDOM",
    "SECONDS",
    "SHELLOPTS",
    "UID",
    "BASH_ALIASES",
    "BASH_ARGC",
    "BASH_ARGV",
    "BASH_CMDS",
    "BASH_SOURCE",
    "BASH_SUBSHELL",
    "BASH_VERSION",
    "COMP_WORDBREAKS",
    "DIRSTACK",
    "HISTCMD",
    "HISTFILE",
    "HISTSIZE",
    "HISTCONTROL",
    "HOME",
    "HOSTTYPE",
    "LOGNAME",
    "MAIL",
    "MAILCHECK",
    "OLDPWD",
    "OPTARG",
    "PATH",
    "PPID",
    "PS2",
    "PS3",
    "PS4",
    "SHELL",
    "SHLVL",
    "TMOUT",
    "USER",
    "USERNAME",
    "LC_ALL",
    "LC_COLLATE",
    "LC_CTYPE",
    "LC_MESSAGES",
    "LC_NUMERIC",
    "LC_TIME",
}


def scan(path: str, allowed: set[str]) -> list[tuple[int, str]]:
    """The undefined expansions in the script at `path`."""
    with open(path, "r", encoding="utf-8") as f:
        body = f.read()

    # A variable the script ASSIGNS is defined, whatever its name.
    defined = set(BASH_BUILTINS)
    defined |= set(re.findall(r"^\s*(?:export\s+|local\s+|declare\s+-\w+\s+)?([A-Za-z_][A-Za-z0-9_]*)=", body, re.M))
    defined |= set(re.findall(r"for\s+([A-Za-z_][A-Za-z0-9_]*)\s+in", body))
    defined |= set(re.findall(r"read\s+(?:-[a-zA-Z]+\s+)*([A-Za-z_][A-Za-z0-9_]*)", body))
    defined |= set(re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*):=", body))
    defined |= set(re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\+?=", body))
    defined |= set(re.findall(r"while\s+read\s+(?:-[a-zA-Z]+\s+)*([A-Za-z_][A-Za-z0-9_]*)", body))
    defined |= allowed

    bad: list[tuple[int, str]] = []
    for match in EXPANSION.finditer(body):
        name = match.group(1) or match.group(2)
        if name in defined:
            continue
        line = body[: match.start()].count("\n") + 1
        bad.append((line, name))
    return bad


def main(argv: list[str]) -> int:
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2
    path = argv[0]
    allowed = set(argv[1].split(",")) if len(argv) > 1 and argv[1] else set()

    bad = scan(path, allowed)
    if not bad:
        print(f"SHELL_SCAN: {path} names no undefined variable")
        return 0

    print(f"SHELL_SCAN: {path} names {len(bad)} undefined variable(s)")
    for line, name in bad:
        print(f"  line {line}: ${name}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
