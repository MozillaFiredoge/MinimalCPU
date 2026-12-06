"""Compare RV64 retirement, traps and data transfers, and measure fixed Sv39 windows."""
import argparse
import hashlib
import json
from pathlib import Path

from rv64 import without_cycles
from stage2 import guest, read_csv, require, symbols


def audit_redirects(sym, commits, timing, bus, traps, pipelined):
    base = sym["BASE"]
    gap = base + 4096
    switch = base + 0x2000
    expected = [(12, gap, gap), (1, gap, gap),
                (12, base + 0x5000, base + 0x5000), (13, base + 0x6ffc, 0x4000000000),
                (9, switch + sym["remapped"] - sym["switch_final"] + 4, 0)]
    require([(int(t["cause"], 16), int(t["epc"], 16), int(t["tval"], 16)) for t in traps] == expected
            and all(t["target"] == "M" for t in traps), "incorrect precise trap sequence")
    at_pc = {}
    for insn, counters in zip(commits, timing):
        at_pc.setdefault(int(insn["pc"], 16), []).append(int(counters["cycle"]))
    require(sym["wrong_store"] not in at_pc and base + 0x6ffc not in at_pc,
            "wrong-path store or faulting load committed")
    require(at_pc[gap - 4][0] < at_pc[base][0] < at_pc[gap - 4][1] < int(traps[0]["cycle"])
            and at_pc[gap - 4][2] < at_pc[base][1] < at_pc[gap - 4][3] < int(traps[1]["cycle"]),
            "taken/fall-through edge ordering")
    require(at_pc[base + 0x4ffc][0] < int(traps[2]["cycle"]), "younger fetch fault overtook MUL")

    def transfers(kind, addr):
        return [r for r in bus if r["kind"] == kind and int(r["addr"], 16) == addr]

    # The first taken branch actually walks the invalid leaf. The second taken
    # branch sees a valid translation and gets an error from the physical bus.
    leaf = transfers("2", sym["leaf_a"] + 8)
    wrong_walks = [r for r in leaf if at_pc[gap - 4][0] <= int(r["cycle"]) < at_pc[base][0]]
    require(len(wrong_walks) == int(pipelined) and all(int(r["data"], 16) == 0 for r in wrong_walks),
            "missing or spurious wrong-path walk of the invalid PTE")
    errors = transfers("0", 0x180000000)
    require(len(errors) == 1 + int(pipelined) and all(r["error"] == "1" for r in errors)
            and sum(at_pc[gap - 4][2] <= int(r["cycle"]) < at_pc[base][1] for r in errors) == int(pipelined),
            "wrong-path instruction access fault was not exercised")
    ad = [r for r in leaf if r["strobes"] != "0"]
    accessed_pte = (0x180000000 >> 2) | 0x4b
    require(len(ad) == 1 and ad[0]["strobes"] == "ff" and int(ad[0]["data"], 16) == accessed_pte,
            "instruction fetch must set A and preserve D")
    require(len(transfers("0", sym["wrong_store"])) == int(pipelined), "wrong-path fetch coverage")
    require(not transfers("0", sym["data_page"]), "non-executable page reached physical instruction bus")

    patched = sym["rewritten"]
    word_lane = patched & 7
    stores = [r for r in transfers("1", patched & ~7) if int(r["strobes"], 16) == 15 << word_lane]
    require(len(stores) == 1 and ((int(stores[0]["data"], 16) >> (word_lane * 8)) & 0xffffffff) == 0x00200993
            and int(stores[0]["cycle"]) < at_pc[sym["code_fence"]][0], "code patch missing before FENCE.I")

    def refetched(barrier, virt, phys):
        return any(at_pc[barrier][0] < int(r["cycle"]) <= at_pc[virt][0] for r in transfers("0", phys & ~7))
    require(refetched(sym["code_fence"], patched, patched), "missing post-FENCE.I fetch")
    require(refetched(switch, switch + 4, sym["switch_new"] + 4), "satp used the stale code frame")
    fence = switch + sym["remap_fence"] - sym["switch_new"]
    require(refetched(fence, fence + 4, sym["remapped"]), "SFENCE.VMA used the stale code frame")


def audit_fetch_buffer(sym, commits, timing, bus, traps, config):
    cycles = {int(r["pc"], 16): int(t["cycle"]) for r, t in zip(commits, timing)}
    fetches = [(int(r["cycle"]), int(r["addr"], 16), int(r["data"], 16)) for r in bus if r["kind"] == "0"]

    # Each barrier occupies the low word. Both sides must read the same PA from the bus.
    for before, after in (("code_fence", "patched"), ("write_satp", "after_satp"), ("fence_mapping", "after_sfence")):
        addr = sym[before]
        require(addr % 8 == 0 and sym[after] == addr + 4, f"{before}: guest beat layout")
        require(any(a == addr and c <= cycles[addr] for c, a, _ in fetches) and
                any(a == addr and cycles[addr] < c <= cycles[addr + 4] for c, a, _ in fetches),
                f"{before}: upper word was not refetched after serialization")

    fence = sym["code_fence"]
    stores = [int(r["cycle"]) for r in bus if r["kind"] == "1" and int(r["addr"], 16) == fence
              and r["strobes"] == "f0" and int(r["data"], 16) >> 32 == 0x00200493]
    require(len(stores) == 1 and stores[0] < cycles[fence], "code patch must precede FENCE.I")
    if config != "multicycle":
        require(any(a == fence and c < stores[0] and d >> 32 == 0x00100493 for c, a, d in fetches),
                "FENCE.I must exercise a prefetched stale upper word")
    require(any(a == fence and cycles[fence] < c <= cycles[fence + 4] and d >> 32 == 0x00200493
                for c, a, d in fetches), "post-FENCE.I fetch did not see the patch")

    # A cold virtual alias needs a real PTW and A writeback, even with its physical beat resident.
    alias_pc = sym["alias_after"] - sym["ALIAS_DELTA"]
    jump = sym["alias_jump"]
    pte = [r for r in bus if r["kind"] == "2" and int(r["addr"], 16) == sym["root"] + 8]
    require([(r["strobes"], int(r["data"], 16)) for r in pte] ==
            [("0", 0x2000000b), ("ff", 0x2000004b)], "incorrect A update on the cold alias")
    walk_done = int(pte[1]["cycle"])
    require(cycles[jump] < int(pte[0]["cycle"]) < walk_done < cycles[alias_pc], "alias walk ordering")
    require(sum(a == jump and walk_done < c <= cycles[alias_pc] for c, a, _ in fetches) ==
            int(config != "fetch_buffer"), "alias must reuse the resident physical beat only with the buffer")

    # SRET drops privilege between the two halves of a resident supervisor-only beat.
    denied = sym["user_denied"] - sym["ALIAS_DELTA"]
    require(len(traps) == 1 and (traps[0]["target"], int(traps[0]["cause"], 16),
            int(traps[0]["epc"], 16), int(traps[0]["tval"], 16)) == ("M", 12, denied, denied)
            and denied not in cycles, "expected precise U-mode instruction page fault")
    require(any(a == sym["drop_to_user"] and cycles[alias_pc] <= c <= cycles[denied - 4]
                for c, a, _ in fetches) and not any(cycles[denied - 4] < c <= int(traps[0]["cycle"])
                for c, _, _ in fetches), "denied upper word must fault before reaching the bus")


def windows(sym, commits, timing, bus, pipelined, wait):
    result = {}
    pcs = [int(r["pc"], 16) for r in commits]
    for name, size in (("alu", 128), ("branch", 288), ("load_use", 128)):
        start = pcs.index(sym[name + "_start"])
        last = max(i for i, pc in enumerate(pcs) if pc == sym[name + "_last"])
        require(last - start == size, f"{name}: wrong instruction count")
        delta = {k: int(timing[last][k]) - int(timing[start][k]) for k in timing[last]}
        cycles = delta.pop("cycle")
        require(delta.pop("order") == size, f"{name}: commit/timing mismatch")
        lo, hi = int(timing[start]["cycle"]), int(timing[last]["cycle"])
        require(delta["fetch"] == sum(r["kind"] == "0" and lo < int(r["cycle"]) <= hi for r in bus),
                f"{name}: fetch counter disagrees with physical transactions")
        gaps = [int(timing[i]["cycle"]) - int(timing[i - 1]["cycle"]) for i in range(start + 1, last + 1)]
        redirects = sum(int(r["next_pc"], 16) != int(r["pc"], 16) + 4 for r in commits[start + 1:last + 1])
        require(redirects == (95 if name == "branch" else 0), f"{name}: wrong branch path")
        require(delta["data_reads"] == (64 if name == "load_use" else 0) and
                delta["data_writes"] == delta["ptw_reads"] == delta["ptw_writes"] == 0,
                f"{name}: measurement must be inside the warm Sv39 mapping")
        if name == "alu" and wait == 0:
            require(set(gaps) == {1 if pipelined else 2}, f"{name}: retirement intervals {set(gaps)}")
        result[name] = dict(retired=size, cycles=cycles, cpi=cycles / size, redirects=redirects, **delta)
        print(f"  {name:8} {size} commits, {cycles:4} cycles, CPI {cycles / size:.3f}, "
              f"fetch {delta['fetch']}, redirects {redirects}, bus waits "
              f"{delta['fetch_wait'] + delta['data_wait'] + delta['ptw_wait']}")
    return result


def run_case(args, name, configurations):
    image = args.build / (name + ".bin")
    sym = symbols(args.nm, image.with_suffix(".elf"))
    expected = None
    report = {"image_sha256": hashlib.sha256(image.read_bytes()).hexdigest()}
    bus_trace = "--bus-trace-full" if args.fetch_buffer else "--bus-trace"
    for config, sim in configurations:
        report[config] = {}
        for wait in (0, 3):
            out = args.output / name / config / f"wait{wait}"
            out.mkdir(parents=True, exist_ok=True)
            guest([sim, image, "--wait", str(wait), "--max-cycles", "200000", "--trace", out / "retire.csv",
                   bus_trace, out / "bus.csv", "--traps", out / "traps.csv", "--stats", out / "stats.json",
                   "--timing", out / "timing.csv"], out / "uart.log")
            commits, bus, traps, timing = (read_csv(out / f"{f}.csv") for f in ("retire", "bus", "traps", "timing"))
            stats = json.loads((out / "stats.json").read_text())
            require(len(commits) == len(timing) == stats["retired"], "timing/retirement count mismatch")
            require(all(a["order"] == b["order"] for a, b in zip(commits, timing)), "timing/retirement order")
            digest = hashlib.sha256((out / "retire.csv").read_bytes()).hexdigest()
            architect = (digest, without_cycles(traps), without_cycles(row for row in bus if row["kind"] == "1"))
            if expected is None:
                expected = architect
            require(architect == expected, f"{name}/{config}/wait{wait}: commits, traps or data transfers differ")
            print(f"{name} {config} wait={wait} PASS, {stats['retired']} commits")
            row = dict(stats=stats, retire_sha256=digest)
            if name == "rv64_pipeline_bench":
                row["windows"] = windows(sym, commits, timing, bus, config != "multicycle", wait)
            if name == "rv64_fetch_redirect":
                audit_redirects(sym, commits, timing, bus, traps, config != "multicycle")
            if name == "rv64_fetch_buffer":
                audit_fetch_buffer(sym, commits, timing, bus, traps, config)
            report[config][f"wait{wait}"] = row
    return report


def buffer_savings(bench):
    savings = {}
    for wait, reference in bench["pipeline"].items():
        savings[wait] = {}
        for name, old in reference["windows"].items():
            new = bench["fetch_buffer"][wait]["windows"][name]
            delta = {key: old[key] - new[key] for key in ("fetch", "cycles")}
            require(delta["fetch"] > 0 and (name == "branch" or delta["fetch"] == 64),
                    f"{name}/{wait}: unexpected physical fetch savings {delta['fetch']}")
            require(delta["cycles"] >= 0 and (wait != "wait3" or delta["cycles"] > 0),
                    f"{name}/{wait}: unexpected cycle savings {delta['cycles']}")
            savings[wait][name] = delta
            print(f"  {wait} {name:8} saved {delta['fetch']} fetches and {delta['cycles']} cycles")
    return savings


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("build", "reference", "output"):
        parser.add_argument("--" + key, type=Path, required=True)
    parser.add_argument("--pipeline", type=Path, help="omit to capture the multicycle benchmark baseline")
    parser.add_argument("--fetch-buffer", type=Path, help="also compare the pipeline with one buffered fetch beat")
    parser.add_argument("--nm", default="riscv64-unknown-elf-nm")
    args = parser.parse_args()
    configurations = [("multicycle", args.reference)]
    cases = ["rv64_pipeline_bench"]
    if args.pipeline:
        configurations.append(("pipeline", args.pipeline))
        cases += ["rv64_isa", "rv64_sv39", "rv64_fetch_redirect"]
    if args.fetch_buffer:
        if not args.pipeline:
            parser.error("--fetch-buffer requires --pipeline for the unbuffered comparison")
        configurations.append(("fetch_buffer", args.fetch_buffer))
        cases.append("rv64_fetch_buffer")
    report = {case: run_case(args, case, configurations) for case in cases}
    if args.fetch_buffer:
        report["fetch_buffer_savings"] = buffer_savings(report["rv64_pipeline_bench"])
    (args.output / "comparison.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
