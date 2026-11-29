#pragma once

namespace yonder {
struct AudioSettings {
    float master = .75f;
    float ambience = .8f;
    float effects = .85f;
    bool muted = false;
    bool muteUnfocused = true;
};
}
