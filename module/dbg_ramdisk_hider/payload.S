// Self-contained AArch64 payload for dbg_ramdisk_hider v1.1.
// Copied into an anonymous RX page before the module library is dlclose()d.
// Each hook preserves x0/x1 for the tail call to the original libc function.
.text

.macro DEF_HOOK name, orig_slot, errno_slot
.p2align 4
.global \name
.type \name, %function
\name:
    cbz x0, 10f
    adr x9, 11f
    mov x10, #0
12:
    ldrb w11, [x0, x10]
    ldrb w12, [x9, x10]
    cmp w11, w12
    b.ne 10f
    add x10, x10, #1
    cmp x10, #14
    b.lo 12b
    ldrb w11, [x0, #14]
    cbz w11, 13f
    cmp w11, #0x2f            // '/'
    b.ne 10f
13:
    stp x29, x30, [sp, #-16]!
    adr x9, \errno_slot
    ldr x9, [x9]
    blr x9
    mov w11, #2               // ENOENT
    str w11, [x0]
    ldp x29, x30, [sp], #16
    mov w0, #-1
    ret
10:
    adr x9, \orig_slot
    ldr x16, [x9]
    cbz x16, 14f
    br x16
14:
    mov w0, #-1
    ret
11:
    .asciz "/debug_ramdisk"
    .p2align 3
.endm

DEF_HOOK hook_stat64, slot_stat64_orig, slot_stat64_errno
slot_stat64_orig:  .quad 0
slot_stat64_errno: .quad 0

DEF_HOOK hook_lstat64, slot_lstat64_orig, slot_lstat64_errno
slot_lstat64_orig:  .quad 0
slot_lstat64_errno: .quad 0

DEF_HOOK hook_access, slot_access_orig, slot_access_errno
slot_access_orig:  .quad 0
slot_access_errno: .quad 0
