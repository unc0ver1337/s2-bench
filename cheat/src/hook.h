// bench inline hook — fixed 16-byte detour, PI-verified prologue.
// Every target must start with four position-independent instructions.
// If it does not, installHook refuses and returns false (fail closed).
#pragma once

#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <libkern/OSCacheControl.h>

namespace bench {

// Whitelist of instruction forms that do not depend on the program counter.
static inline bool piInstruction(uint32_t w) {
    if ((w & 0x3A000000u) == 0x28000000u) return true;  // STP/LDP/STNP/LDNP, all widths, all addressing modes
    if ((w & 0x1F000000u) == 0x11000000u) return true;  // ADD/SUB immediate
    if ((w & 0x7FE0FFE0u) == 0x2A0003E0u) return true;  // MOV (register)
    if ((w & 0x1F800000u) == 0x12800000u) return true;  // MOVN/MOVZ/MOVK
    if (w == 0xD503201Fu) return true;                  // NOP
    return false;
}

// Emits: ldr x16, #8 ; br x16 ; .quad destination   (16 bytes)
static inline void emitAbsJump(uint8_t* at, uint64_t destination) {
    uint32_t* words = reinterpret_cast<uint32_t*>(at);
    words[0] = 0x58000050u;  // ldr x16, #8
    words[1] = 0xD61F0200u;  // br x16
    memcpy(at + 8, &destination, sizeof(destination));
}

static inline bool protectRange(void* address, size_t length, int protection) {
    uintptr_t page = reinterpret_cast<uintptr_t>(address) & ~static_cast<uintptr_t>(0x3FFF);
    uintptr_t last = (reinterpret_cast<uintptr_t>(address) + length - 1) & ~static_cast<uintptr_t>(0x3FFF);
    return mprotect(reinterpret_cast<void*>(page), last - page + 0x4000, protection) == 0;
}

// Replaces the first 16 bytes of target with a jump to detour.
// The displaced instructions live in an executable trampoline followed by a jump to target+16.
static inline bool installHook(void* target, void* detour, void** trampolineOut) {
    if (!target || !detour || !trampolineOut) return false;

    uint32_t* prologue = reinterpret_cast<uint32_t*>(target);
    for (int i = 0; i < 4; ++i) {
        if (!piInstruction(prologue[i])) return false;
    }

    // Trampoline is written RW, then flipped RX. Some kernels refuse RWX pages outright
    // but still allow an mprotect to executable on an anonymous mapping this process owns.
    uint8_t* trampoline = reinterpret_cast<uint8_t*>(
        mmap(nullptr, 0x4000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0));
    if (trampoline == MAP_FAILED) return false;
    memset(trampoline, 0, 0x4000);

    memcpy(trampoline, target, 16);
    emitAbsJump(trampoline + 16, reinterpret_cast<uint64_t>(target) + 16);

    if (!protectRange(trampoline, 32, PROT_READ | PROT_EXEC)) {
        munmap(trampoline, 0x4000);
        return false;
    }

    if (!protectRange(target, 16, PROT_READ | PROT_WRITE)) {
        munmap(trampoline, 0x4000);
        return false;
    }
    emitAbsJump(reinterpret_cast<uint8_t*>(target), reinterpret_cast<uint64_t>(detour));
    protectRange(target, 16, PROT_READ | PROT_EXEC);

    sys_icache_invalidate(target, 16);
    sys_icache_invalidate(trampoline, 32);

    *trampolineOut = trampoline;
    return true;
}

}  // namespace bench
