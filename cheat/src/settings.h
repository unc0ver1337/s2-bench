// bench settings — single source of truth shared by ESP, aim and menu.
#pragma once

namespace bench {

struct Settings {
    bool espEnabled = true;
    bool espBox = true;
    bool espSkeleton = true;
    bool espDistance = true;
    bool aimEnabled = false;
    bool aimVisibleOnly = true;
    float aimFov = 180.0f;       // radius in points around the crosshair
    float aimStrength = 0.35f;   // fraction of the remaining screen delta applied per frame
    float espMaxDistance = 300.0f;
};

inline Settings gSettings;

}  // namespace bench
