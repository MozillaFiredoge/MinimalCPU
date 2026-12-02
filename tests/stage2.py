"""Run self-checking guests and audit their architectural and physical traces."""
import argparse
from collections import Counter
import csv
import hashlib
import json
from pathlib import Path
import subprocess


def read_csv(path):
    with path.open() as stream:
        return list(csv.DictReader(stream))


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def guest(command, log):
    result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
    log.write_bytes(result.stdout)
    if result.returncode or result.stdout != b"PASS\n":
        raise RuntimeError(f"{log}: serial={result.stdout!r}, exit={result.returncode}\n"
                           + result.stderr.decode(errors="replace"))


def symbols(nm, elf):
    lines = subprocess.check_output([nm, "-n", elf], text=True).splitlines()
    return {name: int(addr, 16) for addr, _, name in (row.split() for row in lines if len(row.split()) == 3)}


BENCHMARK_PAGES = {"seq16": (0, 15), "alt2": (0, 1), "same1": (1, 0)}


def benchmark(name, sym, bus, counts, policy):
    code_root = sym["root_pt"] + 512 * 4
    data_root = sym["root_pt"] + 256 * 4
    leaf, frames = sym["leaf_pt"], sym["frames"]
    start, end = sym["window_start"], sym["window_end"]
    first_page, mask = BENCHMARK_PAGES[name]
    reads = Counter()
    pending = []
    fetches = loads = 0
    for row in bus:
        kind, addr = int(row["kind"]), int(row["addr"], 16)
        require(row["error"] == "0", f"{name}: bus error at {addr:#x}")
        if kind == 2:
            require(row["strobes"] == "0", f"{name}: unexpected PTE write at {addr:#x}")
            pending.append(addr)
            reads[addr] += 1
            continue

        expected = []
        if kind == 0 and start <= addr <= end:
            pc = start + (fetches % 8) * 4 if fetches < 128 else end
            require(addr == pc, f"{name}: wrong code address on fetch {fetches}")
            if policy != "tlb2" or fetches == 0:
                expected = [code_root]
            fetches += 1
        elif kind == 1 and row["strobes"] == "0" and frames <= addr < frames + 65536:
            page = first_page + (loads & mask)
            require(addr == frames + page * 4096, f"{name}: wrong frame on load {loads}")
            # Code stays hot in one TLB way. The other holds the preceding data page.
            if policy != "tlb2" or name != "same1" or loads == 0:
                if policy != "root3" or loads == 0:
                    expected.append(data_root)
                expected.append(leaf + page * 4)
            loads += 1
        require(pending == expected, f"{name} {policy} at {addr:#x}: PTEs {pending}, expected {expected}")
        pending.clear()

    require(not pending and (fetches, loads) == (129, 16), f"{name}: incomplete fetch/load window")
    leaf_reads = sum(n for addr, n in reads.items() if leaf <= addr < leaf + 4096)
    require(counts["ptw_reads"] == reads[code_root] + reads[data_root] + leaf_reads
            and counts["ptw_writes"] == 0, f"{name}: unexpected page-table traffic")
    return dict(counts, code_pte_reads=reads[code_root], data_root_reads=reads[data_root],
                data_leaf_reads=leaf_reads, window_data_loads=loads)


def audit(name, counts, bus, traps, commits, sym, policy):
    kinds = Counter((int(r["kind"]), bool(int(r["strobes"], 16))) for r in bus)
    fields = ["fetch", "data_reads", "data_writes", "ptw_reads", "ptw_writes"]
    checked = [kinds[(0, False)], kinds[(1, False)], kinds[(1, True)], kinds[(2, False)], kinds[(2, True)]]
    require([counts[k] for k in fields] == checked and sum(checked) == len(bus), "traffic and bus log differ")
    destinations = [(int(r["cause"], 16), r["target"]) for r in traps]
    if name in ("isa", "priv"):
        require(counts["ptw_reads"] == counts["ptw_writes"] == 0, f"{name}: paging in Bare mode")
    if name == "isa":
        require(not traps, "RV32IMA vector guest trapped")
        attempts = [r for r in commits if int(r["pc"], 16) == sym["local_sc"]]
        require(len(attempts) == 1 and int(attempts[0]["wdata"], 16) != 0 and attempts[0]["store_mask"] == "0",
                "overlapping local store failed to invalidate RTL reservation")
    elif name == "priv":
        expected = [(v, "M") for v in (2, 11, 3, 4, 6, 5, 7, 6, 4, 6, 1, 0, 2)]
        expected += [(0x80000000 | v, mode) for v, mode in
                     [(3, "M"), (7, "M"), (11, "M"), (1, "S"), (9, "S"), (5, "S")]]
        expected += [(2, "S"), (2, "S"), (2, "S"), (8, "S"), (9, "M")]
        require(destinations == expected, f"incorrect exception/interrupt sequence: {destinations}")
        breakpoint = traps[2]
        require(breakpoint["epc"] == breakpoint["tval"], "RTL breakpoint address")
        require(any(r["kind"] == "0" and int(r["addr"], 16) == 0x90000000 and r["error"] == "1" for r in bus),
                "missing instruction access error on physical bus")
    elif name == "sv32":
        expected = [13, 13, 15, 13, 15, 13, 5, 5, 13, 13, 13, 8, 12]
        require(destinations == [(x, "M") for x in expected], "incorrect Sv32 exception sequence")
        alias = [r for r in commits if int(r["pc"], 16) == sym["alias_sc"]]
        require(len(alias) == 1 and alias[0]["wdata"] == "0" and alias[0]["store_mask"] == "f",
                "RTL reservation did not match the physical word accessed through a VA alias")
        writes = [(int(r["addr"], 16), int(r["data"], 16) & 0xff) for r in bus
                  if r["kind"] == "2" and r["strobes"] == "f"]
        leaf = sym["leaf_a"]
        require(writes == [(leaf, 0x47), (leaf, 0xc7), (leaf + 8, 0x59), (leaf + 24, 0x5b)],
                f"A/D writeback sequence: {writes}")
        errors = [(r["kind"], int(r["addr"], 16)) for r in bus if r["error"] == "1"]
        require(errors == [("1", 0x180000000), ("2", 0x180000000)], "34-bit physical fault addresses")
    elif name == "page_retry":
        require(destinations == [(15, "S"), (13, "S"), (12, "S"), (8, "M")], "page repair trap order")
        va_offset = 0x40000000 - sym["user_page"]
        pcs = [sym["user_store"] + va_offset, sym["user_load"] + va_offset, 0x40003000, sym["user_ecall"] + va_offset]
        require([int(r["epc"], 16) for r in traps] == pcs, "page repair EPC")
        require([int(r["tval"], 16) for r in traps] == [0x40001000, 0x40002000, 0x40003000, 0],
                "page repair trap value")
        retired = Counter(int(r["pc"], 16) for r in commits)
        require([retired[pc] for pc in pcs] == [1, 1, 1, 0], "retried instructions must retire exactly once")
        stores = [r for r in bus if r["kind"] == "1" and int(r["addr"], 16) == sym["frame_a"] and r["strobes"] != "0"]
        require(len(stores) == 1 and stores[0]["strobes"] == "f" and int(stores[0]["data"], 16) == 0x12345678
                and int(traps[0]["cycle"]) < int(stores[0]["cycle"]) < int(traps[1]["cycle"]),
                "the faulting store must modify RAM only after its repair")
        writes = [(int(r["addr"], 16) - sym["leaf_pt"], int(r["data"], 16) & 0xff) for r in bus
                  if r["kind"] == "2" and r["strobes"] == "f"]
        require(writes == [(0, 0x5b), (4, 0xd7), (8, 0x53), (12, 0x5b)], f"page repair A/D updates: {writes}")
    elif name in BENCHMARK_PAGES:
        require(destinations == [(9, "M")], f"{name}: unexpected trap")
        return benchmark(name, sym, bus, counts, policy)
    return counts


def run_case(sim, image, output, wait, sym, *, policy="uncached"):
    name = image.stem
    out = output / name / f"wait{wait}"
    out.mkdir(parents=True, exist_ok=True)
    guest([sim, image, "--wait", str(wait), "--max-cycles", "150000",
           "--stats", out / "stats.json", "--bus-trace", out / "bus.csv", "--traps", out / "traps.csv",
           "--trace", out / "retire.csv"], out / "uart.log")
    counts = json.loads((out / "stats.json").read_text())
    commits = read_csv(out / "retire.csv")
    require(counts["retired"] == len(commits), "retirement count differs")
    record = audit(name, counts, read_csv(out / "bus.csv"), read_csv(out / "traps.csv"), commits, sym, policy)
    print(f"{name:5} PASS  wait={wait} cycles={counts['cycles']} "
          f"retired={counts['retired']} PTW={counts['ptw_reads']}R/{counts['ptw_writes']}W")
    return record, commits


def references(args):
    qemu = ["qemu-system-riscv32", "-M", "virt", "-cpu",
            "rv32,c=false,h=false,zfa=false,f=false,d=false,pmp=false,sstc=false",
            "-icount", "shift=0,align=off,sleep=off", "-m", "128M", "-display", "none",
            "-monitor", "none", "-serial", "stdio", "-nic", "none", "-bios", "none"]
    out = args.output / "reference"
    out.mkdir(parents=True, exist_ok=True)
    for name in args.cases:
        guest(qemu + ["-kernel", args.build / f"{name}.elf"], out / f"{name}-qemu.log")
        guest([args.sim, args.build / f"{name}.bin"], out / f"{name}-rtl.log")
        print(f"{name} PASS on QEMU and RTL")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sim", type=Path, required=True)
    parser.add_argument("--build", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--nm", required=True)
    parser.add_argument("--reference", action="store_true")
    parser.add_argument("cases", nargs="*")
    args = parser.parse_args()
    if args.reference:
        references(args)
        return
    bench = {}
    for name in args.cases:
        sym = symbols(args.nm, args.build / f"{name}.elf")
        image = args.build / f"{name}.bin"
        fast, trace0 = run_case(args.sim, image, args.output, 0, sym)
        slow, trace3 = run_case(args.sim, image, args.output, 3, sym)
        if name == "priv":
            # A timer/cycle CSR is expected to return a different value with backpressure.
            require([r["pc"] for r in trace0] == [r["pc"] for r in trace3], "interrupt control flow changed")
        else:
            require(trace0 == trace3, f"{name}: retirement changed with bus latency")
            transfers = sum(fast[k] for k in ("fetch", "data_reads", "data_writes", "ptw_reads", "ptw_writes"))
            require(slow["cycles"] - fast["cycles"] == transfers * 3, f"{name}: duplicated or missing wait")
        if name in ("seq16", "alt2"):
            bench[name] = {"image_sha256": hashlib.sha256(image.read_bytes()).hexdigest(), "wait0": fast, "wait3": slow}
    if len(bench) == 2:
        report = args.output / "uncached-baseline.json"
        report.write_text(json.dumps(bench, indent=2) + "\n")
        print(f"Baseline report: {report}")


if __name__ == "__main__":
    main()
