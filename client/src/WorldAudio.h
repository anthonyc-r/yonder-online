#pragma once
#include "WorldAudioFrame.h"
#include "WorldAudioSettings.h"
#include <SDL.h>
#include <array>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace yonder {
struct WorldAudioStats {
    uint64_t footstepsPlayed = 0;
    uint64_t thunderPlayed = 0;
    uint64_t alarmsPlayed = 0;
    uint64_t skillLevelUpsPlayed = 0;
    uint64_t actionSoundsPlayed = 0;
    uint64_t swimStrokesPlayed = 0;
    uint64_t diveEntriesPlayed = 0;
    uint64_t surfacingsPlayed = 0;
    uint64_t emotesPlayed = 0;
    size_t activeVoices = 0;
    size_t loadedSamples = 0;
};

class WorldAudio {
  public:
    WorldAudio() = default;
    ~WorldAudio();
    WorldAudio(const WorldAudio&) = delete;
    WorldAudio& operator=(const WorldAudio&) = delete;

    // assetDirectory is the game's assets directory; sound files live in audio/.
    bool init(const std::string& assetDirectory);
    bool initOffline(const std::string& assetDirectory, int sampleRate = 48000);
    void close();
    void update(const WorldAudioFrame&, float dt, const AudioSettings&, bool focused);
    // Refresh event-time controls without advancing/resetting movement cadence.
    void setSettings(const AudioSettings&, bool focused);
    void playAlarm();
    // Quiet effects cue, with a shared cooldown across skills. Suppressed cues are not queued.
    void playSkillLevelUp(std::chrono::steady_clock::time_point now = std::chrono::steady_clock::now());
    // Source and listener use renderer metres (X/Z horizontal, Y height).
    void playEmote(uint8_t emote, float x, float y, float z, const WorldAudioFrame& listener);
    void stopEmotes();
    bool available() const { return ready_; }
    const std::string& error() const { return error_; }
    WorldAudioStats stats() const;

    // The same mixer used by SDL, for deterministic regression tests and previews.
    void render(float* interleavedStereo, size_t frames);
    int sampleRate() const { return sampleRate_; }

  private:
    enum class Sound : size_t {
        Fire, Insects, Grass, Rain, Snow, Water, Birds,
        StepGrass, StepStone, StepWood, StepSnow, StepWater, Thunder, SkillLevelUp,
        Mine1, Mine2, Mine3, Chop1, Chop2, Chop3, Dig1, Dig2, Dig3, Forage1, Forage2, Forage3,
        Underwater, DiveEnter, DiveSurface, Swim1, Swim2, Swim3, Gather1, Gather2,
        EmoteSmile, EmoteLaugh, EmoteWave, EmoteCheer, EmoteClap, EmoteBow, EmoteShrug, EmoteSigh,
        EmoteGasp, EmoteCry, EmoteGrumble, EmoteYawn, EmoteCough, EmoteBurp, EmoteFart, EmoteWhack,
        Alarm, Count
    };
    enum class Bus { Ambience, Effects };
    struct Sample {
        std::vector<float> data;
        size_t loopStart = 0;
    };
    struct Voice {
        bool active = false, loop = false;
        Sound sound = Sound::Fire;
        Bus bus = Bus::Ambience;
        uint64_t source = 0;
        double cursor = 0, speed = 1;
        float gain = 0, target = 0, targetPan = 0;
        float left = .70710678f, right = .70710678f;
        float targetLeft = .70710678f, targetRight = .70710678f;
    };
    static constexpr size_t AmbientCount = 7;
    static constexpr size_t FireCount = 8;
    static constexpr size_t FirstShot = AmbientCount + FireCount;
    static constexpr size_t VoiceCount = 32;
    static void callback(void*, Uint8*, int);
    void renderUnlocked(float*, size_t);
    void loadSamples(const std::string&);
    bool loadSample(Sound, const std::string&, bool loop);
    void initializeMix();
    void startLoop(size_t slot, Sound, uint64_t source = 0);
    bool oneShot(Sound, Bus, float gain, float pan = 0, float speed = 1);
    float random();
    void resetMovement();

    SDL_AudioDeviceID device_ = 0;
    bool ownsSubsystem_ = false, ready_ = false, suspended_ = false;
    bool havePosition_ = false, previousFootsteps_ = false, storm_ = false;
    bool previousSwimming_ = false, previousUnderwater_ = false, haveWaterState_ = false;
    float swimTravelled_ = 0, waterTransitionCooldown_ = 0;
    int sampleRate_ = 48000;
    float master_ = 0, ambience_ = 0, effects_ = 0;
    float masterTarget_ = .75f, ambienceTarget_ = .8f, effectsTarget_ = .85f;
    float busSmooth_ = 0, loopSmooth_ = 0, shotSmooth_ = 0;
    float lastX_ = 0, lastY_ = 0, lastZ_ = 0, travelled_ = 0, nextThunder_ = 0;
    uint16_t lastAction_ = 0;
    float lastActionElapsed_ = 0, nextActionSound_ = 0;
    uint32_t randomState_ = 0x97b12765u;
    uint64_t stepNumber_ = 0;
    bool haveSkillLevelUp_ = false;
    std::chrono::steady_clock::time_point lastSkillLevelUp_{};
    std::array<Sample, static_cast<size_t>(Sound::Count)> samples_;
    std::array<Voice, VoiceCount> voices_{};
    WorldAudioStats stats_;
    std::string error_;
};
}
