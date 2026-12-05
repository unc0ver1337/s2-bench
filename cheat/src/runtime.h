// bench runtime — image base discovery and il2cpp entry points by RVA.
// The binary exports no il2cpp_* symbols; every entry point is a direct address.
#pragma once

#include <stdint.h>
#include <string.h>
#include <math.h>
#include <mach-o/dyld.h>
#include <dlfcn.h>

namespace bench {

struct Vec2 { float x, y; };
struct Vec3 { float x, y, z; };

static inline Vec3 vec3Add(Vec3 a, Vec3 b) { return {a.x + b.x, a.y + b.y, a.z + b.z}; }
static inline Vec3 vec3Sub(Vec3 a, Vec3 b) { return {a.x - b.x, a.y - b.y, a.z - b.z}; }
static inline float vec3Len(Vec3 v) { return sqrtf(v.x * v.x + v.y * v.y + v.z * v.z); }

// Resolved once at +load. UnityFramework is the image that owns the game code.
inline uintptr_t gImageBase = 0;

static inline uintptr_t findImageBase(const char* needle) {
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        const char* name = _dyld_get_image_name(i);
        if (name && strstr(name, needle)) {
            return reinterpret_cast<uintptr_t>(_dyld_get_image_header(i));
        }
    }
    return 0;
}

// Offsets are file offsets in a single-segment dylib: RVA == vmaddr.
static inline void* atRVA(uintptr_t rva) {
    return reinterpret_cast<void*>(gImageBase + rva);
}

// ---- il2cpp entry points (verified in disassembly: no hidden MethodInfo argument) ----
constexpr uintptr_t RVA_CharacterBindings_ctor      = 0x34B56A0;  // void .ctor(CharacterBindings*)
constexpr uintptr_t RVA_Animator_GetBoneTransform   = 0x805B644;  // Transform* (Animator*, int32 bone)
constexpr uintptr_t RVA_Transform_get_position      = 0x81292D4;  // Vec3 (Transform*)
constexpr uintptr_t RVA_Camera_get_main             = 0x807F130;  // Camera* ()
constexpr uintptr_t RVA_Camera_WorldToScreenPoint   = 0x807E9F8;  // Vec3 (Camera*, Vec3)
constexpr uintptr_t RVA_AimingArea_hjms             = 0x374CE8C;  // void (AimingAreaComponent*, Vec2)

// ---- Axlebolt.Warden.IOS.Instance (managed facade) ----
constexpr uintptr_t RVA_Warden_Get                  = 0x38A0C28;  // Task<byte[]> Get()
constexpr uintptr_t RVA_Warden_GetArgs              = 0x38A0D10;  // Task<byte[]> Get(string, string)

// ---- field offsets ----
constexpr uintptr_t OFF_Object_CachedPtr            = 0x10;  // UnityEngine.Object.m_CachedPtr
constexpr uintptr_t OFF_CharacterBindings_Animator  = 0x30;
constexpr uintptr_t OFF_AimingArea_PreviousPosition = 0x70;  // Vector2 ftnv
constexpr uintptr_t OFF_AimingArea_Flag             = 0x78;  // bool zvqw

// UnityEngine.HumanBodyBones
enum : int {
    BoneHips = 0,
    BoneLeftUpperLeg = 1,
    BoneRightUpperLeg = 2,
    BoneLeftLowerLeg = 3,
    BoneRightLowerLeg = 4,
    BoneLeftFoot = 5,
    BoneRightFoot = 6,
    BoneSpine = 7,
    BoneChest = 8,
    BoneNeck = 9,
    BoneHead = 10,
    BoneLeftShoulder = 11,
    BoneRightShoulder = 12,
    BoneLeftUpperArm = 13,
    BoneRightUpperArm = 14,
    BoneLeftLowerArm = 15,
    BoneRightLowerArm = 16,
    BoneLeftHand = 17,
    BoneRightHand = 18,
};

// ---- resolved function pointers ----
using FnCtor           = void (*)(void*, void*);
using FnGetBone        = void* (*)(void*, int);
using FnGetPosition    = Vec3 (*)(void*);
using FnGetMainCamera  = void* (*)();
using FnWorldToScreen  = Vec3 (*)(void*, Vec3);
using FnAim            = void (*)(void*, Vec2);
using FnWardenGet      = void* (*)(void*, void*);
using FnWardenGetArgs  = void* (*)(void*, void*, void*, void*);

inline FnCtor          gCharacterBindingsCtor = nullptr;
inline FnGetBone       gGetBoneTransform      = nullptr;
inline FnGetPosition   gGetPosition           = nullptr;
inline FnGetMainCamera gGetMainCamera         = nullptr;
inline FnWorldToScreen gWorldToScreen         = nullptr;
inline FnAim           gApplyAim              = nullptr;
inline FnWardenGet     gWardenGetOriginal     = nullptr;
inline FnWardenGetArgs gWardenGetArgsOriginal = nullptr;

static inline bool resolveGameSymbols() {
    if (!gImageBase) gImageBase = findImageBase("UnityFramework");
    if (!gImageBase) return false;
    gCharacterBindingsCtor = reinterpret_cast<FnCtor>(atRVA(RVA_CharacterBindings_ctor));
    gGetBoneTransform      = reinterpret_cast<FnGetBone>(atRVA(RVA_Animator_GetBoneTransform));
    gGetPosition           = reinterpret_cast<FnGetPosition>(atRVA(RVA_Transform_get_position));
    gGetMainCamera         = reinterpret_cast<FnGetMainCamera>(atRVA(RVA_Camera_get_main));
    gWorldToScreen         = reinterpret_cast<FnWorldToScreen>(atRVA(RVA_Camera_WorldToScreenPoint));
    gApplyAim              = reinterpret_cast<FnAim>(atRVA(RVA_AimingArea_hjms));
    return true;
}

// A managed object is alive while its native peer is attached.
static inline bool isAlive(void* managedObject) {
    if (!managedObject) return false;
    uintptr_t cached = *reinterpret_cast<uintptr_t*>(
        reinterpret_cast<uint8_t*>(managedObject) + OFF_Object_CachedPtr);
    return cached != 0;
}

}  // namespace bench
