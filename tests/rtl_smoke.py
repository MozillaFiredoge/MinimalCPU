"""Check guest serial output, memory backpressure and the architectural retirement stream."""

import argparse
import csv
import json
from pathlib import Path
import subprocess
import tempfile


def run(sim, image, directory, wait):
    directory.mkdir(parents=True, exist_ok=True)
    stats, trace = directory / "stats.json", directory / "retire.csv"
    result = subprocess.run([sim, image, "--wait", str(wait), "--stats", stats, "--trace", trace],
                            stdout=subprocess.PIPE, timeout=30)
    (directory / "uart.log").write_bytes(result.stdout)
    if result.returncode or result.stdout != b"PASS\n":
        raise SystemExit(f"guest failed (exit {result.returncode}, serial {result.stdout!r})")
    counts = json.loads(stats.read_text())
    with trace.open() as stream:
        retired = list(csv.DictReader(stream))
    if len(retired) != counts["retired"] or not retired:
        raise SystemExit("retirement counter disagrees with the trace")
    for left, right in zip(retired, retired[1:]):
        if left["next_pc"] != right["pc"] or int(right["order"]) != int(left["order"]) + 1:
            raise SystemExit("discontinuous architectural retirement trace")
    print(f"UART PASS  wait={wait}  {counts}")
    return counts, retired


def check_fault(sim):
    # lw x1, 0(x0) gets a physical error response at unmapped address zero.
    with tempfile.TemporaryDirectory() as name:
        directory = Path(name)
        image, stats = directory / "fault.bin", directory / "stats.json"
        image.write_bytes((0x00002083).to_bytes(4, "little"))
        result = subprocess.run([sim, image, "--wait", "3", "--stats", stats, "--stop-on-trap"],
                                capture_output=True, timeout=30)
        if result.returncode != 1 or b"CPU fault" not in result.stderr:
            raise SystemExit("faulting load did not stop the baseline core")
        counts = json.loads(stats.read_text())
        if (counts["fetch"], counts["data_reads"], counts["retired"]) != (1, 1, 0):
            raise SystemExit("faulting transfer was lost or its instruction retired")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sim", type=Path)
    parser.add_argument("image", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--inorder-baseline", action="store_true")
    args = parser.parse_args()
    fast, reference = run(args.sim, args.image, args.output / "wait0", 0)
    slow, stalled = run(args.sim, args.image, args.output / "wait3", 3)
    if reference != stalled:
        raise SystemExit("architectural retirement changed under backpressure")
    branches = [r for r in reference if r["branch"] == "1"]
    stores = [r for r in reference if int(r["store_mask"], 16)]
    uart = [r for r in stores if int(r["store_addr"], 16) == 0x10000000]
    if len(branches) != 9 or sum(int(r["taken"]) for r in branches) != 1:
        raise SystemExit("incorrect committed conditional-branch outcomes")
    if bytes(int(r["store_data"], 16) for r in uart) != b"PASS\n" or any(r["store_mask"] != "1" for r in uart):
        raise SystemExit("committed UART stores disagree with serial output")
    if args.inorder_baseline:
        # Three scratch reads + six string bytes. Two scratch writes + five UART bytes + finisher.
        expected = dict(fetch=len(reference), data_reads=9, data_writes=8, ptw_reads=0, ptw_writes=0)
        for counts in (fast, slow):
            if any(counts[key] != value for key, value in expected.items()):
                raise SystemExit(f"unexpected baseline bus traffic: {counts}")
        if slow["cycles"] - fast["cycles"] != 3 * sum(expected.values()):
            raise SystemExit("wait states were not charged once per accepted transfer")
        check_fault(args.sim)


if __name__ == "__main__":
    main()
