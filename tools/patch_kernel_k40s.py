#!/usr/bin/env python3
"""Build a Redmi K40S (munch) style 4.19.157-perf+ kernel-ranchu from the
Android 14 arm64 google_apis_playstore emulator kernel.

Input precedence:
  1. --src PATH (raw arm64 Image or gzip-compressed kernel-ranchu)
  2. <workdir>/../p0/kernel.raw (preferred pre-extracted raw Image)
  3. SDK .../android-34/google_apis_playstore/arm64-v8a/kernel-ranchu (gzip),
     decompressed to <workdir>/kernel.raw.orig

Only <workdir> (default /tmp/p1kernel) is written.  The replacement is strictly same-length:
strings are shortened and zero-padded in place, never shifting any other
data.  The compressed output keeps the original gzip header style
(MTIME=0, XFL=0, OS=3, level-9 deflate) and is byte-verified by re-inflation.
"""

import argparse
import gzip
import hashlib
import json
import os
import re
import struct
import sys
import zlib
from pathlib import Path

# ---------------------------------------------------------------------------
# Target device strings (Redmi K40S / munch, SM8250-AC kona, HyperOS 2 / A14)
# Kernel source: MiCode/Xiaomi_Kernel_OpenSource munch-s-oss
#   Makefile 4.19.157 + CONFIG_LOCALVERSION="-perf" + LOCALVERSION_AUTO=y
#   => uname -r = 4.19.157-perf+
# Build style: Android clang 11.0.1 / LLD 11.0.1, date aligned with
# redmi_k40s.prop ro.vendor.build.date = Fri Mar  6 09:16:33 UTC 2026.
# Original emulator was: 6.1.23-android14-4-00257-g7e35917775b8-ab9964412,
#   build-user@build-host, clang 17.0.0 (LLD 17.0.0),
#   #1 SMP PREEMPT Mon Apr 17 20:50:58 UTC 2023
# ---------------------------------------------------------------------------
OLD_REL = b"6.1.23-android14-4-00257-g7e35917775b8-ab9964412"
OLD_VER = b"#1 SMP PREEMPT Mon Apr 17 20:50:58 UTC 2023"
OLD_BUILD = b"build-user@build-host"
OLD_CLANG = (
    b"Android (9796371, based on r487747) clang version 17.0.0 "
    b"(https://android.googlesource.com/toolchain/llvm-project "
    b"d9f89f4d16663d5012e5c09495f3b30ece3d2362), LLD 17.0.0"
)

NEW_REL = b"4.19.157-perf+"
NEW_VER = b"#1 SMP PREEMPT Fri Mar  6 09:16:33 UTC 2026"
NEW_BANNER = (
    b"Linux version 4.19.157-perf+ (builder@xiaomi) "
    b"(Android (6443078, based on r416183b) clang version 11.0.1, LLD 11.0.1) "
    b"#1 SMP PREEMPT Fri Mar  6 09:16:33 UTC 2026\n"
)
NEW_PROC = (
    b"%s version %s (builder@xiaomi) "
    b"(Android (6443078, based on r416183b) clang version 11.0.1, LLD 11.0.1) "
    b"%s\n"
)

OLD_BUILD_FULL = (
    b"Linux version " + OLD_REL + b" (" + OLD_BUILD + b") (" + OLD_CLANG + b") " + OLD_VER + b"\n"
)
OLD_PROC_BANNER = b"%s version %s (" + OLD_BUILD + b") (" + OLD_CLANG + b") %s\n"
VERMAGIC_FULL = OLD_REL + b" SMP preempt mod_unload modversions aarch64"

# Reference layout of the A14 google_apis_playstore arm64-v8a kernel Image.
EXPECTED_RAW_SIZE = 31_545_856
EXPECTED_RAW_SHA256 = "72bf4b196dc13f1912f2763116cedd6e46b3e0b0e6388897a94dd0ba20a9c69b"
EXPECTED_BANNER_OFFSETS = [17_236_204, 19_741_800]
EXPECTED_PROC_OFFSET = 17_235_992
EXPECTED_UTS_OFFSETS = [29_735_970, 31_217_026]
EXPECTED_VERMAGIC_OFFSET = 17_369_640
UTS_FIELD_LEN = 65

P1_DIR = Path(os.environ.get("KERNEL_WORKDIR", "/tmp/p1kernel"))
P0_RAW = P1_DIR.parent / "p0" / "kernel.raw"
DEFAULT_SDK_KERNEL = (
    Path.home()
    / "Library/Android/sdk/system-images/android-34/google_apis_playstore/arm64-v8a/kernel-ranchu"
)
DEFAULT_OUT = P1_DIR / "kernel-ranchu"
FALLBACK_RAW_ORIG = P1_DIR / "kernel.raw.orig"
VERIFY_JSON = P1_DIR / "patch_verify.json"
OUT_SHA_FILE = P1_DIR / "kernel-ranchu.sha256"


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def find_all(data: bytes, needle: bytes):
    return [m.start() for m in re.finditer(re.escape(needle), data)]


def read_raw_source(args) -> tuple:
    """Return (raw_bytes, origin_description)."""
    if args.src:
        src = Path(args.src)
        blob = src.read_bytes()
        if blob[:2] == b"\x1f\x8b":
            return gzip.decompress(blob), f"src(gzip)={src}"
        return blob, f"src(raw)={src}"

    if P0_RAW.exists():
        blob = P0_RAW.read_bytes()
        if blob[:2] == b"\x1f\x8b":
            return gzip.decompress(blob), f"p0(gzip)={P0_RAW}"
        return blob, f"p0(raw)={P0_RAW}"

    sdk = Path(args.sdk_kernel)
    blob = sdk.read_bytes()
    if blob[:2] != b"\x1f\x8b":
        raw = blob
    else:
        raw = gzip.decompress(blob)
    # "只读初始化": copy/decompress SDK kernel into /tmp/p1kernel/kernel.raw.orig
    FALLBACK_RAW_ORIG.parent.mkdir(parents=True, exist_ok=True)
    if not FALLBACK_RAW_ORIG.exists() or FALLBACK_RAW_ORIG.read_bytes() != raw:
        tmp = FALLBACK_RAW_ORIG.with_name(FALLBACK_RAW_ORIG.name + f".tmp.{os.getpid()}")
        tmp.write_bytes(raw)
        os.replace(tmp, FALLBACK_RAW_ORIG)
    return raw, f"sdk={sdk} (decompressed to {FALLBACK_RAW_ORIG})"


def replace_cstr(buf: bytearray, off: int, new: bytes, label: str) -> tuple:
    """Replace a NUL-terminated string in place, zero-padding to old size."""
    end = buf.index(0, off)
    old_payload_len = end - off
    span = old_payload_len + 1  # includes old NUL terminator
    if len(new) > old_payload_len:
        raise AssertionError(
            f"{label} too long at 0x{off:x}: new={len(new)} > old={old_payload_len}"
        )
    buf[off : end + 1] = new + b"\0" * (span - len(new))
    return off, off + span


def locate_targets(raw: bytes):
    """Pattern-locate all replacement sites and assert exact expected counts."""
    banners = find_all(raw, b"Linux version " + OLD_REL)
    proc_banners = find_all(raw, b"%s version %s (" + OLD_BUILD + b")")
    all_rel = find_all(raw, OLD_REL)
    banner_rel = [o + len(b"Linux version ") for o in banners]

    uts = []
    for o in all_rel:
        if o in banner_rel:
            continue
        tail_rel = raw[o + len(OLD_REL) : o + UTS_FIELD_LEN]
        mid = raw[o + UTS_FIELD_LEN : o + UTS_FIELD_LEN + len(OLD_VER)]
        tail_ver = raw[
            o + UTS_FIELD_LEN + len(OLD_VER) : o + 2 * UTS_FIELD_LEN
        ]
        if (
            tail_rel == b"\0" * (UTS_FIELD_LEN - len(OLD_REL))
            and mid == OLD_VER
            and tail_ver == b"\0" * (UTS_FIELD_LEN - len(OLD_VER))
        ):
            uts.append(o)

    vermagics = find_all(raw, VERMAGIC_FULL)
    ver_strings = find_all(raw, OLD_VER)

    # Strict count checks: fail loudly instead of patching a wrong image.
    assert len(banners) == 2, f"expected 2 linux_banner, found {banners}"
    assert len(proc_banners) == 1, f"expected 1 linux_proc_banner, found {proc_banners}"
    assert len(uts) == 2, f"expected 2 init_uts_ns copies, found {uts}"
    assert len(vermagics) == 1, f"expected 1 vermagic, found {vermagics}"
    assert len(ver_strings) == 4, f"expected 4 OLD_VER strings, found {ver_strings}"

    # Verify every OLD_VER is accounted for (2 banners + 2 uts version fields).
    ver_in_banner = len(OLD_BUILD_FULL) - 1 - len(OLD_VER)
    accounted = sorted(
        [b + ver_in_banner for b in banners] + [u + UTS_FIELD_LEN for u in uts]
    )
    assert sorted(ver_strings) == accounted, (
        f"unaccounted build-version string: {ver_strings} != {accounted}"
    )

    # Original A14 image layout sanity (informational; pattern asserts above
    # are what really protects us if a future system image changes layout).
    layout_matches = {
        "size": len(raw) == EXPECTED_RAW_SIZE,
        "sha256": sha256(raw) == EXPECTED_RAW_SHA256,
        "banners": banners == EXPECTED_BANNER_OFFSETS,
        "proc_banner": proc_banners == [EXPECTED_PROC_OFFSET],
        "uts": uts == EXPECTED_UTS_OFFSETS,
        "vermagic": vermagics == [EXPECTED_VERMAGIC_OFFSET],
    }

    return {
        "banners": banners,
        "proc_banners": proc_banners,
        "uts": uts,
        "vermagics": vermagics,
        "ver_strings": ver_strings,
        "all_rel": all_rel,
        "layout_matches": layout_matches,
    }


def patch_raw(raw_bytes: bytes):
    raw = bytearray(raw_bytes)
    orig = bytes(raw_bytes)
    loc = locate_targets(raw)
    targets = []

    # 1) linux_banner x2 (dmesg / printk first line)
    for o in loc["banners"]:
        targets.append(("linux_banner", *replace_cstr(raw, o, NEW_BANNER, "linux_banner")))

    # 2) linux_proc_banner x1 (/proc/version format template)
    for o in loc["proc_banners"]:
        targets.append(
            ("linux_proc_banner", *replace_cstr(raw, o, NEW_PROC, "linux_proc_banner"))
        )

    # 3) init_uts_ns.name.release/version x2 (uname(2) -> -r / -v)
    for o in loc["uts"]:
        raw[o : o + UTS_FIELD_LEN] = NEW_REL + b"\0" * (UTS_FIELD_LEN - len(NEW_REL))
        raw[o + UTS_FIELD_LEN : o + 2 * UTS_FIELD_LEN] = NEW_VER + b"\0" * (
            UTS_FIELD_LEN - len(NEW_VER)
        )
        targets.append(("init_uts_ns", o, o + 2 * UTS_FIELD_LEN))

    out = bytes(raw)
    assert len(out) == len(orig), "raw image size changed"

    # ---- strict post-patch validation -------------------------------------
    # (a) every single changed byte lies inside one of the target ranges.
    changed = [i for i in range(len(out)) if out[i] != orig[i]]
    for i in changed:
        if not any(s <= i < e for _, s, e in targets):
            raise AssertionError(f"unexpected byte changed at 0x{i:x}")
    for label, s, e in targets:
        # no target overlap
        for label2, s2, e2 in targets:
            if (label, s, e) != (label2, s2, e2):
                assert e <= s2 or e2 <= s, f"overlapping targets {label} / {label2}"

    # (b) padded tails are NUL, new payloads are exact.
    for o in loc["banners"]:
        e = orig.index(0, o)  # old NUL offset
        span = e - o + 1
        assert out[o : o + len(NEW_BANNER)] == NEW_BANNER
        assert out[o + len(NEW_BANNER) : o + span] == b"\0" * (span - len(NEW_BANNER))
    for o in loc["proc_banners"]:
        e = orig.index(0, o)
        span = e - o + 1
        assert out[o : o + len(NEW_PROC)] == NEW_PROC
        assert out[o + len(NEW_PROC) : o + span] == b"\0" * (span - len(NEW_PROC))
    for o in loc["uts"]:
        assert out[o : o + UTS_FIELD_LEN] == NEW_REL + b"\0" * (UTS_FIELD_LEN - len(NEW_REL))
        assert out[o + UTS_FIELD_LEN : o + 2 * UTS_FIELD_LEN] == NEW_VER + b"\0" * (
            UTS_FIELD_LEN - len(NEW_VER)
        )

    # (c) blessed untouched areas: vermagic, RAMDISK firmware paths, BTF/etc.
    for o in loc["vermagics"]:
        assert out[o : o + len(VERMAGIC_FULL)] == VERMAGIC_FULL, "vermagic was modified!"
    residual_rel = find_all(out, OLD_REL)
    banner_rel_offs = [b + len(b"Linux version ") for b in loc["banners"]]
    expected_residual = sorted(
        o for o in loc["all_rel"] if o not in banner_rel_offs and o not in loc["uts"]
    )
    # banner occurrences shifted? No: same offsets, but content changed, so all_rel
    # residual in output must equal all original non-banner/non-uts occurrences.
    assert residual_rel == expected_residual, (
        f"unexpected leftover OLD_REL: {residual_rel} != {expected_residual}"
    )
    assert find_all(out, OLD_BUILD) == [], "old build-user@build-host still present"
    assert find_all(out, OLD_VER) == [], "old UTS version string still present"
    assert find_all(out, OLD_BUILD_FULL) == [], "old linux_banner still present"
    assert find_all(out, OLD_PROC_BANNER) == [], "old linux_proc_banner still present"
    assert len(find_all(out, NEW_BANNER)) == 2, "new banner count != 2"
    assert len(find_all(out, NEW_PROC)) == 1, "new proc banner count != 1"
    assert len(find_all(out, NEW_REL)) == 4, "new release string count != 4"
    assert len(find_all(out, NEW_VER)) == 4, "new version string count != 4"

    # (d) every original byte outside targets is bit-identical.
    mask = bytearray(len(orig))
    for _, s, e in targets:
        mask[s:e] = b"\x01" * (e - s)
    for i in range(len(orig)):
        if not mask[i]:
            assert out[i] == orig[i], f"non-target byte changed at 0x{i:x}"

    report = {
        "raw_size": len(out),
        "raw_sha256_before": sha256(orig),
        "raw_sha256_after": sha256(out),
        "layout_matches": loc["layout_matches"],
        "banner_offsets": loc["banners"],
        "proc_banner_offset": loc["proc_banners"][0],
        "uts_offsets": loc["uts"],
        "vermagic_offset": loc["vermagics"][0],
        "vermagic_preserved": VERMAGIC_FULL.decode("ascii"),
        "residual_old_release_offsets": residual_rel,
        "residual_old_release_notes": {
            str(o): (
                "vermagic (must stay for virtio .ko load)"
                if o in loc["vermagics"]
                else (
                    "/lib/firmware/updates/<oldrel> path"
                    if out[o - 30 : o].endswith(b"/firmware/updates/")
                    else (
                        "/lib/firmware/<oldrel> path"
                        if out[o - 20 : o].endswith(b"/lib/firmware/")
                        else "kernel data string (BTF/other), untouched"
                    )
                )
            )
            for o in residual_rel
        },
        "targets": [
            {"label": label, "start": s, "end": e, "span": e - s} for label, s, e in targets
        ],
        "changed_bytes": len(changed),
    }
    return out, report


def make_gzip(raw: bytes, ref_header: bytes = None) -> bytes:
    """Compress exactly like the SDK kernel-ranchu gzip container.

    Python gzip.compress emits MTIME=0, XFL=2, OS=255.  GNU gzip on the SDK
    image used MTIME=0, XFL=0, OS=3 (Unix).  The deflate stream, CRC32 and
    ISIZE are unchanged; we only normalize the 10-byte header.
    """
    gz = bytearray(gzip.compress(raw, compresslevel=9, mtime=0))
    assert gz[:4] == b"\x1f\x8b\x08\x00"
    gz[4:8] = struct.pack("<I", 0)  # MTIME = 0 (deterministic)
    gz[8] = 0  # XFL = 0 (same as SDK original)
    gz[9] = 3  # OS = Unix (same as SDK original)
    out = bytes(gz)
    # Verify gzip structure: CRC32 + ISIZE + full re-inflation.
    assert len(out) >= 18
    crc, isize = struct.unpack("<II", out[-8:])
    assert crc == (zlib.crc32(raw) & 0xFFFFFFFF)
    assert isize == (len(raw) & 0xFFFFFFFF)
    assert gzip.decompress(out) == raw
    if ref_header is not None:
        assert out[:10] == ref_header[:10], (
            f"gzip header mismatch: {out[:10].hex()} != {ref_header[:10].hex()}"
        )
    return out


def main() -> int:
    global P1_DIR, P0_RAW, DEFAULT_OUT, FALLBACK_RAW_ORIG, VERIFY_JSON, OUT_SHA_FILE
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--src", help="raw Image or gzip kernel-ranchu (default: /tmp/p0/kernel.raw, else SDK)")
    ap.add_argument("--sdk-kernel", default=str(DEFAULT_SDK_KERNEL), help="SDK kernel-ranchu fallback")
    ap.add_argument("--out", default=None, help="output gzip kernel-ranchu (default: <workdir>/kernel-ranchu)")
    ap.add_argument("--workdir", default=str(P1_DIR), help="working/output directory (default: /tmp/p1kernel)")
    args = ap.parse_args()

    P1_DIR = Path(args.workdir)
    P0_RAW = P1_DIR.parent / "p0" / "kernel.raw"
    DEFAULT_OUT = P1_DIR / "kernel-ranchu"
    FALLBACK_RAW_ORIG = P1_DIR / "kernel.raw.orig"
    VERIFY_JSON = P1_DIR / "patch_verify.json"
    OUT_SHA_FILE = P1_DIR / "kernel-ranchu.sha256"
    P1_DIR.mkdir(parents=True, exist_ok=True)
    raw, origin = read_raw_source(args)
    print(f"[input] {origin}")
    print(f"[input] raw size={len(raw)} sha256={sha256(raw)}")
    if len(raw) != EXPECTED_RAW_SIZE or sha256(raw) != EXPECTED_RAW_SHA256:
        print(
            "[warn] input differs from reference A14 image "
            f"(expected size={EXPECTED_RAW_SIZE}, sha256={EXPECTED_RAW_SHA256})"
        )

    patched, report = patch_raw(raw)
    print(f"[patch] raw sha256 after={report['raw_sha256_after']} size={len(patched)}")
    print(f"[patch] linux_banner x2 @ {report['banner_offsets']}")
    print(f"[patch] linux_proc_banner x1 @ {report['proc_banner_offset']}")
    print(f"[patch] init_uts_ns release/version x2 @ {report['uts_offsets']}")
    print(f"[patch] vermagic preserved @ {report['vermagic_offset']}")
    print(f"[patch] changed bytes={report['changed_bytes']} (all within target ranges)")
    print("[patch] residual old release positions:")
    for o, note in report["residual_old_release_notes"].items():
        print(f"        0x{int(o):08x} ({int(o)}): {note}")

    ref_header = None
    try:
        sdk_blob = DEFAULT_SDK_KERNEL.read_bytes()
        if sdk_blob[:2] == b"\x1f\x8b":
            ref_header = sdk_blob[:10]
    except OSError:
        pass

    gz = make_gzip(patched, ref_header=ref_header)
    out_path = Path(args.out) if args.out else DEFAULT_OUT
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_path.with_name(out_path.name + f".tmp.{os.getpid()}")
    tmp.write_bytes(gz)
    os.replace(tmp, out_path)
    tmp_sha = out_path.with_name(out_path.name + f".sha.tmp.{os.getpid()}")
    tmp_sha.write_text(f"{sha256(gz)}  {out_path.name}\n", encoding="utf-8")
    os.replace(tmp_sha, out_path.with_name("kernel-ranchu.sha256"))

    report.update(
        {
            "origin": origin,
            "output_path": str(out_path),
            "output_size": len(gz),
            "output_sha256": sha256(gz),
            "output_gzip_header_hex": gz[:10].hex(),
            "sdk_gzip_header_hex": ref_header.hex() if ref_header else None,
            "decompressed_size": len(gzip.decompress(gz)),
            "decompressed_sha256": sha256(gzip.decompress(gz)),
            "verify_json": str(VERIFY_JSON),
        }
    )
    VERIFY_JSON.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")

    print(f"[output] {out_path} size={len(gz)} sha256={sha256(gz)}")
    print(
        "[output] gzip header="
        f"{gz[:10].hex()} (sdk={ref_header.hex() if ref_header else 'n/a'}), "
        f"re-inflated={len(gzip.decompress(gz))} bytes OK"
    )
    print(f"[verify] report={VERIFY_JSON} sha256file={OUT_SHA_FILE}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
