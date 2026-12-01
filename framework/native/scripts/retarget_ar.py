#!/usr/bin/env python3
"""Copy a macOS static archive (one architecture, arm64 or x86_64), retargeting every Mach-O member's
LC_BUILD_VERSION in place: platform 2 = iOS, 7 = iOS Simulator, 6 = Mac Catalyst; minos and sdk both set to
<minos> (for Catalyst the iOS deployment target, as clang writes for -target <arch>-apple-ios17.0-macabi).
usage: retarget_ar.py <platform-number> <minos> in.a out.a"""
import os, struct, sys, tempfile
plat = int(sys.argv[1]); major, minor = (int(x) for x in sys.argv[2].split('.'))
minos = (major << 16) | (minor << 8)
out_path = sys.argv[4]
b = bytearray(open(sys.argv[3], 'rb').read())
assert b[:8] == b'!<arch>\n'
off, n, macho, patched = 8, 0, 0, 0
while off < len(b):
    if off + 60 > len(b):
        raise SystemExit(f"{sys.argv[3]}: truncated archive member header at {off}")
    hdr = b[off:off + 60]
    name = hdr[:16].decode().strip()
    size = int(hdr[48:58].decode().strip())
    data = off + 60
    end = data + size
    if end > len(b):
        raise SystemExit(f"{sys.argv[3]}: truncated archive member {name}")
    if name.startswith('#1/'):
        nl = int(name[3:])
        if data + nl > end:
            raise SystemExit(f"{sys.argv[3]}: truncated extended name for {name}")
        name = b[data:data + nl].rstrip(b'\0').decode()
        body = data + nl
    else:
        body = data
    if body + 32 <= end and struct.unpack_from('<I', b, body)[0] == 0xfeedfacf:
        macho += 1
        ncmds = struct.unpack_from('<I', b, body + 16)[0]
        lc = body + 32
        for _ in range(ncmds):
            if lc + 8 > end:
                raise SystemExit(f"{name}: truncated load command")
            cmd, csize = struct.unpack_from('<II', b, lc)
            if csize < 8 or lc + csize > end:
                raise SystemExit(f"{name}: invalid load command size {csize}")
            if cmd == 0x32:
                if lc + 20 > end:
                    raise SystemExit(f"{name}: truncated LC_BUILD_VERSION")
                struct.pack_into('<III', b, lc + 8, plat, minos, minos)
                patched += 1
            elif cmd == 0x24:
                raise SystemExit(f"{name}: LC_VERSION_MIN_MACOSX")
            lc += csize
    n += 1
    off = end + (end & 1)
if macho > 0 and patched == 0:
    raise SystemExit(f"{sys.argv[3]}: no LC_BUILD_VERSION found in {macho} Mach-O members")
out_dir = os.path.dirname(os.path.abspath(out_path)) or "."
fd, tmp = tempfile.mkstemp(dir=out_dir, prefix=".retarget-", suffix=".a")
try:
    with os.fdopen(fd, 'wb') as f:
        f.write(b)
    os.replace(tmp, out_path)
except BaseException:
    if os.path.exists(tmp):
        os.unlink(tmp)
    raise
print(f"{out_path}: {n} members, {patched} retargeted")
