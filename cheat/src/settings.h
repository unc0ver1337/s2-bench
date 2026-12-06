// bench settings — single source of truth shared by ESP, aim and menu.
// The same file is written by the injector and read here, so the values picked
// in the injector apply to the first frame after injection.
#pragma once

#import <Foundation/Foundation.h>

#include <stdlib.h>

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

inline NSString* settingsPath() {
    const char* home = getenv("HOME");
    if (!home || !home[0]) return nil;
    return [NSString stringWithFormat:@"%s/Documents/bench.cfg", home];
}

inline void loadSettings() {
    NSString* path = settingsPath();
    if (!path) return;
    NSDictionary* data = [NSDictionary dictionaryWithContentsOfFile:path];
    if (!data) return;

    Settings& s = gSettings;
    if (data[@"esp"]) s.espEnabled = [data[@"esp"] boolValue];
    if (data[@"box"]) s.espBox = [data[@"box"] boolValue];
    if (data[@"skeleton"]) s.espSkeleton = [data[@"skeleton"] boolValue];
    if (data[@"distance"]) s.espDistance = [data[@"distance"] boolValue];
    if (data[@"aim"]) s.aimEnabled = [data[@"aim"] boolValue];
    if (data[@"visibleOnly"]) s.aimVisibleOnly = [data[@"visibleOnly"] boolValue];
    if (data[@"fov"]) s.aimFov = [data[@"fov"] floatValue];
    if (data[@"smooth"]) s.aimStrength = [data[@"smooth"] floatValue];
    if (data[@"range"]) s.espMaxDistance = [data[@"range"] floatValue];
}

inline void saveSettings() {
    NSString* path = settingsPath();
    if (!path) return;
    const Settings& s = gSettings;
    NSDictionary* data = @{
        @"esp": @(s.espEnabled),
        @"box": @(s.espBox),
        @"skeleton": @(s.espSkeleton),
        @"distance": @(s.espDistance),
        @"aim": @(s.aimEnabled),
        @"visibleOnly": @(s.aimVisibleOnly),
        @"fov": @(s.aimFov),
        @"smooth": @(s.aimStrength),
        @"range": @(s.espMaxDistance),
    };
    [data writeToFile:path atomically:YES];
}

}  // namespace bench
