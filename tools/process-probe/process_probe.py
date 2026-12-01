#!/usr/bin/env python3
"""Out-of-process counters of the game while it runs, and what they say about
each pause between presents.

    tools/process-probe/process_probe.py record --match 'MacOS/cs2metal run' --out probe.csv
        [--interval 0.025] [--stacks DIR] [--stack-trigger FILE]
    tools/process-probe/process_probe.py analyze --probe probe.csv --log host.err [--json out.json]

`record` waits for the process, reads its counters (probe.c: CPU time, time
runnable, page faults, page-ins, bytes read from disk) and the host's CPU and
memory counters every interval until it exits, without suspending it. With
--stacks it may take a bounded stack sample (`sample`, one second, at most two
in a session): when a counter burst shows, or when the file --stack-trigger
names appears. `sample` suspends the process briefly; never use it in a boot
whose caches are cold.

`analyze` reads the pauses the host's Vulkan trace names
("present N ms after the one before, at T (Unix time)",
CS2METAL_VULKAN_TRACE=pacing) and sums the counters over each one.

Adapted from Recall (https://github.com/AsherJN/recall, commit 9ded771),
Copyright 2026 Joshua Asher Nelson, Apache License 2.0; see NOTICE.
"""

from __future__ import annotations

import argparse
import csv
import ctypes
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path

HERE = Path(__file__).resolve().parent

# --- Recording ---------------------------------------------------------------


def load_probe() -> ctypes.CDLL:
    """Builds probe.c into a private temporary library and loads it."""
    out = Path(tempfile.mkdtemp(prefix="cs2metal-probe-")) / "libprobe.dylib"
    subprocess.run(["clang", "-O2", "-dynamiclib", "-o", str(out), str(HERE / "probe.c")], check=True)
    lib = ctypes.CDLL(str(out))
    lib.probe_fields.restype = ctypes.c_char_p
    lib.probe_sample.argtypes = [ctypes.c_int, ctypes.POINTER(ctypes.c_uint64), ctypes.c_uint32]
    lib.probe_sample.restype = ctypes.c_int
    lib.probe_all_cpu.argtypes = [ctypes.POINTER(ctypes.c_int32), ctypes.POINTER(ctypes.c_uint64), ctypes.c_int]
    lib.probe_all_cpu.restype = ctypes.c_int
    lib.probe_name.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_uint32]
    lib.probe_name.restype = ctypes.c_int
    return lib


class Others:
    """Every process's CPU time, read every quarter second: the processes that
    used the host's processors meanwhile, besides the one probed."""

    MAX = 4096

    def __init__(self, lib: ctypes.CDLL, path: str, skip: int) -> None:
        self.lib, self.skip = lib, skip
        self.pids = (ctypes.c_int32 * self.MAX)()
        self.cpu = (ctypes.c_uint64 * self.MAX)()
        self.last: dict[int, int] = {}
        self.names: dict[int, str] = {}
        self.stream = open(path, "w", newline="")
        self.writer = csv.writer(self.stream)
        self.writer.writerow(["start_unix_us", "end_unix_us", "pid", "name", "cpu_ns"])
        self.when = 0

    def read(self) -> None:
        now_us = int(time.time() * 1e6)
        n = self.lib.probe_all_cpu(self.pids, self.cpu, self.MAX)
        if n <= 0:
            return
        current = {self.pids[i]: self.cpu[i] for i in range(n)}
        if self.last:
            used = sorted(((c - self.last.get(p, c), p) for p, c in current.items() if p != self.skip), reverse=True)
            for cpu_ns, pid in used[:8]:
                if cpu_ns <= 0:
                    break
                if pid not in self.names:
                    buffer = ctypes.create_string_buffer(64)
                    self.lib.probe_name(pid, buffer, 64)
                    self.names[pid] = buffer.value.decode(errors="replace")
                self.writer.writerow([self.when, now_us, pid, self.names[pid], cpu_ns])
        self.last, self.when = current, now_us


def find_pid(match: str) -> int | None:
    """The first process whose command line matches, other than this one (whose
    own command line names the pattern)."""
    found = subprocess.run(["pgrep", "-f", match], capture_output=True, text=True).stdout.split()
    others = [int(p) for p in found if int(p) != os.getpid()]
    return others[0] if others else None


def burst(previous: dict[str, int], current: dict[str, int]) -> str | None:
    """A counter burst worth a stack sample (thresholds from Recall's hitch capture)."""
    seconds = (current["monotonic_ns"] - previous["monotonic_ns"]) / 1e9
    if not 0.01 <= seconds <= 0.5:
        return None
    d = {k: current[k] - previous[k] for k in current}
    if d["faults"] >= 15000 or d["pageins"] >= 512:
        return "faults or page-ins"
    if d["runnable_ns"] - d["user_ns"] - d["system_ns"] > 400_000_000:
        return "waiting for a processor"
    return None


def record(args: argparse.Namespace) -> int:
    lib = load_probe()
    fields = lib.probe_fields().decode().strip(",").split(",")
    values = (ctypes.c_uint64 * len(fields))()
    deadline = time.monotonic() + args.wait
    pid = None
    while pid is None and time.monotonic() < deadline:
        pid = find_pid(args.match)
        if pid is None:
            time.sleep(0.2)
    if pid is None:
        print("process-probe: no process matches", file=sys.stderr)
        return 1
    stacks = Path(args.stacks) if args.stacks else None
    if stacks:
        stacks.mkdir(parents=True, exist_ok=True)
    taken, previous = 0, None
    others = Others(lib, args.others, pid) if args.others else None
    readings = 0
    with open(args.out, "w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(["pid", "error", *fields])
        while True:
            error = lib.probe_sample(pid, values, len(fields))
            writer.writerow([pid, error, *values])
            if error:
                break  # the process is gone
            row = dict(zip(fields, values))
            reason = burst(previous, row) if previous else None
            if stacks and taken < 2:
                trigger = args.stack_trigger and os.path.exists(args.stack_trigger)
                if trigger:
                    reason = "trigger file"
                    os.remove(args.stack_trigger)
                if reason:
                    out = stacks / f"stack-{taken + 1}.txt"
                    subprocess.Popen(["/usr/bin/sample", str(pid), "1", "10", "-mayDie", "-file", str(out)],
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    (stacks / f"stack-{taken + 1}.reason").write_text(f"{row['unix_us']} {reason}\n")
                    taken += 1
            previous = row
            readings += 1
            if others and readings % max(1, round(0.25 / args.interval)) == 0:
                others.read()
            time.sleep(args.interval)
    return 0


# --- Analysis ----------------------------------------------------------------

PAUSE = re.compile(r"present (\d+) ms after the one before, at (\d+)\.(\d{3}) \(Unix time\)")


@dataclass
class Pause:
    end_s: float
    duration_ms: int

    @property
    def start_s(self) -> float:
        return self.end_s - self.duration_ms / 1000


def read_pauses(log: str) -> list[Pause]:
    """The pauses the host's trace names, from its log text."""
    return [Pause(int(s) + int(ms) / 1000, int(d)) for d, s, ms in PAUSE.findall(log)]


COUNTED = ["user_ns", "system_ns", "runnable_ns", "faults", "cow_faults", "context_switches",
           "pageins", "disk_read_bytes", "disk_write_bytes", "vm_decompressions", "vm_swapins",
           "cpu_user_ticks", "cpu_system_ticks", "cpu_idle_ticks", "cpu_nice_ticks"]


@dataclass
class Bin:
    start_s: float
    end_s: float
    delta: dict[str, int] = field(default_factory=dict)


def read_bins(rows: list[dict[str, str]]) -> list[Bin]:
    """Consecutive readings as intervals of counter increments; an interval
    with an error, a gap, or a counter that went down is left out."""
    good = [r for r in rows if r.get("error") == "0"]
    bins = []
    for a, b in zip(good, good[1:]):
        seconds = (int(b["monotonic_ns"]) - int(a["monotonic_ns"])) / 1e9
        if not 0 < seconds <= 0.5 or a["start_abstime"] != b["start_abstime"]:
            continue
        delta = {k: int(b[k]) - int(a[k]) for k in COUNTED}
        if any(v < 0 for v in delta.values()):
            continue
        start = int(a["unix_us"]) / 1e6
        bins.append(Bin(start, start + seconds, delta))
    return bins


def summarize(pause: Pause, bins: list[Bin]) -> dict:
    """The counters over a pause, each interval weighted by its overlap."""
    total = {k: 0.0 for k in COUNTED}
    covered = 0.0
    for b in bins:
        overlap = min(b.end_s, pause.end_s) - max(b.start_s, pause.start_s)
        if overlap <= 0:
            continue
        share = overlap / (b.end_s - b.start_s)
        covered += overlap
        for k in COUNTED:
            total[k] += b.delta[k] * share
    seconds = pause.duration_ms / 1000
    cpu_ns = total["user_ns"] + total["system_ns"]
    ticks = sum(total[k] for k in ("cpu_user_ticks", "cpu_system_ticks", "cpu_idle_ticks", "cpu_nice_ticks"))
    summary = {
        "end_unix_s": round(pause.end_s, 3),
        "duration_ms": pause.duration_ms,
        "coverage": round(min(1.0, covered / seconds), 2) if seconds else 0,
        "process_cpu_percent": round(cpu_ns / 1e9 / seconds * 100, 1) if seconds else 0,
        "waiting_for_cpu_ms": round((total["runnable_ns"] - cpu_ns) / 1e6, 1),
        "faults": round(total["faults"]),
        "pageins": round(total["pageins"]),
        "disk_read_mb": round(total["disk_read_bytes"] / 2**20, 1),
        "decompressions": round(total["vm_decompressions"]),
        "host_busy_percent": round((1 - total["cpu_idle_ticks"] / ticks) * 100, 1) if ticks else None,
    }
    summary["class"] = classify(summary)
    return summary


def classify(s: dict) -> str:
    """The reading a pause's counters support, strongest first. A label is an
    association over the pause, not a proof of cause."""
    seconds = s["duration_ms"] / 1000
    if s["coverage"] < 0.8:
        return "not covered by readings"
    if s["disk_read_mb"] >= 20 * seconds or s["pageins"] >= 500 * seconds:
        return "disk reads"
    if s["faults"] >= 20000 * seconds or s["decompressions"] >= 5000 * seconds:
        return "page faults"
    if s["waiting_for_cpu_ms"] >= 250 * seconds and (s["host_busy_percent"] or 0) >= 90:
        return "waiting for a processor"
    if s["process_cpu_percent"] >= 80:
        return "the process's own CPU work"
    return "none of these (the process mostly idle: waiting on something)"


def busiest_others(pause: Pause, rows: list[dict[str, str]], top: int = 4) -> list[tuple[str, float]]:
    """The other processes that used the most processor time over a pause, in
    processors on average, weighting each quarter second by its overlap."""
    used: dict[str, float] = {}
    for r in rows:
        start, end = int(r["start_unix_us"]) / 1e6, int(r["end_unix_us"]) / 1e6
        overlap = min(end, pause.end_s) - max(start, pause.start_s)
        if overlap <= 0 or end <= start:
            continue
        used[r["name"]] = used.get(r["name"], 0.0) + int(r["cpu_ns"]) / 1e9 * overlap / (end - start)
    seconds = pause.duration_ms / 1000
    ranked = sorted(used.items(), key=lambda kv: kv[1], reverse=True)[:top]
    return [(name, round(cpu / seconds, 2)) for name, cpu in ranked if seconds]


def analyze(args: argparse.Namespace) -> int:
    with open(args.probe, newline="") as stream:
        bins = read_bins(list(csv.DictReader(stream)))
    pauses = read_pauses(Path(args.log).read_text(errors="replace"))
    result = [summarize(p, bins) for p in pauses]
    if args.others:
        with open(args.others, newline="") as stream:
            others = list(csv.DictReader(stream))
        for pause, summary in zip(pauses, result):
            summary["other_processes_cpus"] = busiest_others(pause, others)
    for s in result:
        print(json.dumps(s))
    if args.json:
        Path(args.json).write_text(json.dumps(result, indent=2) + "\n")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    r = sub.add_parser("record")
    r.add_argument("--match", required=True, help="pgrep -f pattern of the process")
    r.add_argument("--out", required=True)
    r.add_argument("--interval", type=float, default=0.025)
    r.add_argument("--wait", type=float, default=120, help="seconds to wait for the process")
    r.add_argument("--stacks", help="directory for at most two bounded stack samples")
    r.add_argument("--stack-trigger", help="take a stack sample when this file appears")
    r.add_argument("--others", help="CSV of the processes that used the processors, every quarter second")
    a = sub.add_parser("analyze")
    a.add_argument("--probe", required=True)
    a.add_argument("--log", required=True)
    a.add_argument("--json")
    a.add_argument("--others", help="the CSV record --others wrote")
    args = parser.parse_args()
    return record(args) if args.command == "record" else analyze(args)


if __name__ == "__main__":
    sys.exit(main())
