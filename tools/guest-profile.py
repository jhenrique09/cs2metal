#!/usr/bin/env python3
"""Sums a guest profile of the native arm64 host by guest module.

    tools/guest-profile.py PROFILE BOOT_LOG [--thread NAME] [--symbols MODULE]

PROFILE is the file the host writes with CS2METAL_GUEST_PROFILE=<file>, and
BOOT_LOG the standard error of the same boot with CS2METAL_MAPS=1, which names
the file behind each mapping. The report gives each module's share of the
samples, and the host's own share (the translator, system calls, host calls).

--thread keeps the threads whose name starts with NAME. --symbols MODULE adds
the exported functions of one module that hold the most samples, read from the
module with nm; a sample belongs to the nearest exported function below it, so
a function that is not exported counts for the one before it.

The report is for the terminal or the ignored runs/ directory: lists derived
from the game's own modules are not tracked.
"""

import argparse
import bisect
import collections
import os
import re
import subprocess
import sys

MAP = re.compile(r"cs2metal: map (0x[0-9a-f]+)-(0x[0-9a-f]+) offset (0x[0-9a-f]+) (\S+)")


def read_maps(path):
    """The mappings in the order they were made: (start, end, offset, file)."""
    maps = []
    with open(path, errors="replace") as log:
        for line in log:
            m = MAP.search(line)
            if m:
                maps.append((int(m[1], 16), int(m[2], 16), int(m[3], 16), m[4]))
    return maps


class Modules:
    """Which file a guest address belongs to: the latest mapping that holds it."""

    def __init__(self, maps):
        self.maps = maps
        self.cache = {}

    def find(self, address):
        page = address >> 12
        if page not in self.cache:
            found = None
            for start, end, offset, name in reversed(self.maps):
                if start <= address < end:
                    found = (name, start, offset)
                    break
            self.cache[page] = found
        return self.cache[page]

    def base(self, name, address):
        """Where the file was loaded: its latest mapping from offset 0 at or below."""
        best = None
        for start, _end, offset, file in self.maps:
            if file == name and offset == 0 and start <= address:
                best = start
        return best


def exported(path):
    """The module's defined dynamic function symbols, sorted by address."""
    out = subprocess.run(
        ["nm", "-D", "--defined-only", path], capture_output=True, text=True, check=False
    ).stdout
    symbols = []
    for line in out.splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[1] in "TtWwiI":
            symbols.append((int(parts[0], 16), parts[2]))
    symbols.sort()
    return symbols


def share(count, total):
    return f"{100.0 * count / total:5.1f}%" if total else "    -"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("profile")
    parser.add_argument("boot_log")
    parser.add_argument("--thread", help="only threads whose name starts with this")
    parser.add_argument("--symbols", help="list the busiest exported functions of this module")
    parser.add_argument("--top", type=int, default=25)
    args = parser.parse_args()

    modules = Modules(read_maps(args.boot_log))
    by_module = collections.Counter()
    by_host = collections.Counter()
    by_thread = collections.Counter()
    in_module = collections.Counter()
    guest = host = 0
    with open(args.profile) as profile:
        for line in profile:
            # A host image's name may hold spaces; nothing else does. A line
            # that does not parse is skipped.
            try:
                kind, thread, rest = line.rstrip("\n").split(" ", 2)
                where, count = rest.rsplit(" ", 1)
                count = int(count)
                address = int(where, 16) if kind == "G" else 0
            except ValueError:
                continue
            if args.thread and not thread.startswith(args.thread):
                continue
            by_thread[thread] += count
            if kind == "H":
                host += count
                by_host[where] += count
                continue
            guest += count
            found = modules.find(address)
            name = os.path.basename(found[0]) if found else "(not a file: generated code)"
            by_module[name] += count
            if found and args.symbols and name.startswith(args.symbols):
                base = modules.base(found[0], address)
                if base is not None:
                    in_module[(found[0], address - base)] += count

    total = guest + host
    if not total:
        sys.exit("no samples")
    print(f"{total} samples: {share(guest, total).strip()} in guest code, "
          f"{share(host, total).strip()} in the host")
    print("\nGuest modules")
    for name, count in by_module.most_common(args.top):
        print(f"  {share(count, total)}  {name}")
    print("\nHost functions")
    for name, count in by_host.most_common(args.top):
        print(f"  {share(count, total)}  {name}")
    if not args.thread:
        print("\nThreads")
        for name, count in by_thread.most_common(args.top):
            print(f"  {share(count, total)}  {name}")
    if args.symbols and in_module:
        tables = {}
        by_symbol = collections.Counter()
        for (path, offset), count in in_module.items():
            if path not in tables:
                tables[path] = exported(path)
            table = tables[path]
            at = bisect.bisect_right(table, (offset, "\x7f")) - 1
            by_symbol[table[at][1] if at >= 0 else "(below the first export)"] += count
        print(f"\nExported functions of {args.symbols}, by samples at or after each")
        for name, count in by_symbol.most_common(args.top):
            print(f"  {share(count, total)}  {name}")


if __name__ == "__main__":
    main()
