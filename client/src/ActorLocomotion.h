#pragma once
#include <algorithm>
#include <cmath>
#include <cstdint>

namespace yonder {
// Metres travelled during one complete left/right gait cycle. The procedural
// rigs use foot travel / stance fraction; imported clips use measured planted
// foot velocity. Keep these calibrations with changes to the source animation.
inline float actorStrideMetres(uint16_t type) {
    switch (type) {
    case 119: return .07f / .66f; // Rabbit
    case 121: return .34f / .62f; // Deer
    case 146: return .23f / .62f; // Wolf
    case 148: return .34f / .62f; // Bear
    case 150: return .52f / .62f; // Horse
    case 152: return .20f / .62f; // Dog
    case 174: return .60f / .55f; // Guard walk: stance travel / contact fraction
    case 398: return .30f / .62f; // Reindeer
    case 400: return .52f / .62f; // Camel
    case 402: return .18f / .62f; // Tapir
    default: return 1.50f; // Native player: measured planted sole velocity * 1.067 s
    }
}

inline float actorRunStrideMetres(uint16_t type) {
    switch(type) {
    case 119: return .10f / .085f;
    case 121: return .44f / .22f;
    case 146: return .36f / .21f;
    case 148: return .56f / .28f;
    case 150: return .78f / .24f;
    case 152: return .28f / .17f;
    case 398: return .52f / .25f;
    case 400: return .78f / .25f;
    case 402: return .28f / .21f;
    }
    if(type==0)return 3.01f; // Native player: measured planted sole velocity * .667 s.
    if(type==174)return .80f / .30f; // Guard sprint includes a proper aerial phase.
    return 0; // Species without a separate authored run retain their gait.
}

inline float actorRunStartMetresPerSecond(uint16_t type) {
    switch(type) {
    case 119: return .20f;
    case 121: case 398: return 1.0f;
    case 146: return .90f;
    case 148: return 1.1f;
    case 150: return 1.4f;
    case 152: return .70f;
    case 400: return 1.3f;
    case 402: return .60f;
    default: return 2.6f;
    }
}
inline float actorRunFullMetresPerSecond(uint16_t type) {
    switch(type) {
    case 119: return .65f;
    case 121: case 398: return 1.8f;
    case 146: return 1.5f;
    case 148: return 2.0f;
    case 150: return 2.4f;
    case 152: case 402: return 1.2f;
    case 400: return 2.2f;
    default: return 3.8f;
    }
}

struct ActorLocomotion {
    float phase = 0, weight = 0, speed = 0, runWeight = 0;
    double idleSeconds = 0;
    float pendingMetres = 0;
    bool moving = false;

    void reset(uint64_t identity = 0) {
        *this = {};
        // Stagger ambient breathing without giving a new walker a random leg.
        idleSeconds = float((identity * 2654435761ULL) % 10000) * .001f;
    }
    void travel(float metres) {
        if (std::isfinite(metres) && metres >= 0 && std::isfinite(pendingMetres + metres))
            pendingMetres += metres;
    }
    void tick(float dt, float strideMetres, float runStrideMetres = 0,
              float runStartSpeed = 2.6f, float runFullSpeed = 3.8f) {
        if (!std::isfinite(dt) || dt <= 0) return;
        idleSeconds += dt;
        speed = pendingMetres / dt;
        moving = speed > .015f;
        // Preserve the last gait while settling to idle. Changing from a run
        // to a walk after translation stops would move the feet at a fixed phase.
        const bool canRun=std::isfinite(runStrideMetres) && runStrideMetres>.01f &&
            std::isfinite(runStartSpeed) && std::isfinite(runFullSpeed) && runFullSpeed>runStartSpeed;
        const float runTarget = moving && canRun ? std::clamp((speed-runStartSpeed)/(runFullSpeed-runStartSpeed),0.f,1.f) : runWeight;
        const float previousRun = runWeight;
        runWeight += std::clamp(runTarget-runWeight,-dt/.16f,dt/.16f);
        if (moving && std::isfinite(strideMetres) && strideMetres > .01f) {
            double cycles = pendingMetres / double(strideMetres);
            if (canRun) {
                // Integrate reciprocal stride through the linear gait blend,
                // including any time at its target. Using only the final stride
                // changes the footfall phase at 30, 60 and 144 frames per second.
                const double change = runStrideMetres-strideMetres;
                const double startStride = strideMetres + change*previousRun;
                const double endStride = strideMetres + change*runWeight;
                const double rampTime = std::abs(double(runWeight)-previousRun)*.16;
                double reciprocalTime = (dt-rampTime)/endStride;
                if (rampTime>0)
                    reciprocalTime += std::abs(endStride-startStride)<1e-8 ? rampTime/startStride :
                        std::log(endStride/startStride)*rampTime/(endStride-startStride);
                cycles = (pendingMetres/double(dt))*reciprocalTime;
            }
            phase = float(std::fmod(phase + cycles, 1.0));
        }
        pendingMetres = 0;
        // Blend rigid local joint transforms, with a finite settle time. The
        // gait itself stops immediately when translation stops, so fading to
        // idle cannot invent extra footsteps or slide planted feet backwards.
        weight = moving ? std::min(1.f, weight + dt / .12f)
                        : std::max(0.f, weight - dt / .16f);
    }
};
}
