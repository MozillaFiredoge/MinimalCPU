"""Boot Linux on the RTL hart using OpenSBI, a matching device tree and initramfs."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from linux_images import prepare
from qemu_linux import shell_marker, smoke


ROOT = Path(__file__).resolve().parents[1]
FW, KERNEL, INITRD, DTB = 0x80100000, 0x80400000, 0x86000000, 0x87000000


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sim", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--xlen", type=int, choices=[32, 64], default=32)
    parser.add_argument("--cross", default="riscv64-unknown-elf-")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--images", type=Path)
    source.add_argument("--cache", type=Path)
    goal = parser.add_mutually_exclusive_group()
    goal.add_argument("--interactive", action="store_true")
    goal.add_argument("--smoke", action="store_true", help="run a command through the guest shell")
    parser.add_argument("--timeout", type=int, default=300, help="shell probe wall-clock limit in seconds")
    parser.add_argument("--max-cycles", type=int, help="maximum simulated cycles (500M for automated boots)")
    parser.add_argument("--wait", type=int, default=0, help="wait cycles per physical bus transaction")
    args = parser.parse_args()
    if args.wait < 0:
        parser.error("--wait must be nonnegative")
    images = args.images or args.cache
    if args.cache:
        if args.xlen != 32:
            parser.error("--cache provides the pinned RV32 images")
        prepare(images)
    fw, kernel, initrd = (images / name for name in ("fw_dynamic.bin", "Image", "rootfs.gz"))
    if not all(p.is_file() for p in (fw, kernel, initrd)):
        parser.error(f"missing fw_dynamic.bin, Image or rootfs.gz in {images}")
    kernel_bytes = kernel.read_bytes()
    if kernel_bytes[56:60] != b"RSC\x05" or len(kernel_bytes) + KERNEL > INITRD:
        parser.error("expected an uncompressed RISC-V Linux Image fitting below the initramfs")
    if initrd.stat().st_size + INITRD > DTB or fw.stat().st_size + FW > KERNEL:
        parser.error("firmware or initramfs exceeds its load region")
    out = args.output
    out.mkdir(parents=True, exist_ok=True)
    entry, dtb, stats = out / "entry.bin", out / "platform.dtb", out / "stats.json"
    template = (ROOT / "sw/linux/platform.dts.in").read_text()
    for name, value in dict(XLEN=args.xlen, PAGING="sv32" if args.xlen == 32 else "sv39",
                            INITRD=hex(INITRD), INITRD_END=hex(INITRD + initrd.stat().st_size)).items():
        template = template.replace(f"@{name}@", str(value))
    subprocess.run(["dtc", "-I", "dts", "-O", "dtb", "-p", "4096", "-o", dtb],
                   input=template.encode(), check=True)
    abi, emulation = ("ilp32", "elf32lriscv") if args.xlen == 32 else ("lp64", "elf64lriscv")
    obj, elf = out / "entry.o", out / "entry.elf"
    subprocess.run([args.cross + "as", f"-march=rv{args.xlen}i_zicsr", "-mabi=" + abi, "-mno-relax",
                    "--defsym", f"XLEN={args.xlen}", "--defsym", f"FW_ADDR={FW}", "--defsym", f"DTB_ADDR={DTB}",
                    "--defsym", f"KERNEL_ADDR={KERNEL}", "-o", obj, ROOT / "sw/linux/entry.S"], check=True)
    subprocess.run([args.cross + "ld", "-m", emulation, "--no-relax", "-T", ROOT / "sw/link.ld",
                    "-o", elf, obj], check=True)
    subprocess.run([args.cross + "objcopy", "-O", "binary", elf, entry], check=True)
    limit = args.max_cycles if args.max_cycles is not None else ((1 << 64) - 1 if args.interactive else 500_000_000)
    command = [args.sim, entry, "--max-cycles", str(limit), "--wait", str(args.wait), "--stats", stats]
    for address, path in ((FW, fw), (KERNEL, kernel), (INITRD, initrd), (DTB, dtb)):
        command += ["--load", hex(address), path]
    if args.interactive:
        os.execv(args.sim, command + ["--uart-stdin"])
    log = out / "uart.log"
    if args.smoke:
        smoke(command + ["--uart-stdin", "--until-uart-line", shell_marker(args.xlen)], log,
              args.timeout, args.xlen, exits_on_reply=True)
    else:
        with log.open("wb") as stream:
            subprocess.run(command + ["--until-uart-line", "Linux version "], stdout=stream, check=True)
    serial = log.read_bytes()
    if not args.smoke:
        sys.stdout.buffer.write(serial)
    banner = re.search(rb"(?m)^\[\s*\d+\.\d+\] (Linux version [^\r\n]+)\r?$", serial)
    counts = json.loads(stats.read_text())
    if not banner or banner[1] not in kernel_bytes or not counts["ptw_reads"]:
        raise SystemExit(f"missing guest kernel banner or hardware page-table reads; see {log}")
    stage = "shell" if args.smoke else "early console"
    print(f"RV{args.xlen} Linux {stage} verified at cycle {counts['cycles']} "
          f"with {counts['ptw_reads']} physical PTE reads")


if __name__ == "__main__":
    main()
