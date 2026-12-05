#include "game.h"
#include "pointer_patch.h"

#include <string.h>

extern "C" void benchCharacterCtor(void* self, void* methodInfo);
extern "C" void benchAimDelta(void* self, bench::Vec2 delta);

namespace bench {

namespace {

FnCtor gOriginalCtor = nullptr;
FnAim gOriginalAim = nullptr;

bool gHooksInstalled = false;

}  // namespace

Game& Game::shared() {
    static Game instance;
    return instance;
}

bool Game::installHooks() {
    if (gHooksInstalled) return true;
    if (!resolveGameSymbols()) {
        bench::trace("hooks: image base unresolved");
        return false;
    }

    void* originalCtor = nullptr;
    int ctorHits = patchImagePointers(
        "UnityFramework",
        gImageBase + RVA_CharacterBindings_ctor,
        reinterpret_cast<void*>(&benchCharacterCtor),
        &originalCtor,
        8);
    if (ctorHits == 0) {
        bench::trace("hooks: CharacterBindings..ctor slot missing");
        return false;
    }
    gOriginalCtor = reinterpret_cast<FnCtor>(originalCtor);

    void* originalAim = nullptr;
    int aimHits = patchImagePointers(
        "UnityFramework",
        gImageBase + RVA_AimingArea_hjms,
        reinterpret_cast<void*>(&benchAimDelta),
        &originalAim,
        8);
    if (aimHits == 0) {
        bench::trace("hooks: AimingAreaComponent.hjms slot missing");
        return false;
    }
    gApplyAim = reinterpret_cast<FnAim>(originalAim);

    bench::trace("hooks: installed ctor=%d aim=%d base=%p",
                ctorHits, aimHits, reinterpret_cast<void*>(gImageBase));
    gHooksInstalled = true;
    return true;
}

void Game::addBinding(void* bindings) {
    if (!bindings) return;
    for (int i = 0; i < count_; ++i) {
        if (bindings_[i] == bindings) return;
    }
    if (count_ >= kMaxPlayers) {
        // Drop characters from finished matches so a long session keeps registering new ones.
        for (int i = count_ - 1; i >= 0; --i) {
            if (!isAlive(bindings_[i])) {
                --count_;
                bindings_[i] = bindings_[count_];
                memcpy(boneCache_[i], boneCache_[count_], sizeof(boneCache_[i]));
                memset(boneCache_[count_], 0, sizeof(boneCache_[count_]));
            }
        }
        if (count_ >= kMaxPlayers) return;
    }
    int slot = count_;
    bindings_[slot] = bindings;
    memset(boneCache_[slot], 0, sizeof(boneCache_[slot]));
    count_ = slot + 1;
}

void Game::noteAimInstance(void* instance) {
    if (instance) aimInstance_ = instance;
}

void* Game::cameraForFrame() {
    if (!gGetMainCamera) return nullptr;
    void* camera = gGetMainCamera();
    return isAlive(camera) ? camera : nullptr;
}

bool Game::resolveBones(PlayerSnapshot& snapshot, int slot) {
    void* animator = *reinterpret_cast<void**>(
        reinterpret_cast<uint8_t*>(snapshot.bindings) + OFF_CharacterBindings_Animator);
    if (!isAlive(animator)) return false;

    bool any = false;
    for (int bone = 0; bone < kMaxBones; ++bone) {
        void* transform = boneCache_[slot][bone];
        if (!isAlive(transform)) {
            transform = gGetBoneTransform(animator, bone);
            boneCache_[slot][bone] = transform;
        }
        if (!isAlive(transform)) {
            snapshot.hasBone[bone] = false;
            continue;
        }
        snapshot.world[bone] = gGetPosition(transform);
        snapshot.hasBone[bone] = true;
        any = true;
    }
    return any;
}

void Game::refresh() {
    snapshotCount_ = 0;

    void* camera = cameraForFrame();
    if (!camera) return;

    int out = 0;
    for (int slot = 0; slot < count_; ++slot) {
        void* bindings = bindings_[slot];
        if (!isAlive(bindings)) continue;

        PlayerSnapshot snapshot;
        snapshot.bindings = bindings;
        if (!resolveBones(snapshot, slot)) continue;

        // Head is the anchor for both distance and projection.
        if (snapshot.hasBone[BoneHead]) {
            Vec3 projected = gWorldToScreen(camera, snapshot.world[BoneHead]);
            snapshot.distance = projected.z;
            if (projected.z <= 0.0f) continue;
        } else {
            continue;
        }

        for (int bone = 0; bone < kMaxBones; ++bone) {
            if (!snapshot.hasBone[bone]) continue;
            Vec3 projected = gWorldToScreen(camera, snapshot.world[bone]);
            if (projected.z <= 0.0f) continue;
            snapshot.onScreen[bone] = true;
            snapshot.screen[bone] = {projected.x, screenHeight_ - projected.y};
        }

        if (snapshot.onScreen[BoneHead]) {
            float top = snapshot.screen[BoneHead].y;
            float bottom = top;
            if (snapshot.onScreen[BoneLeftFoot]) bottom = fmaxf(bottom, snapshot.screen[BoneLeftFoot].y);
            if (snapshot.onScreen[BoneRightFoot]) bottom = fmaxf(bottom, snapshot.screen[BoneRightFoot].y);
            if (snapshot.onScreen[BoneHips]) bottom = fmaxf(bottom, snapshot.screen[BoneHips].y);

            float height = bottom - top;
            if (height < 4.0f && snapshot.onScreen[BoneHips]) {
                height = fabsf(snapshot.screen[BoneHips].y - top) * 1.9f;
                bottom = top + height;
            }
            if (height >= 4.0f) {
                snapshot.boxValid = true;
                snapshot.boxTop = {snapshot.screen[BoneHead].x, top};
                snapshot.boxBottom = {snapshot.screen[BoneHead].x, bottom};
            }
        }

        snapshot.alive = true;
        players_[out++] = snapshot;
    }
    snapshotCount_ = out;
}

void Game::updateAim() {
    if (!gSettings.aimEnabled) return;
    if (!aimInstance_ || !gApplyAim || !gWorldToScreen) return;
    if (!isAlive(aimInstance_)) {
        aimInstance_ = nullptr;
        return;
    }
    if (screenWidth_ <= 0.0f || screenHeight_ <= 0.0f) return;

    const Vec2 center = {screenWidth_ * 0.5f, screenHeight_ * 0.5f};
    const float fov = gSettings.aimFov;

    int best = -1;
    float bestDistance = fov;
    for (int i = 0; i < snapshotCount_; ++i) {
        const PlayerSnapshot& candidate = players_[i];
        if (!candidate.alive) continue;
        if (candidate.distance < 2.0f) continue;  // local player, camera sits inside the head
        if (!candidate.onScreen[BoneHead]) continue;
        if (gSettings.aimVisibleOnly && !candidate.boxValid) continue;

        float dx = candidate.screen[BoneHead].x - center.x;
        float dy = candidate.screen[BoneHead].y - center.y;
        float distance = sqrtf(dx * dx + dy * dy);
        if (distance < bestDistance) {
            bestDistance = distance;
            best = i;
        }
    }
    if (best < 0) return;

    const PlayerSnapshot& target = players_[best];
    Vec2 delta = {
        (target.screen[BoneHead].x - center.x) * gSettings.aimStrength,
        (target.screen[BoneHead].y - center.y) * gSettings.aimStrength,
    };

    Vec2* previous = reinterpret_cast<Vec2*>(
        reinterpret_cast<uint8_t*>(aimInstance_) + OFF_AimingArea_PreviousPosition);
    Vec2 saved = *previous;

    Vec2 synthetic = {saved.x + delta.x, saved.y + delta.y};
    gApplyAim(aimInstance_, synthetic);

    // The game treats the stored value as the finger position for the next drag event.
    // Restoring it keeps a later real drag from snapping by the amount we injected.
    *previous = saved;
}

}  // namespace bench

// ---- hook bodies: plain C linkage, exact ARM64 signatures ----
extern "C" void benchCharacterCtor(void* self, void* methodInfo) {
    static bool logged = false;
    if (!logged) {
        logged = true;
        bench::trace("hook: first CharacterBindings..ctor %p", self);
    }
    bench::gOriginalCtor(self, methodInfo);
    bench::Game::shared().addBinding(self);
}

extern "C" void benchAimDelta(void* self, bench::Vec2 delta) {
    static bool logged = false;
    if (!logged) {
        logged = true;
        bench::trace("hook: first AimingAreaComponent.hjms %p", self);
    }
    bench::Game::shared().noteAimInstance(self);
    bench::gOriginalAim(self, delta);
}
