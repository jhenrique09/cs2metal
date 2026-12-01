"""Tests for tools/process-probe: reading the host's pauses, turning counter
readings into intervals, and the class each pause's counters support."""

import importlib.util
import sys
import unittest
from pathlib import Path

PROBE = Path(__file__).resolve().parents[1] / "process-probe" / "process_probe.py"
spec = importlib.util.spec_from_file_location("process_probe", PROBE)
probe = importlib.util.module_from_spec(spec)
assert spec.loader is not None
sys.modules["process_probe"] = probe
spec.loader.exec_module(probe)


def row(t_ms: float, **counters: int) -> dict[str, str]:
    base = {k: 0 for k in probe.COUNTED}
    base.update(counters)
    return {
        "error": "0",
        "start_abstime": "7",
        "monotonic_ns": str(int(t_ms * 1e6)),
        "unix_us": str(int(1_000_000_000_000 + t_ms * 1000)),
        **{k: str(v) for k, v in base.items()},
    }


class ProcessProbeTests(unittest.TestCase):
    def test_pauses_are_read_from_the_host_log(self) -> None:
        log = (
            "cs2metal: presents: 900 in the period\n"
            "cs2metal: present 1712 ms after the one before, at 1796155211.044 (Unix time)\n"
        )
        pauses = probe.read_pauses(log)
        self.assertEqual(len(pauses), 1)
        self.assertEqual(pauses[0].duration_ms, 1712)
        self.assertAlmostEqual(pauses[0].start_s, 1796155211.044 - 1.712)

    def test_an_interval_with_an_error_or_a_falling_counter_is_left_out(self) -> None:
        rows = [row(0), row(25, faults=10), row(50, faults=5), row(75, faults=20)]
        rows[3]["error"] = "3"
        bins = probe.read_bins(rows)
        self.assertEqual([b.delta["faults"] for b in bins], [10])

    def test_a_pause_full_of_disk_reads_is_named_so(self) -> None:
        rows = [row(t, disk_read_bytes=int(t * 200_000), user_ns=int(t * 1e5)) for t in range(0, 1100, 25)]
        pause = probe.Pause(end_s=1_000_000 + 1.0, duration_ms=1000)
        s = probe.summarize(pause, probe.read_bins(rows))
        self.assertEqual(s["class"], "disk reads")
        self.assertGreater(s["coverage"], 0.9)

    def test_a_pause_of_own_cpu_work_is_named_so(self) -> None:
        # Two processors' worth of CPU time, nothing else.
        rows = [row(t, user_ns=int(t * 2e6), runnable_ns=int(t * 2e6)) for t in range(0, 1100, 25)]
        s = probe.summarize(probe.Pause(end_s=1_000_000 + 1.0, duration_ms=1000), probe.read_bins(rows))
        self.assertEqual(s["class"], "the process's own CPU work")
        self.assertAlmostEqual(s["process_cpu_percent"], 200, delta=5)

    def test_the_busiest_other_processes_are_named_in_processors(self) -> None:
        rows = [
            {"start_unix_us": "0", "end_unix_us": "250000", "pid": "9", "name": "MTLCompilerService", "cpu_ns": "500000000"},
            {"start_unix_us": "250000", "end_unix_us": "500000", "pid": "9", "name": "MTLCompilerService", "cpu_ns": "500000000"},
            {"start_unix_us": "0", "end_unix_us": "250000", "pid": "7", "name": "mds", "cpu_ns": "25000000"},
            {"start_unix_us": "900000", "end_unix_us": "1150000", "pid": "8", "name": "later", "cpu_ns": "250000000"},
        ]
        busiest = probe.busiest_others(probe.Pause(end_s=0.5, duration_ms=500), rows)
        self.assertEqual(busiest[0], ("MTLCompilerService", 2.0))
        self.assertEqual([name for name, _ in busiest], ["MTLCompilerService", "mds"])

    def test_a_pause_with_no_readings_is_not_classified(self) -> None:
        s = probe.summarize(probe.Pause(end_s=5.0, duration_ms=700), [])
        self.assertEqual(s["class"], "not covered by readings")


if __name__ == "__main__":
    unittest.main()
