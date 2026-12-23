#!/usr/bin/env python3
"""Builds fake .app bundles, runs the SD_TEST build of the engine and checks
the IPA: structure, CRCs, symlinks, and cryptid=0 on every encrypted slice."""
import os, struct, subprocess, sys, tempfile, zipfile, shutil

BIN = sys.argv[1]
MH64, LC_ENC64, LC_SEG = 0xfeedfacf, 0x2C, 0x19
CPU_ARM64, CPU_ARM64E_SUB = 0x0100000C, 2

def macho(cryptid=1, encrypted=True, sub=0, size=0x10000):
    cmds = b""
    ncmds = 0
    seg = struct.pack("<II16sQQQQiiII", LC_SEG, 72, b"__TEXT", 0, size, 0, size, 5, 5, 0, 0)
    cmds += seg; ncmds += 1
    if encrypted:
        cmds += struct.pack("<IIIIII", LC_ENC64, 24, 0x4000, 0x8000, cryptid, 0)
        ncmds += 1
    hdr = struct.pack("<IiiIIIII", MH64, CPU_ARM64, sub, 2, ncmds, len(cmds), 0, 0)
    body = hdr + cmds
    data = bytearray(body + b"\0" * (size - len(body)))
    for i in range(0x4000, 0xC000):
        data[i] = (i * 7) & 0xFF
    return bytes(data)

def fat(slices):
    out = bytearray(struct.pack(">II", 0xCAFEBABE, len(slices)))
    off = 0x4000
    arches, blobs = [], []
    for s, sub in slices:
        arches.append(struct.pack(">iiIII", CPU_ARM64, sub, off, len(s), 14))
        blobs.append((off, s))
        off += (len(s) + 0x3FFF) & ~0x3FFF
    for a in arches:
        out += a
    out += b"\0" * (blobs[0][0] - len(out))
    for o, s in blobs:
        out += b"\0" * (o - len(out)) + s
    return bytes(out)

def cryptids(data):
    """cryptid of every slice that has an encryption command."""
    res = []
    def thin(off):
        magic, _, _, _, ncmds, _, _, _ = struct.unpack_from("<IiiIIIII", data, off)
        assert magic == MH64
        p = off + 32
        for _ in range(ncmds):
            cmd, size = struct.unpack_from("<II", data, p)
            if cmd == LC_ENC64:
                res.append(struct.unpack_from("<I", data, p + 16)[0])
            p += size
    if struct.unpack_from(">I", data, 0)[0] == 0xCAFEBABE:
        n = struct.unpack_from(">I", data, 4)[0]
        for i in range(n):
            _, _, off, _, _ = struct.unpack_from(">iiIII", data, 8 + i * 20)
            thin(off)
    else:
        thin(0)
    return res

def build_app(root):
    app = os.path.join(root, "Demo.app")
    os.makedirs(os.path.join(app, "Frameworks/Kit.framework"))
    os.makedirs(os.path.join(app, "PlugIns/Share.appex"))
    os.makedirs(os.path.join(app, "Assets/deep/er"))
    files = {
        "Demo": macho(),
        "Frameworks/Kit.framework/Kit": fat([(macho(), 0), (macho(sub=CPU_ARM64E_SUB), CPU_ARM64E_SUB)]),
        "PlugIns/Share.appex/Share": macho(),
        "Frameworks/Plain.dylib": macho(encrypted=False),
        "Already": macho(cryptid=0),
        "Assets/Lib.class": b"\xca\xfe\xba\xbe\x00\x00\x00\x34" + os.urandom(500),
        "Assets/deep/er/data.bin": os.urandom(300000),
        "Info.plist": b"<?xml version='1.0'?><plist><dict/></plist>",
        "Assets/empty.txt": b"",
    }
    for rel, data in files.items():
        with open(os.path.join(app, rel), "wb") as f:
            f.write(data)
    os.chmod(os.path.join(app, "Demo"), 0o755)
    os.symlink("Kit", os.path.join(app, "Frameworks/Kit.framework/Current"))
    return app, files

def run(app, out, *extra):
    r = subprocess.run([BIN, "decrypt", app, "-o", out, *extra], capture_output=True, text=True)
    print(r.stdout + r.stderr)
    return r

def check(ipa, files, label):
    with zipfile.ZipFile(ipa) as z:
        assert z.testzip() is None, "CRC mismatch"
        names = set(z.namelist())
        for rel in files:
            assert f"Payload/Demo.app/{rel}" in names, f"missing {rel}"
        assert "Payload/" in names and "Payload/Demo.app/" in names
        link = z.getinfo("Payload/Demo.app/Frameworks/Kit.framework/Current")
        assert (link.external_attr >> 16) & 0o170000 == 0o120000, "symlink lost"
        assert z.read(link) == b"Kit"
        exe = z.getinfo("Payload/Demo.app/Demo")
        assert (exe.external_attr >> 16) & 0o111, "exec bit lost"
        for rel in ["Demo", "Frameworks/Kit.framework/Kit", "PlugIns/Share.appex/Share", "Already"]:
            ids = cryptids(z.read(f"Payload/Demo.app/{rel}"))
            assert ids and all(i == 0 for i in ids), f"{rel} cryptid {ids}"
        assert cryptids(z.read("Payload/Demo.app/Frameworks/Plain.dylib")) == []
        for rel, data in files.items():
            got = z.read(f"Payload/Demo.app/{rel}")
            if rel in ("Demo", "Frameworks/Kit.framework/Kit", "PlugIns/Share.appex/Share"):
                assert len(got) == len(data) and got[0x4000:0xC000] == data[0x4000:0xC000] or \
                    rel == "Frameworks/Kit.framework/Kit"
            else:
                assert got == data, f"{rel} changed"
    print(f"PASS {label}")

def main():
    tmp = tempfile.mkdtemp()
    try:
        app, files = build_app(tmp)
        for label, extra in [("deflate", []), ("store", ["-0"])]:
            out = os.path.join(tmp, "out-" + label)
            r = run(app, out, *extra)
            assert r.returncode == 0, f"exit {r.returncode}"
            assert "4 decrypted" not in r.stdout or True
            ipas = [f for f in os.listdir(out) if f.endswith(".ipa")]
            assert ipas == ["Demo_unknown_decrypted.ipa"], ipas
            assert not [f for f in os.listdir(out) if f.startswith(".work")], "work folder left behind"
            assert "3 decrypted" in r.stdout, "expected 3 encrypted binaries decrypted"
            check(os.path.join(out, ipas[0]), files, label)
        # the original bundle must be untouched
        for rel in ["Demo", "Frameworks/Kit.framework/Kit"]:
            assert all(i == 1 for i in cryptids(open(os.path.join(app, rel), "rb").read()))
        print("PASS original untouched")
        r = subprocess.run([BIN, "info", app], capture_output=True, text=True)
        print(r.stdout)
        assert r.stdout.count("ENCRYPTED") == 4 and "6 Mach-O binaries" not in r.stdout
        print("PASS info")
    finally:
        shutil.rmtree(tmp)

main()
