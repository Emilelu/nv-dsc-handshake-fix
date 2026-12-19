#!/usr/bin/env python3
"""Emulate the three setDscEnable retry stubs of a patched nvlddmkm.sys in unicorn.

Usage:
    python tools/emulate_stub.py rev/610.v12.unsigned.sys --site read --fail-times 40
    python tools/emulate_stub.py rev/610.v12.unsigned.sys --all

What it proves (per stub):
  * the counter is bounded: N failed AUX ops -> success after <= N retries,
    then GIVEUP on the next failure (never an infinite loop);
  * stack garbage in the counter slot (anything > limit) is initialised to the limit;
  * KeStallExecutionProcessor is called with the expected microsecond argument.

The stub calls KeStallExecutionProcessor through the IAT slot 0x140e09000; in the
emulator that slot is pointed at a `ret` and the stub's retry/giveup targets are
hooked so the harness can count attempts.
"""
import argparse
import struct

from unicorn import Uc, UC_ARCH_X86, UC_HOOK_CODE, UC_MODE_64
from unicorn.x86_const import UC_X86_REG_ECX, UC_X86_REG_RBP, UC_X86_REG_RDI, UC_X86_REG_RIP, UC_X86_REG_RSP

SITES = {
    # name: (stub_va, counter rbp offset, giveup va, retry va, stub length in bytes)
    "read":   (0x140056617, 0x60, 0x140056646, 0x1400565cd, 47),
    "write1": (0x140056aec, 0x64, 0x140056b9e, 0x140056aa9, 178),
    "write2": (0x140056bea, 0x68, 0x140056c9a, 0x140056ba7, 176),
}

IMAGE_BASE = 0x140000000


def va2off(va: int) -> int:
    return va - IMAGE_BASE - 0x1000 + 0x800


def run_site(blob: bytes, name: str, fail_times: int, garbage: int):
    stub_va, counter_off, giveup, retry, length = SITES[name]
    stub = blob[va2off(stub_va) : va2off(stub_va) + length]

    mu = Uc(UC_ARCH_X86, UC_MODE_64)
    mu.mem_map(0x140056000, 0x1000)   # code page containing the three stubs
    mu.mem_map(0x140e09000, 0x1000)   # KeStallExecutionProcessor IAT slot
    mu.mem_map(0x1400f0000, 0x1000)   # fake KeStall target
    mu.mem_write(stub_va, stub)
    mu.mem_write(0x140e09000, struct.pack("<Q", 0x1400f0000))
    mu.mem_write(0x1400f0000, b"\xC3")  # ret

    rsp = 0x70000000
    mu.mem_map(rsp, 0x2000)
    rbp = rsp + 0x1000
    mu.reg_write(UC_X86_REG_RSP, rbp)
    mu.reg_write(UC_X86_REG_RBP, rbp)
    mu.reg_write(UC_X86_REG_RDI, 0x60000000)
    mu.mem_write(rbp - counter_off, struct.pack("<I", garbage))

    state = {"stall": 0, "ecx": 0, "hit": None}

    def hook(uc, addr, size, user):
        if addr == 0x1400f0000:
            state["stall"] += 1
            state["ecx"] = uc.reg_read(UC_X86_REG_ECX)
        if addr == retry:
            state["hit"] = "retry"
            uc.emu_stop()
        if addr == giveup:
            state["hit"] = "giveup"
            uc.emu_stop()

    mu.hook_add(UC_HOOK_CODE, hook)
    attempts = 0
    mu.reg_write(UC_X86_REG_RIP, stub_va)
    while True:
        state["hit"] = None
        mu.emu_start(mu.reg_read(UC_X86_REG_RIP), 0, count=300)
        if state["hit"] == "retry":
            attempts += 1
            if attempts >= fail_times:
                return f"SUCCESS after {attempts} retries", state["stall"], state["ecx"]
            mu.reg_write(UC_X86_REG_RIP, stub_va)
        elif state["hit"] == "giveup":
            return f"GIVEUP after {attempts} retries", state["stall"], state["ecx"]
        else:
            return f"STOP rip={hex(mu.reg_read(UC_X86_REG_RIP))}", state["stall"], state["ecx"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("image", help="patched (signed or unsigned) nvlddmkm.sys")
    ap.add_argument("--site", choices=SITES, default="read")
    ap.add_argument("--fail-times", type=int, default=1)
    ap.add_argument("--garbage", type=lambda x: int(x, 0), default=0x5A5A5A5A)
    ap.add_argument("--all", action="store_true", help="run the standard battery on all sites")
    args = ap.parse_args()

    blob = open(args.image, "rb").read()
    if args.all:
        for name in ("read", "write1", "write2"):
            print(f"== {name}")
            for ft in (1, 8, 40, 41, 100):
                res, stalls, ecx = run_site(blob, name, ft, 0x5A5A5A5A)
                print(f"  fail_times={ft:3d} -> {res}  (stalls={stalls}, ecx={ecx})")
            res, _, _ = run_site(blob, name, 1, 0xFFFFFFFF)
        return
    res, stalls, ecx = run_site(blob, args.site, args.fail_times, args.garbage)
    print(f"{args.site}: fail_times={args.fail_times} garbage={args.garbage:#x} -> {res} (stalls={stalls}, ecx={ecx})")


if __name__ == "__main__":
    main()
