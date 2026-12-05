#pragma once

#include "runtime.h"
#include "settings.h"

namespace bench {

constexpr int kMaxBones = 19;      // HumanBodyBones index range used here
constexpr int kMaxPlayers = 96;

// One live character, refreshed every display frame.
struct PlayerSnapshot {
    void* bindings = nullptr;
    bool alive = false;
    float distance = 0.0f;
    Vec3 world[kMaxBones] = {};
    bool hasBone[kMaxBones] = {};
    bool onScreen[kMaxBones] = {};
    Vec2 screen[kMaxBones] = {};
    bool boxValid = false;
    Vec2 boxTop = {};
    Vec2 boxBottom = {};
};

class Game {
public:
    static Game& shared();

    // Installs the two il2cpp hooks and resolves entry points. Safe to call at +load.
    bool installHooks();

    // Rebuilds the snapshot list from the registry. Main thread only.
    void refresh();

    // Runs the aimbot for this frame. Call after refresh().
    void updateAim();

    int playerCount() const { return count_; }
    const PlayerSnapshot& player(int index) const { return players_[index]; }
    float screenWidth() const { return screenWidth_; }
    float screenHeight() const { return screenHeight_; }

    void setScreenSize(float width, float height) {
        screenWidth_ = width;
        screenHeight_ = height;
    }

    // Hook bodies live outside the class but write here.
    void addBinding(void* bindings);
    void noteAimInstance(void* instance);

private:
    bool resolveBones(PlayerSnapshot& snapshot, int slot);
    void* cameraForFrame();

    void* bindings_[kMaxPlayers] = {};
    int count_ = 0;

    PlayerSnapshot players_[kMaxPlayers];
    int snapshotCount_ = 0;

    void* boneCache_[kMaxPlayers][kMaxBones] = {};

    void* aimInstance_ = nullptr;

    float screenWidth_ = 0.0f;
    float screenHeight_ = 0.0f;
};

}  // namespace bench
