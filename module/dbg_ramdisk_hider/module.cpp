#include <sys/types.h>
#include <jni.h>
#include "zygisk.hpp"
#include "payload_blob.h"
#include <android/log.h>
#include <dlfcn.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>

#define TAG "DbgRamdiskHider"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, TAG, __VA_ARGS__)

static zygisk::Api *g_api = nullptr;
static JNIEnv *g_env = nullptr;

static inline bool is_hidden_path(const char *p) {
    if (p == nullptr) return false;
    if (strncmp(p, "/debug_ramdisk", 14) != 0) return false;
    return p[14] == '\0' || p[14] == '/';
}

/* -------------------------------------------------------------------------
 * v1.1: hooks live in an anonymous RX page, independent of the module .so.
 * This lets us set DLCLOSE_MODULE_LIBRARY so Zygisk Next can unload both this
 * module library and its own libzygisk.so after specialization (avoiding
 * /data/adb/... .so entries in /proc/self/maps of target apps).
 * ------------------------------------------------------------------------- */

static void *g_payload = nullptr;
static void *g_orig_stat64 = nullptr;
static void *g_orig_lstat64 = nullptr;
static void *g_orig_access = nullptr;

static bool find_lib_ino(const char *needle, dev_t &dev, ino_t &ino) {
    FILE *f = fopen("/proc/self/maps", "r");
    if (f == nullptr) return false;
    char line[512];
    bool found = false;
    while (fgets(line, sizeof(line), f) != nullptr) {
        char *p = strchr(line, '/');
        if (p == nullptr) continue;
        char *nl = strchr(p, '\n');
        if (nl != nullptr) *nl = '\0';
        if (strstr(p, needle) != nullptr) {
            struct stat st;
            if (stat(p, &st) == 0) {
                dev = st.st_dev;
                ino = st.st_ino;
                found = true;
                break;
            }
        }
    }
    fclose(f);
    return found;
}

static void flush_icache(void *start, size_t len) {
#if defined(__aarch64__)
    uintptr_t begin = reinterpret_cast<uintptr_t>(start) & ~static_cast<uintptr_t>(63);
    uintptr_t end = (reinterpret_cast<uintptr_t>(start) + len + 63) & ~static_cast<uintptr_t>(63);
    for (uintptr_t a = begin; a < end; a += 64) {
        asm volatile("dc cvau, %0" :: "r"(a) : "memory");
    }
    asm volatile("dsb ish" ::: "memory");
    for (uintptr_t a = begin; a < end; a += 64) {
        asm volatile("ic ivau, %0" :: "r"(a) : "memory");
    }
    asm volatile("dsb ish\n\tisb" ::: "memory");
#else
    (void)start; (void)len;
#endif
}

static bool setup_payload() {
    if (g_payload != nullptr) return true;

    void *page = mmap(nullptr, kPayloadPageSize, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (page == MAP_FAILED) {
        LOGE("mmap payload failed: %s", strerror(errno));
        return false;
    }
    memcpy(page, kPayloadBlob, kPayloadBlobSize);

    void *errno_fn = dlsym(RTLD_DEFAULT, "__errno");
    void *s = dlsym(RTLD_DEFAULT, "stat64");
    void *l = dlsym(RTLD_DEFAULT, "lstat64");
    void *a = dlsym(RTLD_DEFAULT, "access");
    if (errno_fn == nullptr || s == nullptr || l == nullptr || a == nullptr) {
        LOGE("dlsym libc funcs failed: errno=%p stat64=%p lstat64=%p access=%p",
             errno_fn, s, l, a);
        munmap(page, kPayloadPageSize);
        return false;
    }
    auto base = static_cast<uint8_t *>(page);
    *reinterpret_cast<void **>(base + OFF_SLOT_STAT_ERRNO) = errno_fn;
    *reinterpret_cast<void **>(base + OFF_SLOT_LSTAT_ERRNO) = errno_fn;
    *reinterpret_cast<void **>(base + OFF_SLOT_ACCESS_ERRNO) = errno_fn;
    // Pre-fill orig with libc addresses so the hooks are already safe if
    // invoked during/just after pltHookCommit, before we copy final backups.
    *reinterpret_cast<void **>(base + OFF_SLOT_STAT_ORIG) = s;
    *reinterpret_cast<void **>(base + OFF_SLOT_LSTAT_ORIG) = l;
    *reinterpret_cast<void **>(base + OFF_SLOT_ACCESS_ORIG) = a;

    if (mprotect(page, kPayloadPageSize, PROT_READ | PROT_EXEC) != 0) {
        LOGE("mprotect payload RX failed: %s", strerror(errno));
        munmap(page, kPayloadPageSize);
        return false;
    }
    flush_icache(page, kPayloadPageSize);
    g_payload = page;
    return true;
}

static bool register_payload_lib(const char *libname, bool verbose) {
    if (g_payload == nullptr) return false;
    dev_t dev = 0;
    ino_t ino = 0;
    if (!find_lib_ino(libname, dev, ino)) {
        if (verbose) LOGE("payload: lib not mapped: %s", libname);
        return false;
    }
    auto base = static_cast<uint8_t *>(g_payload);
    g_api->pltHookRegister(dev, ino, "stat64",
                           reinterpret_cast<void *>(base + OFF_HOOK_STAT64),
                           &g_orig_stat64);
    g_api->pltHookRegister(dev, ino, "lstat64",
                           reinterpret_cast<void *>(base + OFF_HOOK_LSTAT64),
                           &g_orig_lstat64);
    g_api->pltHookRegister(dev, ino, "access",
                           reinterpret_cast<void *>(base + OFF_HOOK_ACCESS),
                           &g_orig_access);
    return true;
}

static bool copy_orig_to_payload() {
    if (g_payload == nullptr) return false;
    auto base = static_cast<uint8_t *>(g_payload);
    if (mprotect(g_payload, kPayloadPageSize, PROT_READ | PROT_WRITE) != 0) {
        LOGE("mprotect payload RW failed: %s", strerror(errno));
        return false;
    }
    if (g_orig_stat64) *reinterpret_cast<void **>(base + OFF_SLOT_STAT_ORIG) = g_orig_stat64;
    if (g_orig_lstat64) *reinterpret_cast<void **>(base + OFF_SLOT_LSTAT_ORIG) = g_orig_lstat64;
    if (g_orig_access) *reinterpret_cast<void **>(base + OFF_SLOT_ACCESS_ORIG) = g_orig_access;
    if (mprotect(g_payload, kPayloadPageSize, PROT_READ | PROT_EXEC) != 0) {
        LOGE("mprotect payload RX2 failed: %s", strerror(errno));
        return false;
    }
    flush_icache(g_payload, kPayloadPageSize);
    return true;
}

/* -------------------------------------------------------------------------
 * Fallback hooks kept in the module .so (v1.0 style). Used only if the
 * anonymous payload cannot be set up; in that path we do NOT request
 * DLCLOSE_MODULE_LIBRARY, because these functions must stay mapped.
 * ------------------------------------------------------------------------- */

static int (*fb_orig_stat64)(const char *, struct stat64 *) = nullptr;
static int (*fb_orig_lstat64)(const char *, struct stat64 *) = nullptr;
static int (*fb_orig_access)(const char *, int) = nullptr;
static jint (*fb_orig_getBooleanAttributes0)(JNIEnv *, jobject, jstring) = nullptr;

static int fb_hook_stat64(const char *path, struct stat64 *buf) {
    if (is_hidden_path(path)) { errno = ENOENT; return -1; }
    return fb_orig_stat64 ? fb_orig_stat64(path, buf) : (errno = ENOENT, -1);
}
static int fb_hook_lstat64(const char *path, struct stat64 *buf) {
    if (is_hidden_path(path)) { errno = ENOENT; return -1; }
    return fb_orig_lstat64 ? fb_orig_lstat64(path, buf) : (errno = ENOENT, -1);
}
static int fb_hook_access(const char *path, int mode) {
    if (is_hidden_path(path)) { errno = ENOENT; return -1; }
    return fb_orig_access ? fb_orig_access(path, mode) : (errno = ENOENT, -1);
}
static jint fb_hook_getBooleanAttributes0(JNIEnv *env, jobject thiz, jstring path) {
    if (path != nullptr) {
        const char *p = env->GetStringUTFChars(path, nullptr);
        if (p != nullptr) {
            bool hide = is_hidden_path(p);
            env->ReleaseStringUTFChars(path, p);
            if (hide) return 0;
        } else {
            env->ExceptionClear();
        }
    }
    return fb_orig_getBooleanAttributes0 ? fb_orig_getBooleanAttributes0(env, thiz, path) : 0;
}

static bool register_fallback_lib(const char *libname, bool verbose) {
    fb_orig_stat64 = nullptr;
    fb_orig_lstat64 = nullptr;
    fb_orig_access = nullptr;
    dev_t dev = 0;
    ino_t ino = 0;
    if (!find_lib_ino(libname, dev, ino)) {
        if (verbose) LOGE("fallback: lib not mapped: %s", libname);
        return false;
    }
    g_api->pltHookRegister(dev, ino, "stat64", reinterpret_cast<void *>(fb_hook_stat64),
                           reinterpret_cast<void **>(&fb_orig_stat64));
    g_api->pltHookRegister(dev, ino, "lstat64", reinterpret_cast<void *>(fb_hook_lstat64),
                           reinterpret_cast<void **>(&fb_orig_lstat64));
    g_api->pltHookRegister(dev, ino, "access", reinterpret_cast<void *>(fb_hook_access),
                           reinterpret_cast<void **>(&fb_orig_access));
    return true;
}

static void install_fallback(bool verbose) {
    fb_orig_stat64 = reinterpret_cast<int (*)(const char *, struct stat64 *)>(
            dlsym(RTLD_DEFAULT, "stat64"));
    fb_orig_lstat64 = reinterpret_cast<int (*)(const char *, struct stat64 *)>(
            dlsym(RTLD_DEFAULT, "lstat64"));
    fb_orig_access = reinterpret_cast<int (*)(const char *, int)>(
            dlsym(RTLD_DEFAULT, "access"));
    bool lib1 = register_fallback_lib("libopenjdk.so", verbose);
    bool lib2 = register_fallback_lib("libjavacore.so", verbose);
    if (lib1 || lib2) g_api->pltHookCommit();

    JNINativeMethod methods[] = {{
            const_cast<char *>("getBooleanAttributes0"),
            const_cast<char *>("(Ljava/lang/String;)I"),
            reinterpret_cast<void *>(fb_hook_getBooleanAttributes0)
    }};
    g_api->hookJniNativeMethods(g_env, "java/io/UnixFileSystem", methods, 1);
    fb_orig_getBooleanAttributes0 =
            reinterpret_cast<jint (*)(JNIEnv *, jobject, jstring)>(methods[0].fnPtr);
}

class DbgRamdiskHider : public zygisk::ModuleBase {
public:
    void onLoad(zygisk::Api *api, JNIEnv *env) override {
        g_api = api;
        g_env = env;
    }

    void preAppSpecialize(zygisk::AppSpecializeArgs *args) override {
        const char *nice = nullptr;
        if (g_env != nullptr && args != nullptr && args->nice_name != nullptr) {
            nice = g_env->GetStringUTFChars(args->nice_name, nullptr);
        }
        bool verbose = nice != nullptr && (
                strstr(nice, "envcheck") != nullptr ||
                strstr(nice, "byxiaorun.detector") != nullptr ||
                strstr(nice, "integritychecker") != nullptr ||
                strstr(nice, "integritycheck") != nullptr ||
                strstr(nice, "keyattestation") != nullptr);

        bool payload_ready = false;
        if (setup_payload()) {
            bool lib1 = register_payload_lib("libopenjdk.so", verbose);
            bool lib2 = register_payload_lib("libjavacore.so", verbose);
            bool commit = false;
            if (lib1 || lib2) commit = g_api->pltHookCommit();
            if (commit) {
                copy_orig_to_payload();
                payload_ready = true;
            }
            if (verbose) {
                LOGI("hook %s: anon=1 commit=%d openjdk=%d javacore=%d orig=%p/%p/%p",
                     nice ? nice : "?", commit ? 1 : 0, lib1 ? 1 : 0, lib2 ? 1 : 0,
                     g_orig_stat64, g_orig_lstat64, g_orig_access);
            }
        }

        if (payload_ready) {
            // Module .so is no longer needed; let Zygisk Next unload it (and
            // its own libzygisk.so) after postAppSpecialize.
            g_api->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
        } else {
            // Keep this library mapped for fallback hook functions.
            install_fallback(verbose);
            LOGI("hook %s: fallback(jni+plt) in module .so", nice ? nice : "?");
        }

        if (nice != nullptr) {
            g_env->ReleaseStringUTFChars(args->nice_name, nice);
        }
    }

    void preServerSpecialize(zygisk::ServerSpecializeArgs *) override {
        g_api->setOption(zygisk::Option::DLCLOSE_MODULE_LIBRARY);
    }
};

REGISTER_ZYGISK_MODULE(DbgRamdiskHider)
