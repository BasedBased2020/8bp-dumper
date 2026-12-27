#!/usr/bin/env python3
"""Dump Objective-C class layouts from the 8 Ball Pool arm64 Mach-O.

Tested against: com.miniclip.8ballpoolmult 56.36.1 decrypted IPA, main binary "pool".
Usage:
    python objc_offsets.py /path/to/pool --json offsets_all.json --core core_offsets.txt

Resolution notes:
  * File is built with LC_DYLD_CHAINED_FIXUPS, so pointers in __DATA_CONST are
    chained rebase pointers.  A 64-bit rebase pointer is:
        target = value & 0xfffffffff      (36 bits)
        address = image_base + target     (image base = 0x100000000 for this binary)
    bit 63 clear = rebase, set = bind (external symbol, not needed here).
  * __objc_classlist entries are 8-byte pointers to class_t.  class_t on arm64:
        +0x00 isa, +0x08 superclass, +0x10 cache (16 bytes), +0x20 data bits
    data bits (after rebase) -> class_ro_t.
  * class_ro_t:
        +0x00 flags(+4 instanceStart) +0x08 instanceSize +0x0c reserved
        +0x10 ivarLayout +0x18 name +0x20 baseMethods +0x28 protocols
        +0x30 ivars +0x38 weakIvarLayout +0x40 properties
  * ivar_list_t: u32 entsize, u32 count, then ivar_t entries:
        +0x00 int32* offset, +0x08 name, +0x10 type, +0x18 alignment, +0x1c size
The offsets printed are relative to the start of the instance (what you add to
an object pointer), NOT virtual addresses and NOT static executable offsets.
"""
import argparse
import json
import struct
import sys

IMAGE_BASE = 0x100000000
CLASS_RO_DATA_MASK = 0x00007ffffffffff8

CORE_CLASSES = [
    "GameManager", "VisualCue", "VisualCueWide", "VisualCueBallControl",
    "VisualEnglishControl", "Table", "Ball", "BallManager", "PoolPlayer",
    "LocalPoolPlayer", "RemotePoolPlayer", "GameControls", "TablePocket",
    "TableBallEvent", "TableCollisionEvent", "AimEvent", "AimModeDelayedInputAction",
    "GameHUD",
]


class MachO:
    def __init__(self, path):
        self.data = open(path, "rb").read()
        if struct.unpack_from("<I", self.data, 0)[0] != 0xFEEDFACF:
            raise SystemExit("not a little-endian 64-bit Mach-O")
        self.base = IMAGE_BASE
        self.sections = {}
        self._parse_load_commands()

    def _parse_load_commands(self):
        data = self.data
        ncmds = struct.unpack_from("<I", data, 16)[0]
        off = 32
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from("<2I", data, off)
            if cmd == 0x19:  # LC_SEGMENT_64
                seg = data[off + 8:off + 24].split(b"\0")[0].decode()
                nsects = struct.unpack_from("<I", data, off + 64)[0]
                s = off + 72
                for _ in range(nsects):
                    sect = data[s:s + 16].split(b"\0")[0].decode()
                    addr, size, soff = struct.unpack_from("<QQI", data, s + 32)
                    self.sections[(seg, sect)] = (addr, size, soff)
                    s += 80
            off += cmdsize

    def off(self, va):
        return va - self.base

    def u32(self, va):
        return struct.unpack_from("<I", self.data, self.off(va))[0]

    def u64(self, va):
        return struct.unpack_from("<Q", self.data, self.off(va))[0]

    def rebase(self, value):
        if not value or (value >> 63) & 1:
            return 0
        return self.base + (value & 0xFFFFFFFFF)

    def cstr(self, va, limit=512):
        if not va:
            return ""
        o = self.off(va)
        if o < 0 or o >= len(self.data):
            return ""
        e = self.data.find(b"\0", o, o + limit)
        if e < 0:
            e = min(o + limit, len(self.data))
        return self.data[o:e].decode("utf-8", "replace")

    def classes(self):
        addr, size, soff = self.sections[("__DATA_CONST", "__objc_classlist")]
        out = {}
        for i in range(size // 8):
            raw = struct.unpack_from("<Q", self.data, soff + i * 8)[0]
            cls = self.base + (raw & 0xFFFFFFFFF)
            try:
                ro = self.rebase(self.u64(cls + 32)) & CLASS_RO_DATA_MASK
                if not (self.base <= ro < self.base + len(self.data)):
                    continue
                name = self.cstr(self.rebase(self.u64(ro + 24)))
            except Exception:
                continue
            if name:
                out[name] = (cls, ro)
        return out

    def ivars(self, ro):
        raw = self.u64(ro + 48)
        if not raw:
            return []
        p = self.rebase(raw)
        entsize = self.u32(p) & 0xFFFF
        count = self.u32(p + 4)
        if entsize < 32:
            entsize = 32
        res = []
        q = p + 8
        for _ in range(count):
            try:
                offp = self.rebase(self.u64(q))
                name = self.cstr(self.rebase(self.u64(q + 8)))
                typ = self.cstr(self.rebase(self.u64(q + 16)))
                sz = self.u32(q + 28)
                inside = self.base <= offp and offp + 4 <= self.base + len(self.data)
                offset = self.u32(offp) if inside else None
                if name:
                    res.append({"name": name, "offset": offset, "size": sz, "type": typ})
            except Exception:
                pass  # malformed / non-standard metadata entry; leave it out of the map
            q += entsize
        return res

    def methods(self, ro):
        """Relative method list -> [(selector, imp)] (IMP only needed for disassembly)."""
        raw = self.u64(ro + 32)
        if not raw:
            return []
        mp = self.rebase(raw)
        first = self.u32(mp)
        entsize = first & 0xFFFF
        count = self.u32(mp + 4)
        relative = bool(first & 0x80000000)
        res = []
        q = mp + 8
        for _ in range(min(count, 4000)):
            try:
                if relative:
                    noff = struct.unpack_from("<i", self.data, self.off(q))[0]
                    name = self.cstr(self.rebase(self.u64(q + noff)))
                    ioff = struct.unpack_from("<i", self.data, self.off(q + 8))[0]
                    res.append((name, q + 8 + ioff))
                else:
                    res.append((self.cstr(self.rebase(self.u64(q))), self.rebase(self.u64(q + 16))))
            except Exception:
                pass
            q += entsize if entsize >= 12 else 12
        return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("binary")
    ap.add_argument("--json")
    ap.add_argument("--core")
    args = ap.parse_args()
    m = MachO(args.binary)
    classes = m.classes()
    dump = {}
    for name, (cls, ro) in classes.items():
        dump[name] = {"instance_size": m.u32(ro + 8), "ivars": m.ivars(ro)}
        dump[name]["ivars"] = [iv for iv in dump[name]["ivars"] if iv["offset"] is not None]
    if args.json:
        with open(args.json, "w", encoding="utf-8") as f:
            json.dump({"image_base": hex(IMAGE_BASE), "classes": dump}, f, indent=1)
        print("wrote", args.json, "classes", len(dump))
    if args.core:
        with open(args.core, "w", encoding="utf-8") as f:
            f.write("8 Ball Pool iOS 56.36.1 - Objective-C class layouts\n")
            f.write("Source: decrypted arm64 Mach-O 'pool', image base 0x100000000\n")
            f.write("Offsets are instance-relative. Add them to the object pointer.\n\n")
            for cn in CORE_CLASSES:
                if cn not in dump:
                    f.write("=== %s (missing) ===\n\n" % cn)
                    continue
                c = dump[cn]
                f.write("=== %s  instanceSize=%d (0x%x)  ivars=%d ===\n" % (cn, c["instance_size"], c["instance_size"], len(c["ivars"])))
                for iv in c["ivars"]:
                    f.write("  +0x%-4x  %-4d  %-46s %s\n" % (iv["offset"], iv["size"], iv["name"], iv["type"][:140]))
                f.write("\n")
        print("wrote", args.core)


if __name__ == "__main__":
    main()
