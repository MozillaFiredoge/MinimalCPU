"""Check RV64 architectural results, physical Sv39 walks and wait-state invariance."""
import argparse
from collections import Counter
import json
from pathlib import Path

from stage2 import guest, read_csv, require, symbols


def without_cycles(rows):
    return [{key: value for key, value in row.items() if key != "cycle"} for row in rows]


def audit_walk(sym, bus, cached):
    root, middle, leaf = sym["root"] + 2048, sym["middle"], sym["leaves"]
    first = [root, middle, leaf]
    second = [sym["root_b"] + 2048, sym["middle_b"], sym["leaves_b"]]
    # load, repeated load, store needing D, repeated load, denied U load
    expected = first * (2 if cached else 5)
    # A noncanonical address must not reach the walker. Then change root and fence a remap.
    expected += second * 2
    expected += [root, middle + 8, root + 8]   # 2 MiB, 1 GiB
    expected += [root, middle + 8] + first * 2  # misaligned leaf, reserved bit, PA out of range
    walk = [row for row in bus if row["kind"] == "2"]
    require([int(r["addr"], 16) for r in walk if r["strobes"] == "0"] == expected,
            "wrong sequence of physical Sv39 PTE reads")
    pte = sym["frame_a"] >> 2
    require([(int(r["addr"], 16), int(r["strobes"], 16), int(r["data"], 16))
             for r in walk if r["strobes"] != "0"] == [(leaf, 255, pte | 0x47), (leaf, 255, pte | 0xc7)],
            "expected one 64-bit accessed update and one dirty update")


def run(args, name):
    out = args.build / "rv64_core" / "tests" / name
    out.mkdir(parents=True, exist_ok=True)
    elf = args.build / f"{name}.elf"
    sym = symbols(args.nm, elf)
    qemu = ["qemu-system-riscv64", "-M", "virt", "-cpu",
            "rv64,c=false,h=false,zfa=false,f=false,d=false,pmp=false,sv48=false,sv57=false",
            "-m", "128M", "-display", "none", "-monitor", "none", "-serial", "stdio",
            "-nic", "none", "-bios", "none", "-kernel",
            args.build / "rv64_sv39-ref.elf" if name == "rv64_sv39" else elf]
    guest(qemu, out / "qemu.log")
    reference = None
    for policy, sim in (("uncached", args.uncached), ("tlb2", args.cached)):
        fast = None
        for wait in (0, 3):
            dest = out / policy / f"wait{wait}"
            dest.mkdir(parents=True, exist_ok=True)
            guest([sim, elf.with_suffix(".bin"), "--wait", str(wait), "--stats", dest / "stats.json",
                   "--bus-trace", dest / "bus.csv", "--trace", dest / "retire.csv",
                   "--traps", dest / "traps.csv"], dest / "uart.log")
            counts = json.loads((dest / "stats.json").read_text())
            bus, traps = (read_csv(dest / f"{file}.csv") for file in ("bus", "traps"))
            totals = Counter((r["kind"], r["strobes"] != "0") for r in bus)
            require([counts[k] for k in ("fetch", "data_reads", "data_writes", "ptw_reads", "ptw_writes")] ==
                    [totals[k] for k in (("0", False), ("1", False), ("1", True), ("2", False), ("2", True))],
                    "hardware counts disagree with accepted transfers")
            cause_targets = [(int(t["cause"], 16), t["target"]) for t in traps]
            if name == "rv64_sv39":
                require(cause_targets == [(13, "M")] * 4 + [(5, "M")], f"wrong Sv39 exceptions: {cause_targets}")
                audit_walk(sym, bus, policy == "tlb2")
            else:
                expected = [(2**63 + 3, "M"), (8, "S"), (2**63 + 1, "S"), (9, "M")]
                require(cause_targets == expected and not counts["ptw_reads"],
                        "unexpected RV64 privilege transitions or Bare-mode walk")
            result = (read_csv(dest / "retire.csv"), without_cycles(traps),
                      without_cycles(r for r in bus if r["kind"] != "2"))
            require(counts["retired"] == len(result[0]), "commit count mismatch")
            if reference is None:
                reference = result
            require(result == reference, "retirement, traps or non-PTW transfers changed")
            if wait:
                require(counts["cycles"] - fast == wait * len(bus), "wrong backpressure cost")
            fast = counts["cycles"]
            print(f"{name} {policy} wait={wait} PASS, cycles={fast}, retired={counts['retired']}, "
                  f"PTW={counts['ptw_reads']}R/{counts['ptw_writes']}W")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("build", "cached", "uncached"):
        parser.add_argument("--" + option, type=Path, required=True)
    parser.add_argument("--nm", required=True)
    options = parser.parse_args()
    for case in ("rv64_isa", "rv64_sv39"):
        run(options, case)
