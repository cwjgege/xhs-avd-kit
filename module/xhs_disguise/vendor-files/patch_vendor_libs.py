#!/usr/bin/env python3
"""Patch the emulator GL/Vulkan libraries shipped in vendor-files so that no
runtime path or GL extension still carries emulator names.

Run from the module directory:  python3 vendor-files/patch_vendor_libs.py
The source binaries are the A14 emulator's /vendor/lib64 libs; the patched
copies are committed in vendor-files/, so this script only documents/rebuilds
them when the emulator image updates. Same-or-shorter replacements, NUL-padded.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))

PATCHES = {
    "egl/libEGL_adreno.so": [
        ("libGoldfishProfiler.so", "libAdrenoProfiler.so"),
        ("libEGL_emulation.so", "libEGL_adreno.so"),
        ("libGLESv1_CM_emulation.so", "libGLESv1_CM_adreno.so"),
        ("libGLESv2_emulation.so", "libGLESv2_adreno.so"),
        ("libGLESv1_CM_emulation", "libGLESv1_CM_adreno"),
        ("libGLESv2_emulation", "libGLESv2_adreno"),
        ("EGL_emulation", "EGL_adreno"),
        ("/dev/goldfish_pipe_dprctd", "/dev/.gpipe_dprctd"),
        ("/dev/goldfish_sync", "/dev/.gsync"),
        ("ANDROID_EMU_", "ANDROIDGLM_"),
        ("Google Android emulator", "Qualcomm"),
    ],
    "egl/libGLESv2_adreno.so": [
        ("libGLESv2_emulation.so", "libGLESv2_adreno.so"),
        ("libGLESv2_emulation", "libGLESv2_adreno"),
        ("GLESv2_emulation", "GLESv2_adreno"),
    ],
    "egl/libGLESv1_CM_adreno.so": [
        ("libGLESv1_CM_emulation.so", "libGLESv1_CM_adreno.so"),
        ("libGLESv1_CM_emulation", "libGLESv1_CM_adreno"),
        ("GLES_emulation", "GLES_adreno"),
    ],
    "lib64/libOpenglSystemCommon.so": [
        ("/dev/goldfish_pipe_dprctd", "/dev/.gpipe_dprctd"),
        ("/dev/goldfish_address_space", "/dev/.gaddr"),
    ],
    "lib64/libOpenglCodecCommon.so": [
        ("/dev/goldfish_pipe_dprctd", "/dev/.gpipe_dprctd"),
        ("ANDROID_EMU_", "ANDROIDGLM_"),
    ],
    "lib64/libvulkan_enc.so": [
        ("/dev/goldfish_address_space", "/dev/.gaddr"),
        ("/dev/goldfish_sync", "/dev/.gsync"),
    ],
    "lib64/libGLESv2_enc.so": [
        ("ANDROID_EMU_", "ANDROIDGLM_"),
    ],
    "hw/android.hardware.graphics.mapper@3.0-impl-adreno.so": [
        ("/dev/goldfish_address_space", "/dev/.gaddr"),
    ],
    "hw/android.hardware.sensors@2.1-impl.ranchu.so": [
        ("/dev/goldfish_pipe_dprctd", "/dev/.gpipe_dprctd"),
    ],
    "lib64/libcodec2_goldfish_common.so": [
        ("/dev/goldfish_address_space", "/dev/.gaddr"),
    ],
    "bin/hw/android.hardware.graphics.allocator@3.0-service.ranchu": [
        ("/dev/goldfish_pipe_dprctd", "/dev/.gpipe_dprctd"),
        ("/dev/goldfish_address_space", "/dev/.gaddr"),
    ],
    "bin/hw/android.hardware.camera.provider.ranchu": [
        ("/dev/goldfish_pipe_dprctd", "/dev/.gpipe_dprctd"),
    ],
    "bin/qemu-props": [
        ("/dev/goldfish_pipe_dprctd", "/dev/.gpipe_dprctd"),
    ],
}


def patch(path, pairs):
    data = bytearray(open(path, "rb").read())
    changed = False
    for old, new in pairs:
        o, n = old.encode(), new.encode()
        assert len(n) <= len(o), (old, new)
        rep = n + b"\0" * (len(o) - len(n))
        c = data.count(o)
        if c:
            data = bytearray(bytes(data).replace(o, rep))
            changed = True
        print(f"  {c}x {old} -> {new}")
    if changed:
        open(path, "wb").write(data)


def main():
    for rel, pairs in PATCHES.items():
        path = os.path.join(HERE, rel)
        if not os.path.isfile(path):
            print("missing", path)
            sys.exit(1)
        print("patch", rel)
        patch(path, pairs)


if __name__ == "__main__":
    main()
