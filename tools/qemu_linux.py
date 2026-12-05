"""Boot the reference machine interactively or verify its shell over the serial port."""

import argparse
import os
from pathlib import Path
import re
import selectors
import subprocess
import sys
import time

from linux_images import prepare


def shell_marker(xlen):
    return f"GUEST_OK riscv{xlen} sv{32 if xlen == 32 else 39}"


def smoke(command, log_path, timeout, xlen=32, *, exits_on_reply=False):
    # Only the guest can assemble this reply. The echoed command contains format specifiers.
    probe = (b"while read -r key sep val; do [ \"$key\" = mmu ] && mmu=$val; done </proc/cpuinfo; "
             b"printf 'GUEST_OK %s %s\\n' \"$(uname -m)\" \"$mmu\"\n")
    reply = re.compile(rb"(?m)^" + shell_marker(xlen).encode() + rb"\r?\n")
    deadline = time.monotonic() + timeout
    log_path.parent.mkdir(parents=True, exist_ok=True)
    with log_path.open("wb") as log, subprocess.Popen(
        command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0
    ) as guest, selectors.DefaultSelector() as selector:
        selector.register(guest.stdout, selectors.EVENT_READ)
        tail = b""
        sent = False
        try:
            while time.monotonic() < deadline:
                if not selector.select(max(0, deadline - time.monotonic())):
                    break
                chunk = os.read(guest.stdout.fileno(), 8192)
                if not chunk:
                    break
                log.write(chunk)
                log.flush()
                sys.stdout.buffer.write(chunk)
                sys.stdout.buffer.flush()
                tail = (tail + chunk)[-16384:]
                if sent and reply.search(tail):
                    if exits_on_reply and guest.wait(timeout=10):
                        raise RuntimeError(f"simulator failed after shell reply; see {log_path}")
                    return
                if not sent and re.search(rb"(?:^|[\r\n])[^\r\n]{0,80}# $", tail):
                    guest.stdin.write(probe)
                    sent = True
        finally:
            guest.terminate()
            try:
                guest.wait(timeout=3)
            except subprocess.TimeoutExpired:
                guest.kill()
        raise SystemExit(f"RV{xlen} shell probe failed; see {log_path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--cache", type=Path, default=Path("build/linux"),
                        help="download and verify the pinned firmware, kernel and initramfs here")
    source.add_argument("--images", type=Path,
                        help="boot an existing directory of user-supplied images as-is")
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--xlen", type=int, choices=(32, 64), default=32)
    parser.add_argument("--timeout", type=int, default=60)
    parser.add_argument("--log", type=Path, default=Path("build/qemu-serial.log"))
    args = parser.parse_args()
    images = args.images if args.images is not None else args.cache
    if args.images is None:
        if args.xlen != 32:
            parser.error("specify --images for RV64 (make rv64-linux-images)")
        prepare(images)
    for name in ("fw_dynamic.bin", "Image", "rootfs.gz"):
        if not (images / name).is_file():
            parser.error(f"missing boot image: {images / name}")
    command = [
        f"qemu-system-riscv{args.xlen}", "-machine", "virt", "-cpu",
        f"rv{args.xlen},c=false,f=false,d=false,h=false,zfa=false,sstc=false,"
        "zba=false,zbb=false,zbc=false,zbs=false,zicbom=false,zicboz=false"
        + (",sv48=false,sv57=false" if args.xlen == 64 else ""),
        "-smp", "1", "-m", "128M",
        "-nic", "none", "-no-reboot", "-bios", str(images / "fw_dynamic.bin"),
        "-kernel", str(images / "Image"), "-initrd", str(images / "rootfs.gz"),
        "-append", "console=ttyS0,115200 earlycon=sbi rdinit=/init",
    ]
    if args.smoke:
        command.extend(["-display", "none", "-monitor", "none", "-serial", "stdio"])
        smoke(command, args.log, args.timeout, args.xlen)
    else:
        command.append("-nographic")
        os.execvp(command[0], command)


if __name__ == "__main__":
    main()
