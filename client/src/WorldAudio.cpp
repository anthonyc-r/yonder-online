#include "WorldAudio.h"
#include "Emotes.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

namespace yonder {
namespace {
constexpr float Pi = 3.14159265358979323846f;
float unit(float value) { return std::isfinite(value) ? std::clamp(value, 0.f, 1.f) : 0.f; }
float panValue(float value) { return std::isfinite(value) ? std::clamp(value, -1.f, 1.f) : 0.f; }
float limit(float value) {
    const float magnitude = std::abs(value);
    return magnitude <= .8f ? value : std::copysign(.8f + .2f * std::tanh((magnitude - .8f) * 5.f), value);
}
struct DeviceLock {
    SDL_AudioDeviceID device;
    explicit DeviceLock(SDL_AudioDeviceID id) : device(id) { if (device) SDL_LockAudioDevice(device); }
    ~DeviceLock() { if (device) SDL_UnlockAudioDevice(device); }
};
}

WorldAudio::~WorldAudio() { close(); }

bool WorldAudio::init(const std::string& assetDirectory) {
    close();
    error_.clear();
    if (!(SDL_WasInit(SDL_INIT_AUDIO) & SDL_INIT_AUDIO)) {
        if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) {
            error_ = SDL_GetError();
            return false;
        }
        ownsSubsystem_ = true;
    }
    SDL_AudioSpec desired{}, obtained{};
    desired.freq = 48000;
    desired.format = AUDIO_F32SYS;
    desired.channels = 2;
    desired.samples = 512;
    desired.callback = callback;
    desired.userdata = this;
    device_ = SDL_OpenAudioDevice(nullptr, 0, &desired, &obtained, SDL_AUDIO_ALLOW_FREQUENCY_CHANGE);
    if (!device_) {
        error_ = SDL_GetError();
        if (ownsSubsystem_) SDL_QuitSubSystem(SDL_INIT_AUDIO);
        ownsSubsystem_ = false;
        return false;
    }
    sampleRate_ = obtained.freq;
    loadSamples(assetDirectory);
    initializeMix();
    ready_ = true;
    SDL_PauseAudioDevice(device_, 0);
    return true;
}

bool WorldAudio::initOffline(const std::string& assetDirectory, int sampleRate) {
    close();
    error_.clear();
    sampleRate_ = std::clamp(sampleRate, 8000, 192000);
    loadSamples(assetDirectory);
    initializeMix();
    ready_ = true;
    return stats_.loadedSamples != 0;
}

void WorldAudio::close() {
    if (device_) {
        SDL_PauseAudioDevice(device_, 1);
        SDL_CloseAudioDevice(device_);
        device_ = 0;
    }
    ready_ = false;
    voices_ = {};
    for (auto& sample : samples_) sample = {};
    stats_ = {};
    resetMovement();
    if (ownsSubsystem_) SDL_QuitSubSystem(SDL_INIT_AUDIO);
    ownsSubsystem_ = false;
}

bool WorldAudio::loadSample(Sound sound, const std::string& path, bool loop) {
    SDL_AudioSpec source{};
    Uint8* buffer = nullptr;
    Uint32 length = 0;
    if (!SDL_LoadWAV(path.c_str(), &source, &buffer, &length)) return false;
    const double sourceBytesPerSecond = double(source.freq) * source.channels * (SDL_AUDIO_BITSIZE(source.format) / 8);
    if (sourceBytesPerSecond <= 0 || length > sourceBytesPerSecond * 60 || length == 0) {
        SDL_FreeWAV(buffer);
        return false;
    }
    SDL_AudioCVT conversion{};
    if (SDL_BuildAudioCVT(&conversion, source.format, source.channels, source.freq,
                          AUDIO_F32SYS, 1, sampleRate_) < 0 ||
        length > uint32_t(std::numeric_limits<int>::max() / std::max(1, conversion.len_mult))) {
        SDL_FreeWAV(buffer);
        return false;
    }
    conversion.len = int(length);
    conversion.buf = static_cast<Uint8*>(SDL_malloc(size_t(length) * std::max(1, conversion.len_mult)));
    if (!conversion.buf) { SDL_FreeWAV(buffer); return false; }
    std::memcpy(conversion.buf, buffer, length);
    SDL_FreeWAV(buffer);
    const bool converted = SDL_ConvertAudio(&conversion) == 0;
    if (converted) {
        auto& sample = samples_[static_cast<size_t>(sound)];
        const auto* data = reinterpret_cast<const float*>(conversion.buf);
        const size_t count = size_t(conversion.len_cvt) / sizeof(float);
        sample.data.assign(data, data + count);
        float peak = 0;
        for (float& value : sample.data) {
            value = std::isfinite(value) ? std::clamp(value, -1.f, 1.f) : 0.f;
            peak = std::max(peak, std::abs(value));
        }
        if (count < 32 || peak < .00001f) sample.data.clear();
        if (loop && !sample.data.empty()) {
            // Blend the wrap to prevent clicks even if a replacement recording has a hard boundary.
            const size_t seam = std::min(size_t(sampleRate_ / 50), count / 8);
            for (size_t i = 0; i < seam; ++i) {
                const float blend = float(i) / float(std::max(size_t(1), seam - 1));
                sample.data[count - seam + i] = sample.data[count - seam + i] * (1 - blend) + sample.data[i] * blend;
            }
            sample.loopStart = seam;
        }
    }
    SDL_free(conversion.buf);
    return !samples_[static_cast<size_t>(sound)].data.empty();
}

void WorldAudio::loadSamples(const std::string& assetDirectory) {
    static constexpr const char* names[] = {
        "ambience_fire.wav", "ambience_insects.wav", "ambience_grass.wav", "ambience_rain.wav",
        "ambience_snow.wav", "ambience_water.wav", "ambience_birds.wav", "step_grass.wav",
        "step_stone.wav", "step_wood.wav", "step_snow.wav", "step_water.wav", "thunder.wav", "skill_level_up.wav",
        "action_mine_1.wav", "action_mine_2.wav", "action_mine_3.wav",
        "action_chop_1.wav", "action_chop_2.wav", "action_chop_3.wav",
        "action_dig_1.wav", "action_dig_2.wav", "action_dig_3.wav",
        "action_forage_1.wav", "action_forage_2.wav", "action_forage_3.wav",
        "ambience_underwater.wav", "dive_enter.wav", "dive_surface.wav",
        "swim_stroke_1.wav", "swim_stroke_2.wav", "swim_stroke_3.wav",
        "action_underwater_1.wav", "action_underwater_2.wav",
        "emote_smile.wav", "emote_laugh.wav", "emote_wave.wav", "emote_cheer.wav",
        "emote_clap.wav", "emote_bow.wav", "emote_shrug.wav", "emote_sigh.wav",
        "emote_gasp.wav", "emote_cry.wav", "emote_grumble.wav", "emote_yawn.wav",
        "emote_cough.wav", "emote_burp.wav", "emote_fart.wav", "emote_whack.wav"
    };
    static_assert(std::size(names) == static_cast<size_t>(Sound::Alarm));
    const std::string base = assetDirectory + "/audio/";
    for (size_t i = 0; i < static_cast<size_t>(Sound::Alarm); ++i)
        if (loadSample(static_cast<Sound>(i), base + names[i], i < static_cast<size_t>(Sound::StepGrass) || i == static_cast<size_t>(Sound::Underwater)))
            ++stats_.loadedSamples;
    if (stats_.loadedSamples != static_cast<size_t>(Sound::Alarm))
        error_ = "Loaded " + std::to_string(stats_.loadedSamples) + " of " +
            std::to_string(static_cast<size_t>(Sound::Alarm)) + " sound recordings from " + base;
    auto& alarm = samples_[static_cast<size_t>(Sound::Alarm)].data;
    alarm.resize(size_t(sampleRate_));
    for (size_t i = 0; i < alarm.size(); ++i) {
        const double t = double(i) / sampleRate_;
        for (const double strike : {0., .10, .23, .39, .60}) if (t >= strike) {
            const double age = t - strike;
            alarm[i] += float(.11 * std::exp(-age * 13) * (std::sin(age * 6900) + .5 * std::sin(age * 10331)));
        }
    }
}

void WorldAudio::initializeMix() {
    master_ = ambience_ = effects_ = 0;
    masterTarget_ = .75f;
    ambienceTarget_ = .8f;
    effectsTarget_ = .85f;
    suspended_ = storm_ = false;
    nextThunder_ = 0;
    randomState_ = 0x97b12765u;
    stepNumber_ = 0;
    lastAction_ = 0;
    lastActionElapsed_ = nextActionSound_ = 0;
    haveSkillLevelUp_ = false;
    lastSkillLevelUp_ = {};
    busSmooth_ = 1.f - std::exp(-1.f / (.025f * sampleRate_));
    loopSmooth_ = 1.f - std::exp(-1.f / (.45f * sampleRate_));
    shotSmooth_ = 1.f - std::exp(-1.f / (.003f * sampleRate_));
    for (size_t i = 0; i + 1 < AmbientCount; ++i) startLoop(i, static_cast<Sound>(i + 1));
    startLoop(AmbientCount - 1, Sound::Underwater);
}

float WorldAudio::random() {
    randomState_ ^= randomState_ << 13;
    randomState_ ^= randomState_ >> 17;
    randomState_ ^= randomState_ << 5;
    return float(randomState_ >> 8) / 16777216.f;
}

void WorldAudio::startLoop(size_t slot, Sound sound, uint64_t source) {
    const auto& sample = samples_[static_cast<size_t>(sound)];
    auto& voice = voices_[slot];
    voice = {};
    if (sample.data.empty()) return;
    voice.active = voice.loop = true;
    voice.sound = sound;
    voice.source = source;
    voice.cursor = sample.loopStart + random() * double(sample.data.size() - sample.loopStart - 1);
}

bool WorldAudio::oneShot(Sound sound, Bus bus, float gain, float pan, float speed) {
    if (samples_[static_cast<size_t>(sound)].data.empty() || gain <= 0) return false;
    for (size_t i = FirstShot; i < VoiceCount; ++i) {
        auto& voice = voices_[i];
        if (voice.active) continue;
        voice = {};
        voice.active = true;
        voice.sound = sound;
        voice.bus = bus;
        voice.target = gain;
        voice.targetPan = panValue(pan);
        voice.left = std::cos((voice.targetPan + 1.f) * (Pi * .25f));
        voice.right = std::sin((voice.targetPan + 1.f) * (Pi * .25f));
        voice.speed = std::clamp(speed, .5f, 2.f);
        return true;
    }
    return false;
}

void WorldAudio::resetMovement() {
    havePosition_ = previousFootsteps_ = false;
    previousSwimming_ = previousUnderwater_ = haveWaterState_ = false;
    travelled_ = swimTravelled_ = waterTransitionCooldown_ = 0;
}

void WorldAudio::setSettings(const AudioSettings& settings, bool focused) {
    if (!ready_) return;
    const bool pause = settings.muteUnfocused && !focused;
    const bool pauseChanged = pause != suspended_;
    {
        DeviceLock lock(device_);
        masterTarget_ = settings.muted ? 0 : unit(settings.master);
        ambienceTarget_ = unit(settings.ambience);
        effectsTarget_ = unit(settings.effects);
        if (pauseChanged) {
            master_ = 0;
            for (size_t i = FirstShot; i < VoiceCount; ++i) voices_[i].active = false;
        }
        suspended_ = pause;
    }
    if (device_ && pauseChanged) SDL_PauseAudioDevice(device_, pause ? 1 : 0);
}

void WorldAudio::update(const WorldAudioFrame& frame, float dt, const AudioSettings& settings, bool focused) {
    if (!ready_) return;
    setSettings(settings, focused);
    {
        DeviceLock lock(device_);
        const bool pause = suspended_;
        const bool valid = frame.active && std::isfinite(frame.x) && std::isfinite(frame.y) && std::isfinite(frame.z);
        const bool active = valid && !pause;
        if (!valid) for (size_t i = FirstShot; i < VoiceCount; ++i) voices_[i].target = 0;
        // Submersion softly removes the open-air layers while the underwater bed
        // becomes stronger with depth. The mixer keeps a fixed voice budget.
        const float depth = std::isfinite(frame.waterDepth) ? std::max(0.f, frame.waterDepth) : 0.f;
        const float openAir = frame.underwater ? .07f / (1.f + depth * .15f) : 1.f;
        const float levels[AmbientCount] = {
            unit(frame.insects) * .20f, unit(frame.grass) * .23f, unit(frame.rain) * .50f,
            std::max(unit(frame.snow) * .40f, unit(frame.wind) * .23f), unit(frame.water) * .38f, unit(frame.birds) * .22f,
            frame.underwater ? .48f + .20f * std::min(1.f, depth / 12.f) : 0.f
        };
        for (size_t i = 0; i < AmbientCount; ++i) voices_[i].target = active ? levels[i] * (i + 1 < AmbientCount ? openAir : 1.f) : 0;
        voices_[0].targetPan = -.16f;
        voices_[1].targetPan = .08f;
        voices_[4].targetPan = panValue(frame.waterPan);
        voices_[5].targetPan = .24f;

        std::array<bool, FireCount> matched{}, reserved{};
        for (size_t i = AmbientCount; i < FirstShot; ++i) voices_[i].target = 0;
        if (active) for (size_t j = AmbientCount; j < FirstShot; ++j) {
            if (!voices_[j].active) continue;
            for (size_t i = 0; i < std::min(frame.fireCount, frame.fires.size()); ++i)
                if (voices_[j].source == frame.fires[i].id) reserved[j - AmbientCount] = true;
        }
        if (active) for (size_t i = 0; i < std::min(frame.fireCount, frame.fires.size()); ++i) {
            const auto& fire = frame.fires[i];
            if (!std::isfinite(fire.x) || !std::isfinite(fire.y) || !std::isfinite(fire.z)) continue;
            const float dx = fire.x - frame.x, dy = fire.y - frame.y, dz = fire.z - frame.z;
            const float distance = std::sqrt(dx * dx + dy * dy + dz * dz);
            if (!std::isfinite(distance) || distance >= 28.f || unit(fire.gain) == 0) continue;
            size_t slot = FirstShot;
            for (size_t j = AmbientCount; j < FirstShot; ++j)
                if (!matched[j - AmbientCount] && voices_[j].active && voices_[j].source == fire.id) { slot = j; break; }
            if (slot == FirstShot) {
                for (size_t j = AmbientCount; j < FirstShot; ++j)
                    if (!matched[j - AmbientCount] && !reserved[j - AmbientCount] &&
                        (slot == FirstShot || voices_[j].gain < voices_[slot].gain)) slot = j;
                if (slot == FirstShot) continue;
                startLoop(slot, Sound::Fire, fire.id);
                voices_[slot].speed = .96 + random() * .08;
            }
            matched[slot - AmbientCount] = true;
            auto& voice = voices_[slot];
            voice.target = openAir * .52f * unit(fire.gain) * std::pow(1 - distance / 28.f, 2.f) / (1 + distance * distance / 36.f);
            const float yaw = std::isfinite(frame.yaw) ? frame.yaw : 0;
            voice.targetPan = panValue((dx * std::cos(yaw) + dz * std::sin(yaw)) / std::max(2.f, distance));
        }

        const bool validDt = std::isfinite(dt) && dt > 0 && dt <= .25f;
        Sound actionSound = Sound::Count;
        float actionCadence = 1.15f, actionGain = .42f;
        size_t actionVariations = 3;
        switch (frame.action) {
        case 2100: actionSound = Sound::Gather1; actionCadence = 1.5f; actionGain = .28f; actionVariations = 2; break;
        case 4: actionSound = Sound::Forage1; actionCadence = 1.6f; actionGain = .28f; break;
        case 8: actionSound = Sound::Mine1; actionCadence = .85f; actionGain = .3f; break;
        case 9: case 12: case 708: actionSound = Sound::Dig1; actionCadence = 1.4f; break;
        case 13: actionSound = Sound::Chop1; break;
        case 700: case 701: case 702: case 703: case 704: case 717:
        case 710: case 711: case 712: case 713: case 714: case 715: case 716:
            actionSound = Sound::Mine1; break;
        default: break;
        }
        const bool working = active && actionSound != Sound::Count &&
            std::isfinite(frame.actionElapsed) && frame.actionElapsed >= 0;
        if (working) {
            if (frame.action != lastAction_ || frame.actionElapsed < lastActionElapsed_)
                nextActionSound_ = frame.actionElapsed;
            if (validDt && frame.actionElapsed >= nextActionSound_) {
                // Advance even while muted, and emit at most one strike after a stall.
                nextActionSound_ = frame.actionElapsed + actionCadence;
                const auto variation = static_cast<Sound>(size_t(actionSound) + std::min(actionVariations - 1, size_t(random() * actionVariations)));
                if (masterTarget_ > 0 && effectsTarget_ > 0 &&
                    oneShot(variation, Bus::Effects, actionGain, 0, .95f + .10f * random()))
                    ++stats_.actionSoundsPlayed;
            }
        } else {
            for (size_t i = FirstShot; i < VoiceCount; ++i)
                if ((voices_[i].sound >= Sound::Mine1 && voices_[i].sound <= Sound::Forage3) ||
                    (voices_[i].sound >= Sound::Gather1 && voices_[i].sound <= Sound::Gather2))
                    voices_[i].target = 0;
        }
        lastAction_ = working ? frame.action : 0;
        lastActionElapsed_ = working ? frame.actionElapsed : 0;
        const bool stepping = active && focused && frame.footsteps && !frame.swimming && validDt;
        if (stepping && havePosition_ && previousFootsteps_) {
            const float dx = frame.x - lastX_, dz = frame.z - lastZ_;
            const float distance = std::sqrt(dx * dx + dz * dz);
            const float heightChange = std::abs(frame.y - lastY_);
            if (distance <= std::max(1.5f, 11.f * dt) && heightChange <= std::max(1.5f, 8.f * dt)) {
                if (distance > .002f) travelled_ += distance;
                const float stride = frame.surface == SoundSurface::Water ? .90f : 1.15f;
                if (travelled_ >= stride) {
                    travelled_ = std::fmod(travelled_, stride);
                    Sound sound = Sound::StepGrass;
                    switch (frame.surface) {
                    case SoundSurface::Stone: sound = Sound::StepStone; break;
                    case SoundSurface::Wood: sound = Sound::StepWood; break;
                    case SoundSurface::Snow: sound = Sound::StepSnow; break;
                    case SoundSurface::Water: sound = Sound::StepWater; break;
                    default: break;
                    }
                    if (masterTarget_ > 0 && effectsTarget_ > 0 &&
                        oneShot(sound, Bus::Effects, .22f + .035f * random(), (++stepNumber_ % 2 ? -.12f : .12f), .92f + .16f * random()))
                        ++stats_.footstepsPlayed;
                }
            } else travelled_ = 0;
        } else travelled_ = 0;
        const bool swimming = active && focused && frame.swimming && validDt;
        const float dx = frame.x - lastX_, dy = frame.y - lastY_, dz = frame.z - lastZ_;
        const float swimDistance = std::sqrt(dx * dx + dy * dy + dz * dz);
        const bool continuousMovement = havePosition_ && std::isfinite(swimDistance) &&
            swimDistance <= std::max(1.5f, 11.f * dt);
        if (validDt) waterTransitionCooldown_ = std::max(0.f, waterTransitionCooldown_ - dt);
        if (active && focused && validDt) {
            if (haveWaterState_ && continuousMovement && frame.underwater != previousUnderwater_ && waterTransitionCooldown_ <= 0) {
                waterTransitionCooldown_ = 1.2f;
                if (masterTarget_ > 0 && effectsTarget_ > 0 &&
                    oneShot(frame.underwater ? Sound::DiveEnter : Sound::DiveSurface, Bus::Effects, .36f)) {
                    if (frame.underwater) ++stats_.diveEntriesPlayed;
                    else ++stats_.surfacingsPlayed;
                }
            }
            // Remember muted transitions too; restoring volume never replays a splash.
            previousUnderwater_ = frame.underwater;
            haveWaterState_ = true;
        } else haveWaterState_ = false;
        if (swimming && previousSwimming_ && continuousMovement) {
            if (swimDistance > .002f) swimTravelled_ += swimDistance;
            if (swimTravelled_ >= 1.35f) {
                swimTravelled_ = std::fmod(swimTravelled_, 1.35f);
                const auto stroke = static_cast<Sound>(size_t(Sound::Swim1) + std::min(size_t(2), size_t(random() * 3)));
                if (masterTarget_ > 0 && effectsTarget_ > 0 &&
                    oneShot(stroke, Bus::Effects, frame.underwater ? .30f : .23f,
                            (++stepNumber_ % 2 ? -.12f : .12f), .91f + .18f * random()))
                    ++stats_.swimStrokesPlayed;
            }
        } else swimTravelled_ = 0;
        previousSwimming_ = swimming;
        lastX_ = frame.x; lastY_ = frame.y; lastZ_ = frame.z;
        havePosition_ = valid && focused;
        previousFootsteps_ = stepping;

        const float thunder = active ? unit(frame.thunder) * openAir : 0;
        if (thunder > .15f && validDt) {
            if (!storm_) nextThunder_ = 2.f + random() * 4.f;
            nextThunder_ -= dt;
            if (nextThunder_ <= 0) {
                if (masterTarget_ > 0 && ambienceTarget_ > 0 &&
                    oneShot(Sound::Thunder, Bus::Ambience, .44f * thunder, random() * 1.4f - .7f, .91f + random() * .14f))
                    ++stats_.thunderPlayed;
                nextThunder_ = 12.f + random() * 18.f;
            }
            storm_ = true;
        } else storm_ = false;
    }
}

void WorldAudio::playAlarm() {
    if (!ready_) return;
    DeviceLock lock(device_);
    if (suspended_ || masterTarget_ <= 0 || effectsTarget_ <= 0) return;
    for (size_t i = FirstShot; i < VoiceCount; ++i)
        if (voices_[i].active && voices_[i].sound == Sound::Alarm) return;
    if (oneShot(Sound::Alarm, Bus::Effects, .8f)) ++stats_.alarmsPlayed;
}

void WorldAudio::playSkillLevelUp(std::chrono::steady_clock::time_point now) {
    if (!ready_) return;
    DeviceLock lock(device_);
    if (suspended_ || masterTarget_ <= 0 || effectsTarget_ <= 0) return;
    if (haveSkillLevelUp_ && now - lastSkillLevelUp_ < std::chrono::seconds(30)) return;
    if (oneShot(Sound::SkillLevelUp, Bus::Effects, .45f)) {
        lastSkillLevelUp_ = now;
        haveSkillLevelUp_ = true;
        ++stats_.skillLevelUpsPlayed;
    }
}

void WorldAudio::playEmote(uint8_t emote, float x, float y, float z, const WorldAudioFrame& listener) {
    if (!ready_ || !listener.active || emote < 1 || emote > kEmoteCount ||
        !std::isfinite(x) || !std::isfinite(y) || !std::isfinite(z) ||
        !std::isfinite(listener.x) || !std::isfinite(listener.y) ||
        !std::isfinite(listener.z) || !std::isfinite(listener.yaw)) return;
    const float dx = x - listener.x, dz = z - listener.z;
    const float distance = std::hypot(dx, dz);
    // Match the server's horizontal audience radius, with audible edge falloff.
    if (!std::isfinite(distance) || distance > 12.f) return;
    const float gain = .65f * (.12f + .88f * std::pow(1.f - distance / 12.f, 2.f));
    const float pan = panValue((dx * std::cos(listener.yaw) + dz * std::sin(listener.yaw)) /
        std::max(2.f, distance));
    DeviceLock lock(device_);
    if (suspended_ || masterTarget_ <= 0 || effectsTarget_ <= 0) return;
    const auto sound = static_cast<Sound>(size_t(Sound::EmoteSmile) + emote - 1);
    if (oneShot(sound, Bus::Effects, gain, pan)) ++stats_.emotesPlayed;
}

void WorldAudio::stopEmotes() {
    DeviceLock lock(device_);
    for (size_t i = FirstShot; i < VoiceCount; ++i)
        if (voices_[i].sound >= Sound::EmoteSmile && voices_[i].sound <= Sound::EmoteWhack)
            voices_[i].active = false;
}

WorldAudioStats WorldAudio::stats() const {
    DeviceLock lock(device_);
    auto result = stats_;
    for (const auto& voice : voices_) if (voice.active && (voice.gain > .00001f || voice.target > 0)) ++result.activeVoices;
    return result;
}

void WorldAudio::callback(void* userdata, Uint8* stream, int bytes) {
    auto& audio = *static_cast<WorldAudio*>(userdata);
    std::memset(stream, 0, size_t(bytes));
    audio.renderUnlocked(reinterpret_cast<float*>(stream), size_t(bytes) / (2 * sizeof(float)));
}

void WorldAudio::render(float* output, size_t frames) {
    if (!output) return;
    DeviceLock lock(device_);
    renderUnlocked(output, frames);
}

void WorldAudio::renderUnlocked(float* output, size_t frames) {
    std::fill(output, output + frames * 2, 0.f);
    if (!ready_ || suspended_) return;
    for (auto& voice : voices_) if (voice.active) {
        const float angle = (voice.targetPan + 1.f) * (Pi * .25f);
        voice.targetLeft = std::cos(angle);
        voice.targetRight = std::sin(angle);
    }
    for (size_t frame = 0; frame < frames; ++frame) {
        master_ += (masterTarget_ - master_) * busSmooth_;
        ambience_ += (ambienceTarget_ - ambience_) * busSmooth_;
        effects_ += (effectsTarget_ - effects_) * busSmooth_;
        float left = 0, right = 0;
        for (auto& voice : voices_) {
            if (!voice.active) continue;
            const auto& sample = samples_[static_cast<size_t>(voice.sound)];
            const size_t count = sample.data.size();
            if (count < 2) { voice.active = false; continue; }
            if (voice.cursor >= double(count - 1)) {
                if (!voice.loop) { voice.active = false; continue; }
                voice.cursor = sample.loopStart + std::fmod(voice.cursor - sample.loopStart, double(count - 1 - sample.loopStart));
            }
            const size_t index = size_t(voice.cursor);
            const float fraction = float(voice.cursor - double(index));
            float value = sample.data[index] + fraction * (sample.data[index + 1] - sample.data[index]);
            voice.gain += (voice.target - voice.gain) * (voice.loop ? loopSmooth_ : shotSmooth_);
            voice.left += (voice.targetLeft - voice.left) * busSmooth_;
            voice.right += (voice.targetRight - voice.right) * busSmooth_;
            if (!voice.loop) value *= std::min(1.f, float((count - 1 - voice.cursor) / (sampleRate_ * .015)));
            const float gain = voice.gain * (voice.bus == Bus::Ambience ? ambience_ : effects_);
            left += value * gain * voice.left;
            right += value * gain * voice.right;
            voice.cursor += voice.speed;
            if ((!voice.loop || voice.sound == Sound::Fire) && voice.target == 0 && voice.gain < .00001f)
                voice.active = false;
        }
        output[frame * 2] = limit(left * master_);
        output[frame * 2 + 1] = limit(right * master_);
    }
}
}
