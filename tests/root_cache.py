"""Compare Sv32 translation policies on identical guest images and memory latencies."""
import argparse
import hashlib
import json
from pathlib import Path

from stage2 import read_csv, require, run_case, symbols
from tlb_pages import audit_pages


def audit_invalidation(bus, sym, policy):
    """Check the complete root/leaf/frame address sequence for every translated load."""
    frames, leaves = sym["frames"], sym["leaves"]
    actual = []
    for row in bus:
        kind, addr = int(row["kind"]), int(row["addr"], 16)
        require(row["error"] == "0", "bus error in invalidation guest")
        if kind == 2:
            require(row["strobes"] == "0", "unexpected PTE write in invalidation guest")
            actual.append((kind, addr))
        elif kind == 1 and row["strobes"] == "0" and frames <= addr < frames + 4 * 4096:
            actual.append((kind, addr))
    identity, rotated, edited = (0, 1, 2, 3), (1, 2, 3, 0), (0, 2, 1, 2)
    # Each phase starts cold. The last two columns give root3 FIFO and tlb2 LRU miss positions.
    phases = [
        ("fifo", "root_a", identity, [0, 1, 2, 0, 3, 1, 2, 0], {0, 1, 2, 4, 7}, set(range(8))),
        ("satp_a_to_b", "root_b", rotated, [3, 0, 2, 3], {0, 1, 2}, set(range(4))),
        ("sfence_after_edits", "root_b", edited, [3, 0, 2, 0], {0, 1, 2}, {0, 1, 2}),
        ("sfence_by_va", "root_b", edited, [0, 0, 2], {0, 2}, {0, 2}),
        ("satp_b_to_a", "root_a", identity, [2, 2], {0}, {0}),
    ]
    cursor = 0
    reads = {}
    for phase, root, mapping, visits, root3_misses, tlb_misses in phases:
        reads[phase] = 0
        for i, vpn in enumerate(visits):
            frame = mapping[vpn]
            expected = []
            leaf_read = policy != "tlb2" or i in tlb_misses
            if leaf_read and (policy != "root3" or i in root3_misses):
                expected.append((2, sym[root] + (256 + vpn) * 4))
                reads[phase] += 1
            if leaf_read:
                expected.append((2, leaves + frame * 4096))
            expected.append((1, frames + frame * 4096))
            observed = actual[cursor:cursor + len(expected)]
            require(observed == expected, f"{phase} load {i}: expected {expected}, observed {observed}")
            cursor += len(expected)
    require(cursor == len(actual), "unexpected trailing translation traffic")
    return reads


def compare_case(args, name, configurations):
    sym = symbols(args.nm, args.build / f"{name}.elf")
    image = args.build / f"{name}.bin"
    result = {"image_sha256": hashlib.sha256(image.read_bytes()).hexdigest()}
    reference = None
    for config, sim in configurations:
        result[config] = {}
        for wait in (0, 3):
            counts, commits = run_case(sim, image, args.output / config, wait, sym, policy=config)
            out = args.output / config / name / f"wait{wait}"
            bus = read_csv(out / "bus.csv")
            trap_rows = read_csv(out / "traps.csv")
            traps = [(r["epc"], r["cause"], r["tval"], r["target"]) for r in trap_rows]
            transfers = [(r["kind"], r["addr"], r["strobes"], r["data"], r["error"]) for r in bus if r["kind"] != "2"]
            if name == "root_cache":
                require(not traps, "unexpected exception in root-cache invalidation test")
                counts["root_reads_by_phase"] = audit_invalidation(bus, sym, config)
            if name == "tlb_pages":
                audit_pages(bus, trap_rows, sym, config)
            if reference is None:
                reference = commits, traps, transfers
                result["retire_sha256"] = hashlib.sha256((out / "retire.csv").read_bytes()).hexdigest()
            label = f"{name} {config} wait={wait}"
            require(commits == reference[0], f"{label}: retirement trace differs")
            require(traps == reference[1], f"{label}: architectural traps differ")
            require(transfers == reference[2], f"{label}: physical instruction or data transfers differ")
            result[config][f"wait{wait}"] = counts
        fast, slow = result[config]["wait0"], result[config]["wait3"]
        transactions = sum(fast[k] for k in ("fetch", "data_reads", "data_writes", "ptw_reads", "ptw_writes"))
        require(slow["cycles"] - fast["cycles"] == 3 * transactions, f"{name} {config}: incorrect wait cycles")
    reads = " -> ".join(str(result[config]["wait0"]["ptw_reads"]) for config, _ in configurations)
    print(f"{name}  PTW reads {reads}  identical retirement across configurations and waits")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("uncached", "cached", "build", "output"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    parser.add_argument("--tlb", type=Path)
    parser.add_argument("--nm", required=True)
    args = parser.parse_args()
    configurations = [("uncached", args.uncached), ("root3", args.cached)]
    cases = ["seq16", "alt2", "root_cache", "sv32", "page_retry"]
    if args.tlb:
        configurations.append(("tlb2", args.tlb))
        cases += ["same1", "tlb_pages"]
    results = {name: compare_case(args, name, configurations) for name in cases}
    report = args.output / "comparison.json"
    report.write_text(json.dumps(results, indent=2) + "\n")
    print(f"Comparison report: {report}")


if __name__ == "__main__":
    main()
