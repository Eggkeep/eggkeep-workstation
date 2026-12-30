#!/usr/bin/env python3
"""Says whether one version of a CI workflow only adds Ubuntu packages to another (ADR-0032, amendment of
2026-12-28).

    only-adds-packages.py 3<before 4<after

It reads the two versions from file descriptors 3 and 4, which the caller opens, so it never opens a path.
Exits 0 when the two files are the same but for package names added to "apt-get install" commands that were
there before, 1 when anything else differs. Everything that decides what is tested, and where packages come
from, is then the same in both. It fails closed: a command it cannot read counts as a difference.
"""

import re
import sys

INSTALL = re.compile(r"^(\s*(?:sudo )?(?:DEBIAN_FRONTEND=noninteractive )?apt-get install(?: --[a-z-]+)*) (.+)$")
NAME = re.compile(r"^[a-z0-9][a-z0-9+.-]*$")
# apt reads "name-" as "remove name" and "name+" as "install name"; no new name may end so.
NEW_NAME = re.compile(r"^[a-z0-9][a-z0-9+.-]*[a-z0-9]$")


def commands(text):
    """The lines, with each one that ends in a backslash joined to the next line and to no later one. A shell
    ends the command there: what follows an empty line is a command of its own, not one more package."""
    joined, continues = [], False
    for line in text.split("\n"):
        if continues:
            line = joined.pop() + " " + line.lstrip(" \t")
        continues = line.endswith("\\")
        joined.append(line[:-1].rstrip(" \t") if continues else line)
    return joined


def parts(descriptor):
    """The file with the packages of each install command taken out, and those packages, in order."""
    with open(descriptor, encoding="utf-8") as file:
        lines = commands(file.read())
    rest, packages = [], []
    for line in lines:
        found = INSTALL.match(line)
        names = found.group(2).split(" ") if found else []
        if found and all(NAME.match(name) for name in names):
            rest.append(found.group(1) + " <packages>")
            packages.append(set(names))
        else:
            rest.append(line)
    return rest, packages


def main():
    """Compares the two versions."""
    (rest, before), (new_rest, after) = parts(3), parts(4)
    same = rest == new_rest and len(before) == len(after)
    added = [new - old for old, new in zip(before, after)]
    only_adds = same and all(old <= new for old, new in zip(before, after))
    names = sorted(name for names in added for name in names)
    if not (only_adds and names and all(NEW_NAME.match(name) for name in names)):
        sys.exit(1)
    print(" ".join(names))


main()
