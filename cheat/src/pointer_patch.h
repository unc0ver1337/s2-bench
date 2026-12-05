// bench method-pointer hook.
//
// il2cpp dispatches every managed call through the codegen module pointer table:
// an array of Il2CppMethodPointer values in __DATA/__DATA_CONST. Replacing one
// entry redirects the method without touching a single byte of __TEXT, so a
// page hash of the game's code stays byte-identical to the store build.
//
// The table is populated at load time and consumed when the class is initialized,
// which happens long after this dylib's constructor runs. Patching that early
// also seeds the vtable slots, so virtual and interface calls observe the hook.
#pragma once

#include <stdint.h>
#include <string.h>
#include <errno.h>
#include <sys/mman.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <libkern/OSCacheControl.h>

#include "log.h"

namespace bench {

struct TextRange {
    uintptr_t begin = 0;
    uintptr_t end = 0;
    bool valid() const { return begin != 0 && end > begin; }
};

inline const mach_header_64* imageHeaderNamed(const char* needle) {
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        const char* name = _dyld_get_image_name(i);
        if (name && strstr(name, needle)) {
            return reinterpret_cast<const mach_header_64*>(_dyld_get_image_header(i));
        }
    }
    return nullptr;
}

// Slide-correct view of an image: load address minus the vmaddr of __TEXT.
inline bool imageTextRange(const mach_header_64* header, TextRange* out, uintptr_t* slideOut) {
    const uint8_t* cursor = reinterpret_cast<const uint8_t*>(header + 1);
    for (uint32_t i = 0; i < header->ncmds; ++i) {
        const load_command* command = reinterpret_cast<const load_command*>(cursor);
        if (command->cmd == LC_SEGMENT_64) {
            const segment_command_64* segment = reinterpret_cast<const segment_command_64*>(command);
            if (strcmp(segment->segname, "__TEXT") == 0) {
                uintptr_t slide = reinterpret_cast<uintptr_t>(header) - segment->vmaddr;
                out->begin = slide + segment->vmaddr;
                out->end = out->begin + segment->vmsize;
                if (slideOut) *slideOut = slide;
                return true;
            }
        }
        cursor += command->cmdsize;
    }
    return false;
}

inline bool isDataSegment(const char* name) {
    return strcmp(name, "__DATA") == 0 || strcmp(name, "__DATA_CONST") == 0 ||
           strcmp(name, "__AUTH") == 0 || strcmp(name, "__AUTH_CONST") == 0;
}

inline int protFromInit(uint32_t initprot) {
    int prot = 0;
    if (initprot & VM_PROT_READ) prot |= PROT_READ;
    if (initprot & VM_PROT_WRITE) prot |= PROT_WRITE;
    if (initprot & VM_PROT_EXECUTE) prot |= PROT_EXEC;
    return prot;
}

inline bool writePointer(uintptr_t slot, void* value, int restoreProt) {
    uintptr_t page = slot & ~static_cast<uintptr_t>(0x3FFF);
    const size_t length = 0x4000;

    if (mprotect(reinterpret_cast<void*>(page), length, PROT_READ | PROT_WRITE) != 0) {
        trace("patch: mprotect RW failed at %p errno=%d", reinterpret_cast<void*>(slot), errno);
        return false;
    }
    *reinterpret_cast<void**>(slot) = value;
    sys_icache_invalidate(reinterpret_cast<void*>(slot), sizeof(void*));
    if (mprotect(reinterpret_cast<void*>(page), length, restoreProt) != 0) {
        trace("patch: mprotect restore failed at %p errno=%d", reinterpret_cast<void*>(slot), errno);
    }
    return true;
}

// Replaces every code-pointer slot equal to `target` inside the image's data
// segments. A slot is only accepted when a neighbour also points into __TEXT,
// which keeps a stray integer constant from being mistaken for a method slot.
inline int patchImagePointers(const char* imageNeedle, uintptr_t target, void* replacement,
                              void** originalOut, int maxHits) {
    const mach_header_64* header = imageHeaderNamed(imageNeedle);
    if (!header) {
        trace("patch: %s not mapped", imageNeedle);
        return 0;
    }

    TextRange text;
    uintptr_t slide = 0;
    if (!imageTextRange(header, &text, &slide)) {
        trace("patch: no __TEXT for %s", imageNeedle);
        return 0;
    }

    if (target < text.begin || target >= text.end) {
        trace("patch: target %p outside __TEXT [%p,%p)",
             reinterpret_cast<void*>(target),
             reinterpret_cast<void*>(text.begin), reinterpret_cast<void*>(text.end));
        return 0;
    }

    int hits = 0;
    const uint8_t* cursor = reinterpret_cast<const uint8_t*>(header + 1);
    for (uint32_t i = 0; i < header->ncmds && hits < maxHits; ++i) {
        const load_command* command = reinterpret_cast<const load_command*>(cursor);
        cursor += command->cmdsize;
        if (command->cmd != LC_SEGMENT_64) continue;

        const segment_command_64* segment = reinterpret_cast<const segment_command_64*>(command);
        if (!isDataSegment(segment->segname)) continue;

        uintptr_t start = slide + segment->vmaddr;
        uintptr_t end = start + segment->vmsize;
        int restore = protFromInit(segment->initprot);

        for (uintptr_t slot = start; slot + sizeof(void*) <= end; slot += sizeof(void*)) {
            if (*reinterpret_cast<volatile uintptr_t*>(slot) != target) continue;

            uintptr_t previous = slot >= start + sizeof(void*) ? *reinterpret_cast<uintptr_t*>(slot - sizeof(void*)) : 0;
            uintptr_t next = slot + 2 * sizeof(void*) <= end ? *reinterpret_cast<uintptr_t*>(slot + sizeof(void*)) : 0;
            bool neighbourIsCode = (previous > text.begin && previous < text.end) ||
                                   (next > text.begin && next < text.end);
            if (!neighbourIsCode) continue;

            if (!writePointer(slot, replacement, restore)) continue;
            if (hits == 0 && originalOut) *originalOut = reinterpret_cast<void*>(target);
            trace("patch: %s slot %p -> %p", segment->segname, reinterpret_cast<void*>(slot), replacement);
            ++hits;
        }
    }

    if (hits == 0) {
        trace("patch: no slot for %p in %s", reinterpret_cast<void*>(target), imageNeedle);
    }
    return hits;
}

}  // namespace bench
