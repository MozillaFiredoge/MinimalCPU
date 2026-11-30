"""An integer reference for all RV32M operations; emitted rows are read by real guest code."""
import random

MASK = 2**32 - 1


def signed(n):
    return n if n < 2**31 else n - 2**32


def row(a, b):
    x, y = signed(a), signed(b)
    q = abs(x) // abs(y) if y else -1
    if y and ((x < 0) != (y < 0)):
        q = -q
    values = [a, b, a * b, (x * y) >> 32, (x * b) >> 32, (a * b) >> 32,
              q, a // b if b else MASK, x - q * y, a % b if b else a]
    return "    .word " + ", ".join(f"0x{v & MASK:08x}" for v in values)


if __name__ == "__main__":
    edges = [0, 1, 2, 0x7fffffff, 0x80000000, 0x80000001, 0xfffffffe, MASK]
    rng = random.Random(32)
    for a, b in [(a, b) for a in edges for b in edges] + [
            (rng.getrandbits(32), rng.getrandbits(32)) for _ in range(32)]:
        print(row(a, b))
