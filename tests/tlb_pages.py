"""Check physical traffic for the marked instructions in sw/tlb_pages.S."""
from stage2 import require


def audit_pages(bus, traps, sym, policy):
    small, base = sym["SMALL"], sym["PBASE"]
    root = sym["root_pt"]
    large_root, next_root, small_root = root + 1024, root + 1028, root + 1032
    x_leaf, rw_leaf = sym["leaf_pt"], sym["leaf_pt"] + 4
    x_frame, rw_frame = sym["frame_x"], sym["frame_rw"]

    expected_faults = [(13, sym["no_sum"], small + 4), (13, sym["no_mxr"], small + 4),
                       (15, sym["no_write"], small + 4), (13, sym["user_to_s"], small),
                       (12, small, small)]
    observed = [(int(r["cause"], 16), int(r["epc"], 16), int(r["tval"], 16)) for r in traps]
    require(observed == expected_faults and all(r["target"] == "M" for r in traps),
            f"{policy}: wrong permission faults: {observed}")
    require(all(r["error"] == "0" for r in bus), f"{policy}: unexpected physical access fault")

    writes = [(int(r["addr"], 16), int(r["data"], 16), int(r["strobes"], 16)) for r in bus
              if r["kind"] == "2" and r["strobes"] != "0"]
    require(writes == [(large_root, (base >> 2) | 0x47, 15), (large_root, (base >> 2) | 0xc7, 15),
                       (x_leaf, (x_frame >> 2) | 0x59, 15), (rw_leaf, (rw_frame >> 2) | 0x57, 15),
                       (rw_leaf, (rw_frame >> 2) | 0xd7, 15)], f"{policy}: incorrect A/D writes: {writes}")
    if policy != "tlb2":
        return

    def pte(addr):
        return (2, addr, 0)

    def update(addr):
        return (2, addr, 15)

    def load(addr):
        return (1, addr, 0)

    def store(addr):
        return (1, addr, 15)

    expected = {
        "mega_fill": [pte(large_root), update(large_root), load(base)],
        "mega_middle": [load(base + 0x123034)],
        "mega_end": [load(base + 0x3ffffc)],
        "mega_set_d": [pte(large_root), update(large_root), store(base + 0x3ffffc)],
        "mega_dirty_hit": [store(base)],
        "mega_next": [pte(next_root), load(base + 0x400000)],
        "x_fill": [pte(small_root), pte(x_leaf), update(x_leaf), load(x_frame)],
        "x_hit": [load(x_frame + 4)],
        "no_sum": [], "no_mxr": [], "no_write": [],
        "rw_fill": [pte(small_root), pte(rw_leaf), update(rw_leaf), load(rw_frame)],
        "failed_sc": [],
        "warm_lr": [load(rw_frame)],
        "set_d_sc": [pte(small_root), pte(rw_leaf), update(rw_leaf), store(rw_frame)],
        "rw_hit": [load(rw_frame)],
        "x_after_refill": [load(x_frame)],
        "remap_4k": [pte(small_root), pte(x_leaf), load(rw_frame)],
        "user_to_s": [],
        "remap_4m": [pte(small_root), load(base)],
        "remap_offset": [load(base + 0x1000)],
        "nx_jump": [],
    }
    # M-mode fetches delimit each access, including faults and a failed SC with no data transfer.
    markers = {sym[key]: key for key in expected}
    transactions = {}
    marker = None
    for row in bus:
        kind, addr = int(row["kind"]), int(row["addr"], 16)
        if kind == 0:
            marker = markers.get(addr)
            if marker is not None:
                require(marker not in transactions, f"unexpected repeated fetch of {marker}")
                transactions[marker] = []
        elif marker is not None:
            transactions[marker].append((kind, addr, int(row["strobes"], 16)))
    for marker, sequence in expected.items():
        require(transactions.get(marker) == sequence,
                f"{marker}: expected {sequence}, observed {transactions.get(marker)}")
