#!/usr/bin/env python3
"""
Host-side GL_VENDOR / GL_RENDERER / GL_VERSION patch for Android Emulator
37.3.10 (build_id 16970787) on macOS arm64.

Target library:
  $ANDROID_SDK_ROOT/emulator/lib64/libgfxstream_backend.dylib
  (or ~/Library/Android/sdk/emulator/lib64/libgfxstream_backend.dylib)

How the emulator builds the three guest-visible strings (libgfxstream_backend.dylib,
GLEScontext::buildStrings and GLEScontext::get*String):
  GL_VENDOR   = "Google (" + <host glGetString(GL_VENDOR)> + ")"
  GL_RENDERER = "Android Emulator OpenGL ES Translator (" + <host renderer> + ")"
  GL_VERSION  = <static prefix: "OpenGL ES 3.0"> + " (" + <host version> + ")"

On this Mac with -gpu host the host strings come from AppleMetalOpenGLRenderer:
  Google (Apple) | Android Emulator OpenGL ES Translator (Apple M4 Pro) |
  OpenGL ES 3.0 (4.1 Metal - 90.5)

The host parts are dynamic (and vary by Mac), so equal-length static string
replacement alone cannot produce a real Adreno string.  Instead we replace the
first 12 bytes of GLEScontext::getVendorString/getRendererString/getVersionString
with:

Additional P1 cleanup in v2: every host-side "ANDROID_EMU_" literal (67 of them
in 37.3.10, including the GL extension names emitted to the guest) is replaced
by the equal-length "ANDROID_GLM_".  The guest libOpenglSystemCommon.so in the
xhs_disguise module is patched in lockstep: HostConnection's immediate constant
"EMU_gles" -> "GLM_gles", so it recognizes ANDROID_GLM_gles_max_version_3_0.
envcheck rejects any "android_emu" substring.

    adrp x0, <target string in __TEXT padding>
    add  x0, x0, #<lo12>
    ret

and put the target strings into 132 bytes of zero alignment padding between
__TEXT,__literals and __TEXT,__const (file offset 0x8ac17c..0x8ac1ff).

After changing any byte of the dylib its Apple/Google code signature is stale,
so the script re-signs the copy ad-hoc with `codesign --force --sign -`.
The emulator's qemu binary has com.apple.security.cs.disable-library-validation
and allow-dyld-environment-variables entitlements, so an ad-hoc-signed patched
dylib loads fine.

Examples:
  # Default: does NOT touch SDK; copies to --workdir (default /tmp/p1gl) and patches/verifies copy.
  python3 tools/patch_gl_gfxstream.py

  # Load the patched copy in a throw-away Python process and call the three
  # patched functions directly through ctypes.
  python3 tools/patch_gl_gfxstream.py --dlopen-test

  # Patch the SDK library in place after backing it up to WORKDIR.
  python3 tools/patch_gl_gfxstream.py --apply

  # Restore the SDK library from the backup.
  python3 tools/patch_gl_gfxstream.py --restore
"""
import argparse
import hashlib
import os
import shutil
import subprocess
import sys

EXPECTED_VERSION = "37.3.10 (build_id 16970787)"
EXPECTED_SHA256 = "37a4d3172a80ecc163151d32f8cf77a6a3e6cb76d3df60b9f53b784523f403b0"
EXPECTED_SIZE = 16466208
EXPECTED_EMU_PREFIX_COUNT = 67
EMU_PREFIX = b"ANDROID_EMU_"
GLM_PREFIX = b"ANDROID_GLM_"   # same length; guest HostConnection patched to GLM_gles
WORKDIR = "/tmp/p1gl"  # overridable with --workdir
LIB_REL = "emulator/lib64/libgfxstream_backend.dylib"

# ---- Patch manifest for emulator 37.3.10 (file offsets == VM addresses) ----
# Strings placed into zero padding [0x8ac17c, 0x8ac200) (132 bytes).
TARGET_VENDOR = "Qualcomm"
TARGET_RENDERER = "Adreno (TM) 650"
# Plausible Redmi K40S (munch / SM8250 / Adreno 650) Android 14 OpenGL ES 3.2 driver string.
TARGET_VERSION = (
    "OpenGL ES 3.2 V@0615.0 (GIT@1b4f7b8, I4c2f9a1d3e, 1679587200) "
    "(Date:03/23/23)"
)

STR_PAD_START = 0x8AC17C
STR_PAD_END = 0x8AC200
VENDOR_OFF = 0x8AC17C
RENDERER_OFF = VENDOR_OFF + len(TARGET_VENDOR) + 1        # 0x8ac185
VERSION_OFF = RENDERER_OFF + len(TARGET_RENDERER) + 1     # 0x8ac195

# Original first 12 bytes of each getter (arm64 instructions), and replacement.
# Replacement = ADRP x0, page(target) ; ADD x0, x0, #lo12 ; RET
CODE_PATCHES = [
    {
        "name": "GLEScontext::getVendorString(bool) const",
        "symbol": "__ZNK11GLEScontext15getVendorStringEb",
        "off": 0x2C6F98,
        "orig": bytes.fromhex("21 01 00 36 88 46 00 90 08 61 3b 91"),
        "new": bytes.fromhex("20 2f 00 d0 00 f0 05 91 c0 03 5f d6"),
        "string_off": VENDOR_OFF,
        "string": TARGET_VENDOR,
    },
    {
        "name": "GLEScontext::getRendererString(bool) const",
        "symbol": "__ZNK11GLEScontext17getRendererStringEb",
        "off": 0x2C700C,
        "orig": bytes.fromhex("21 01 00 36 68 46 00 f0 08 c1 3b 91"),
        "new": bytes.fromhex("20 2f 00 b0 00 14 06 91 c0 03 5f d6"),
        "string_off": RENDERER_OFF,
        "string": TARGET_RENDERER,
    },
    {
        "name": "GLEScontext::getVersionString(bool) const",
        "symbol": "__ZNK11GLEScontext16getVersionStringEb",
        "off": 0x2C7080,
        "orig": bytes.fromhex("21 01 00 36 68 46 00 f0 08 21 3c 91"),
        "new": bytes.fromhex("20 2f 00 b0 00 54 06 91 c0 03 5f d6"),
        "string_off": VERSION_OFF,
        "string": TARGET_VERSION,
    },
]


def find_sdk_lib():
    candidates = []
    for env in ("ANDROID_SDK_ROOT", "ANDROID_HOME"):
        if os.environ.get(env):
            candidates.append(os.path.join(os.environ[env], LIB_REL))
    candidates.append(os.path.expanduser("~/Library/Android/sdk/" + LIB_REL))
    for p in candidates:
        if os.path.isfile(p):
            return os.path.realpath(p)
    raise SystemExit("cannot find " + LIB_REL + " (set ANDROID_SDK_ROOT)")


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def codesign_ad_hoc(path):
    subprocess.run(
        [
            "/usr/bin/codesign",
            "--force",
            "--sign",
            "-",
            "--preserve-metadata=identifier,flags",
            path,
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )


def verify_signature(path):
    r = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--verbose=2", path],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    return r.returncode == 0, r.stdout.strip()


def patch_bytes(data):
    """Return bytearray with all patches applied; refuses unexpected input."""
    # Confirm target padding is all zero before writing strings.
    pad = data[STR_PAD_START:STR_PAD_END]
    if any(pad):
        raise SystemExit(
            "padding %#x..%#x is not zero; unexpected dylib version" % (STR_PAD_START, STR_PAD_END)
        )

    req_end = VERSION_OFF + len(TARGET_VERSION.encode()) + 1
    if req_end > STR_PAD_END:
        raise SystemExit("target strings do not fit in padding")

    for p in CODE_PATCHES:
        off, orig, new = p["off"], p["orig"], p["new"]
        cur = bytes(data[off:off + len(orig)])
        if cur == new:
            continue  # already patched (idempotent)
        if cur != orig:
            raise SystemExit(
                "%s: bytes at %#x are %s, expected %s (not emulator %s?)"
                % (p["name"], off, cur.hex(" "), orig.hex(" "), EXPECTED_VERSION)
            )
        if len(new) != len(orig):
            raise SystemExit("patch length mismatch")
        data[off:off + len(new)] = new

    # Write strings at fixed offsets (idempotent).
    for p in CODE_PATCHES:
        raw = p["string"].encode() + b"\0"
        data[p["string_off"]:p["string_off"] + len(raw)] = raw

    # Equal-length replacement of all host-side ANDROID_EMU_ literals so the
    # GL extension string emitted to the guest no longer contains android_emu.
    c_emu = data.count(EMU_PREFIX)
    if c_emu:
        if c_emu != EXPECTED_EMU_PREFIX_COUNT:
            raise SystemExit(
                "unexpected %s count: %d (expected %d)"
                % (EMU_PREFIX.decode(), c_emu, EXPECTED_EMU_PREFIX_COUNT)
            )
        data = bytearray(bytes(data).replace(EMU_PREFIX, GLM_PREFIX))
    elif data.count(GLM_PREFIX) != EXPECTED_EMU_PREFIX_COUNT:
        raise SystemExit("missing ANDROID_EMU_/ANDROID_GLM_ extension literals")
    return data


def verify_patched(path, check_sig=True):
    data = open(path, "rb").read()
    ok = True
    for p in CODE_PATCHES:
        cur = bytes(data[p["off"]:p["off"] + len(p["new"])])
        if cur != p["new"]:
            print("FAIL code @%#x: %s != %s" % (p["off"], cur.hex(" "), p["new"].hex(" ")))
            ok = False
        raw = data[p["string_off"]:p["string_off"] + len(p["string"]) + 1]
        exp = p["string"].encode() + b"\0"
        if raw != exp:
            print("FAIL string @%#x: %r != %r" % (p["string_off"], raw, exp))
            ok = False
        else:
            print("OK   %-42s @ %#x -> %r" % (p["name"], p["string_off"], p["string"]))
    remaining_emu = data.count(EMU_PREFIX)
    glm_count = data.count(GLM_PREFIX)
    if remaining_emu != 0 or glm_count != EXPECTED_EMU_PREFIX_COUNT:
        print("FAIL extension prefix: remaining ANDROID_EMU_=%d ANDROID_GLM_=%d" % (remaining_emu, glm_count))
        ok = False
    else:
        print("OK   extension literals: ANDROID_EMU_=0 ANDROID_GLM_=%d" % glm_count)
    if check_sig:
        sig_ok, sig_msg = verify_signature(path)
        print("code signature:", "OK" if sig_ok else "INVALID", sig_msg.splitlines()[0] if sig_msg else "")
        ok = ok and sig_ok
    return ok


# ---- optional dylib load / getter call smoke test ----
C_HARNESS = r'''
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef const char* (*Getter)(void*, int);

int main(int argc, char** argv) {
    const char* path = argc > 1 ? argv[1] : "/tmp/p1gl/libgfxstream_backend.dylib";
    void* h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 2; }
    // Exported symbol at 0x33e300, used only to obtain the dylib load base.
    void* sym = dlsym(h, "_Z26android_getOpenglesVersionPiS_");
    if (!sym) { fprintf(stderr, "dlsym failed: %s\n", dlerror()); return 3; }
    Dl_info info;
    if (!dladdr(sym, &info)) { fprintf(stderr, "dladdr failed\n"); return 4; }
    uintptr_t base = (uintptr_t)info.dli_fbase;
    printf("loaded %s at base %p\n", path, (void*)base);
    struct { uintptr_t off; const char* expect; } tests[] = {
        {0x2c6f98, "@VENDOR@"},
        {0x2c700c, "@RENDERER@"},
        {0x2c7080, "@VERSION@"},
    };
    int bad = 0;
    for (int i = 0; i < 3; i++) {
        Getter g = (Getter)(base + tests[i].off);
        const char* s0 = g(NULL, 0);
        const char* s1 = g(NULL, 1);
        printf("  @0x%lx -> gles2=%s | gles1=%s\n", (unsigned long)tests[i].off,
               s0 ? s0 : "(null)", s1 ? s1 : "(null)");
        if (!s0 || strcmp(s0, tests[i].expect) != 0) bad = 1;
    }
    dlclose(h);
    return bad ? 1 : 0;
}
'''


def dlopen_test(path, sdk_lib):
    """Compile a tiny arm64 harness with emulator rpath, dlopen patched lib, call getters."""
    src = os.path.join(WORKDIR, "gl_getter_test.c")
    binp = os.path.join(WORKDIR, "gl_getter_test")
    code = (C_HARNESS.replace("@VENDOR@", TARGET_VENDOR)
            .replace("@RENDERER@", TARGET_RENDERER)
            .replace("@VERSION@", TARGET_VERSION))
    open(src, "w").write(code)
    try:
        sdk_path = subprocess.check_output(
            ["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True
        ).strip()
        clang = subprocess.check_output(
            ["/usr/bin/xcrun", "--find", "clang"], text=True
        ).strip()
    except Exception as e:
        print("skip dlopen test (xcrun unavailable):", e)
        return
    lib64 = os.path.dirname(sdk_lib)
    sys.stdout.flush()
    subprocess.run(
        [
            clang,
            "-arch",
            "arm64",
            "-isysroot",
            sdk_path,
            "-o",
            binp,
            src,
            "-Wl,-rpath," + lib64,
        ],
        check=True,
    )
    r = subprocess.run([binp, path])
    if r.returncode != 0:
        raise SystemExit("dlopen/getter test failed: exit %d" % r.returncode)


def main():
    global WORKDIR
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--apply", action="store_true", help="patch SDK library in place (backs up first)")
    ap.add_argument("--restore", action="store_true", help="restore SDK library from /tmp/p1gl backup")
    ap.add_argument("--lib", help="path of libgfxstream_backend.dylib to patch (default: copy SDK to /tmp/p1gl)")
    ap.add_argument("--verify", action="store_true", help="verify only, do not patch")
    ap.add_argument("--dlopen-test", action="store_true", help="dlopen patched copy and call the 3 getters")
    ap.add_argument("--no-sign", action="store_true", help="skip ad-hoc codesign (for inspection only)")
    ap.add_argument("--force", action="store_true", help="accept unknown SHA256 (still checks bytes)")
    ap.add_argument("--workdir", default=WORKDIR, help="scratch/backup directory (default: /tmp/p1gl)")
    args = ap.parse_args()

    WORKDIR = args.workdir
    os.makedirs(WORKDIR, exist_ok=True)
    sdk_lib = find_sdk_lib()
    backup = os.path.join(WORKDIR, "libgfxstream_backend.dylib.orig-37.3.10")
    copy_path = os.path.join(WORKDIR, "libgfxstream_backend.dylib")

    if args.restore:
        if not os.path.isfile(backup):
            raise SystemExit("backup not found: " + backup)
        if sha256_file(backup) != EXPECTED_SHA256:
            print("warning: backup sha256 differs from known original", file=sys.stderr)
        shutil.copy2(backup, sdk_lib)
        print("restored %s from %s" % (sdk_lib, backup))
        print("sha256:", sha256_file(sdk_lib))
        return

    if args.lib:
        target = os.path.realpath(args.lib)
    elif args.apply:
        target = copy_path
        if not os.path.isfile(backup):
            shutil.copy2(sdk_lib, backup)
            print("backed up original -> " + backup)
        elif sha256_file(backup) != EXPECTED_SHA256:
            print("warning: existing backup sha256 differs from known original", file=sys.stderr)
        shutil.copy2(backup if os.path.isfile(backup) else sdk_lib, target)
    else:
        target = copy_path
        shutil.copy2(sdk_lib, target)
        if not os.path.isfile(backup):
            shutil.copy2(sdk_lib, backup)

    print("SDK library:", sdk_lib)
    print("target     :", target)
    src_hash = sha256_file(target) if os.path.isfile(target) else None
    size = os.path.getsize(target)
    print("size       :", size)
    print("sha256     :", src_hash)
    if src_hash not in (EXPECTED_SHA256,) and not args.force:
        # Allow already patched target in verify / re-run mode.
        data0 = open(target, "rb").read()
        already = all(bytes(data0[p["off"]:p["off"] + len(p["new"])]) == p["new"] for p in CODE_PATCHES)
        if not already:
            raise SystemExit(
                "sha256 mismatch: expected %s (emulator %s). Use --force to try anyway."
                % (EXPECTED_SHA256, EXPECTED_VERSION)
            )

    if args.verify:
        ok = verify_patched(target, check_sig=not args.no_sign)
        sys.exit(0 if ok else 1)

    data = bytearray(open(target, "rb").read())
    data = patch_bytes(data)
    open(target, "wb").write(data)
    if not args.no_sign:
        codesign_ad_hoc(target)
        print("ad-hoc re-signed:", target)

    print("\npatched manifest:")
    for p in CODE_PATCHES:
        print("  %s" % p["name"])
        print("    symbol : %s" % p["symbol"])
        print("    code   : %#x: %s -> %s" % (p["off"], p["orig"].hex(" "), p["new"].hex(" ")))
        print("    string : %#x: %r" % (p["string_off"], p["string"]))
    print("\nverify:")
    ok = verify_patched(target, check_sig=not args.no_sign)
    if not ok:
        sys.exit(1)

    if args.dlopen_test:
        print("\ndlopen / getter smoke test:")
        dlopen_test(target, sdk_lib)

    if args.apply:
        tmp = sdk_lib + ".new"
        shutil.copy2(target, tmp)
        os.replace(tmp, sdk_lib)
        target = sdk_lib
        print("\ninstalled atomically ->", target)
        if not verify_patched(target, check_sig=not args.no_sign):
            sys.exit(1)

    print("\nPatched copy ready at:", target)
    print("patched sha256:", sha256_file(target))
    if not args.apply:
        print("SDK original was NOT modified. Use --apply to patch SDK in place.")


if __name__ == "__main__":
    main()
