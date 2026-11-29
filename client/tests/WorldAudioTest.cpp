#include "WorldAudio.h"
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <fstream>
#include <iostream>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
using namespace yonder;
void require(bool condition, const char* message) { if (!condition) throw std::runtime_error(message); }
std::vector<float> render(WorldAudio& audio, float seconds) {
    std::vector<float> output(size_t(seconds * audio.sampleRate()) * 2);
    audio.render(output.data(), output.size() / 2);
    for (float value : output) require(std::isfinite(value) && std::abs(value) <= 1, "audio must stay finite and bounded");
    return output;
}
double energy(const std::vector<float>& samples, int channel = -1) {
    double sum = 0;
    for (size_t i = channel < 0 ? 0 : size_t(channel); i < samples.size(); i += channel < 0 ? 1 : 2)
        sum += double(samples[i]) * samples[i];
    return sum / std::max(size_t(1), samples.size() / (channel < 0 ? 1 : 2));
}
WorldAudioFrame fireFrame() {
    WorldAudioFrame frame;
    frame.active = true;
    frame.fireCount = 1;
    frame.fires[0] = {42, 2, 0, 0, 1};
    return frame;
}
void testPanningAndMix(const std::string& assets) {
    WorldAudio audio;
    require(audio.initOffline(assets), "recordings should load offline");
    require(audio.stats().loadedSamples == 50, "all ambience, feedback, action and emote recordings should load");
    AudioSettings settings;
    auto frame = fireFrame();
    audio.update(frame, .02f, settings, true);
    render(audio, 2);
    const auto rightFire = render(audio, .5f);
    require(energy(rightFire, 1) > 1e-6, "nearby fire should be audible");
    require(energy(rightFire, 1) > energy(rightFire, 0) * 20, "fire to the right should pan right");
    frame.yaw = 3.14159265f;
    audio.update(frame, .02f, settings, true);
    render(audio, 2);
    const auto leftFire = render(audio, .5f);
    require(energy(leftFire, 0) > energy(leftFire, 1) * 20, "turning should move the fire to the other ear");
    frame.fires[0].x = 27;
    audio.update(frame, .02f, settings, true);
    render(audio, 4);
    require(energy(render(audio, .5f)) < energy(leftFire) * .001, "distant fires must attenuate");
    frame.fires[0].x = 29;
    audio.update(frame, .02f, settings, true);
    render(audio, 4);
    require(energy(render(audio, .2f)) < 1e-12, "fires beyond hearing range should fade to silence");
    frame = fireFrame();
    frame.fireCount = 2;
    frame.fires[1] = {43, -2, 0, 0, 1};
    audio.update(frame, .02f, settings, true);
    render(audio, 2);
    const auto twoFires = render(audio, .5f);
    require(audio.stats().activeVoices == 2, "separate fires should have independent voices");
    require(energy(twoFires, 0) > 1e-6 && energy(twoFires, 1) > 1e-6, "opposite fires should fill both ears");
    frame = {};
    frame.active = true;
    frame.wind = 1;
    audio.update(frame, .02f, settings, true);
    render(audio, 4);
    require(energy(render(audio, .5f)) > 1e-6, "wind over bare terrain should be audible");
}
void testMovement(const std::string& assets) {
    WorldAudio audio;
    require(audio.initOffline(assets), "movement recordings should load");
    AudioSettings settings;
    WorldAudioFrame frame;
    frame.active = frame.footsteps = true;
    auto tick = [&] { audio.update(frame, 1.f / 60, settings, true); render(audio, 1.f / 60); };
    tick();
    for (int i = 0; i < 100; ++i) tick();
    require(audio.stats().footstepsPlayed == 0, "holding movement against a wall must not make footsteps");
    for (int i = 0; i < 100; ++i) { frame.x += .08f; tick(); }
    const auto walking = audio.stats().footstepsPlayed;
    require(walking == 6, "footsteps should follow travelled distance");
    for (int i = 0; i < 100; ++i) tick();
    require(audio.stats().footstepsPlayed == walking, "stationary player should stop stepping");
    frame.x += 100;
    tick();
    require(audio.stats().footstepsPlayed == walking, "teleport must not emit footsteps");
    frame.x += .1f;
    tick();
    require(audio.stats().footstepsPlayed == walking, "teleport must reset partial stride");
    frame.footsteps = false;
    for (int i = 0; i < 30; ++i) { frame.x += .08f; tick(); }
    require(audio.stats().footstepsPlayed == walking, "riding, resting, or falling gate must prevent steps");
    frame.footsteps = true;
    frame.swimming = true;
    for (int i = 0; i < 30; ++i) { frame.x += .08f; tick(); }
    require(audio.stats().footstepsPlayed == walking, "swimming must not sound like walking");
    frame.swimming = false;
    audio.update(frame, .02f, settings, false);
    frame.x += 50;
    audio.update(frame, .02f, settings, true);
    require(audio.stats().footstepsPlayed == walking, "focus return must reset movement");
    frame.x = std::numeric_limits<float>::quiet_NaN();
    tick();
    frame.x = 0;
    tick();
    require(audio.stats().footstepsPlayed == walking, "invalid position must reset movement");
    for (const auto surface : {SoundSurface::Grass, SoundSurface::Stone, SoundSurface::Wood, SoundSurface::Snow, SoundSurface::Water}) {
        frame.surface = surface;
        const auto before = audio.stats().footstepsPlayed;
        for (int i = 0; i < 20; ++i) { frame.x += .08f; tick(); }
        require(audio.stats().footstepsPlayed > before, "each walking surface should have a working recording");
    }
}
void testSwimming(const std::string& assets) {
    WorldAudio audio;
    require(audio.initOffline(assets), "swimming recordings should load");
    AudioSettings settings;
    WorldAudioFrame frame;
    frame.active = frame.swimming = true;
    auto tick = [&] { audio.update(frame, .02f, settings, true); render(audio, .02f); };
    tick();
    frame.underwater = true; frame.waterDepth = .2f; frame.y = -.45f;
    tick();
    require(audio.stats().diveEntriesPlayed == 1, "submerging must play one dive entry");
    frame.underwater = false; tick(); frame.underwater = true; tick();
    require(audio.stats().diveEntriesPlayed == 1 && audio.stats().surfacingsPlayed == 0,
            "surface boundary jitter must not chatter");
    for (int n = 0; n < 80; ++n) tick();
    require(audio.stats().swimStrokesPlayed == 0, "stationary diving must not emit strokes");
    require(energy(render(audio, 1)) > 1e-6, "underwater ambience must remain audible while still");
    for (int n = 0; n < 100; ++n) { frame.y -= .04f; frame.waterDepth += .04f; tick(); }
    require(audio.stats().swimStrokesPlayed == 3, "vertical swimming must sound according to distance");
    require(audio.stats().footstepsPlayed == 0, "diving must never emit walking footsteps");
    frame.y -= 100; tick();
    require(audio.stats().swimStrokesPlayed == 3, "teleporting underwater must not emit strokes");
    frame.underwater = false; frame.waterDepth = 0; tick();
    require(audio.stats().surfacingsPlayed == 1, "coming up for air must play one surface cue");
    for (int n = 0; n < 80; ++n) tick();
    settings.muted = true; frame.underwater = true; frame.waterDepth = 2; tick();
    settings.muted = false; tick();
    require(audio.stats().diveEntriesPlayed == 1, "muted submersion must not replay when unmuted");
    for (int n = 0; n < 80; ++n) tick();
    frame.active = false; tick();
    frame.underwater = false; frame.waterDepth = 0; frame.active = true; tick();
    require(audio.stats().surfacingsPlayed == 1, "reconnecting above water must not emit a surface cue");
}
void testActions(const std::string& assets) {
    WorldAudio audio;
    require(audio.initOffline(assets), "action recordings should load");
    AudioSettings settings;
    settings.ambience = 0;
    WorldAudioFrame frame;
    frame.active = true;
    for (const uint16_t action : {4, 8, 9, 12, 13, 700, 701, 702, 703, 704, 708, 710, 716, 717, 2100}) {
        const auto before = audio.stats().actionSoundsPlayed;
        frame.action = action; frame.actionElapsed = 0;
        audio.update(frame, .02f, settings, true);
        require(audio.stats().actionSoundsPlayed == before + 1, "physical actions should sound when they start");
        require(energy(render(audio, 1)) > 1e-8, "each action family should have an audible recording");
        frame.actionElapsed = .02f;
        audio.update(frame, .02f, settings, true);
        require(audio.stats().actionSoundsPlayed == before + 1, "frames between strokes must stay quiet");
        frame.actionElapsed = 2;
        audio.update(frame, .02f, settings, true);
        require(audio.stats().actionSoundsPlayed == before + 2, "long actions should repeat their physical cue");
        frame.actionElapsed = 0;
        audio.update(frame, .02f, settings, true);
        require(audio.stats().actionSoundsPlayed == before + 3, "a repeated queued action should restart its cue");
        frame.action = 0;
        audio.update(frame, .02f, settings, true);
        render(audio, .15f);
        require(energy(render(audio, .1f)) == 0, "cancelled actions must stop their cue");
    }
    frame.action = 13; frame.actionElapsed = 0;
    const auto before = audio.stats().actionSoundsPlayed;
    settings.muted = true;
    audio.update(frame, .02f, settings, true);
    frame.actionElapsed = 5;
    audio.update(frame, .02f, settings, true);
    settings.muted = false;
    audio.update(frame, .02f, settings, true);
    require(audio.stats().actionSoundsPlayed == before, "unmuting must not play a backlog of strikes");
    settings.effects = 0; frame.actionElapsed = 10;
    audio.update(frame, .02f, settings, true);
    require(audio.stats().actionSoundsPlayed == before, "action sounds must respect effects volume");
    settings.effects = .85f; frame.actionElapsed = 15;
    audio.update(frame, .02f, settings, false);
    require(audio.stats().actionSoundsPlayed == before, "unfocused actions must respect background mute");
    frame.active = false;
    audio.update(frame, .02f, settings, true);
    require(audio.stats().actionSoundsPlayed == before, "disconnected worlds must not play action cues");
    frame.active = true; frame.action = 1;
    audio.update(frame, .02f, settings, true);
    require(audio.stats().actionSoundsPlayed == before, "unrelated actions must not play arbitrary impact sounds");
}
void testControlsAndThunder(const std::string& assets) {
    WorldAudio audio;
    require(audio.initOffline(assets), "controls recordings should load");
    AudioSettings settings;
    auto frame = fireFrame();
    audio.update(frame, .02f, settings, true);
    render(audio, 2);
    settings.muted = true;
    audio.update(frame, .02f, settings, true);
    render(audio, 1);
    require(energy(render(audio, .1f)) < 1e-12, "mute should silence all audio");
    audio.playAlarm();
    require(audio.stats().alarmsPlayed == 0, "muted alarms should not queue for later");
    settings.muted = false;
    settings.ambience = 0;
    audio.update(frame, .02f, settings, true);
    render(audio, 1);
    require(energy(render(audio, .1f)) < 1e-12, "ambience slider should silence the fire");
    audio.playAlarm();
    require(energy(render(audio, .5f)) > 1e-6, "effects should remain audible with ambience off");
    render(audio, 1);
    settings.ambience = .8f;
    settings.effects = 0;
    audio.update(frame, .02f, settings, true);
    audio.playAlarm();
    require(audio.stats().alarmsPlayed == 1, "effects slider should suppress alarm playback");
    require(energy(render(audio, 1)) > 1e-6, "ambience should remain audible with effects off");
    audio.update(frame, .02f, settings, false);
    require(energy(render(audio, .1f)) == 0, "unfocused audio should pause immediately");
    settings.muteUnfocused = false;
    audio.update(frame, .02f, settings, false);
    require(energy(render(audio, 1)) > 1e-6, "background audio preference should allow ambience");
    settings.master = 0;
    audio.update(frame, .02f, settings, true);
    render(audio, 1);
    require(energy(render(audio, .1f)) < 1e-12, "master slider should silence both buses");
    settings.master = .75f;
    frame = {};
    frame.active = true;
    frame.thunder = 1;
    for (int i = 0; i < 160; ++i) { audio.update(frame, .1f, settings, true); render(audio, .1f); }
    require(audio.stats().thunderPlayed >= 1, "storms should occasionally produce thunder");
    const auto thunder = audio.stats().thunderPlayed;
    frame.thunder = 0;
    for (int i = 0; i < 180; ++i) { audio.update(frame, .1f, settings, true); render(audio, .1f); }
    require(audio.stats().thunderPlayed == thunder, "dry weather must never schedule thunder");
    require(audio.stats().activeVoices <= 32, "voice count must remain bounded");
    settings.effects = .85f;
    audio.update(frame, .02f, settings, true);
    audio.playAlarm();
    render(audio, .05f);
    frame.active = false;
    audio.update(frame, .02f, settings, true);
    render(audio, .1f);
    require(energy(render(audio, .1f)) == 0, "leaving the world must stop one-shot sounds");
}
void testSkillLevelUp(const std::string& assets) {
    WorldAudio audio;
    require(audio.initOffline(assets), "skill level-up recording should load");
    AudioSettings settings;
    settings.ambience = 0;
    WorldAudioFrame frame;
    frame.active = true;
    audio.update(frame, .02f, settings, true);
    const auto start = std::chrono::steady_clock::time_point{};
    audio.playSkillLevelUp(start);
    require(audio.stats().skillLevelUpsPlayed == 1, "the first real level-up should play immediately");
    const auto cue = render(audio, 2);
    require(energy(cue) > 1e-8, "the level-up cue should be audible through the effects bus");
    require(std::all_of(cue.begin(), cue.end(), [](float sample) { return std::abs(sample) < .22f; }),
        "the level-up cue should stay quiet at default volume");
    for (int i = 0; i < 20; ++i) audio.playSkillLevelUp(start);
    audio.playSkillLevelUp(start + std::chrono::milliseconds(29999));
    require(audio.stats().skillLevelUpsPlayed == 1, "rapid skill gains should share a 30-second cue cooldown");
    require(energy(render(audio, .2f)) == 0, "suppressed level-up cues should not queue");
    audio.playSkillLevelUp(start + std::chrono::seconds(30));
    require(audio.stats().skillLevelUpsPlayed == 2, "the next cue should be allowed after 30 seconds");
    render(audio, 2);

    const auto later = start + std::chrono::seconds(60);
    auto suppress = [&](bool focused, const char* message) {
        audio.update(frame, .02f, settings, focused);
        audio.playSkillLevelUp(later);
        require(audio.stats().skillLevelUpsPlayed == 2, message);
        require(energy(render(audio, .2f)) == 0, "suppressed skill cues should remain silent");
    };
    settings.muted = true;
    suppress(true, "mute should suppress the level-up cue");
    settings.muted = false;
    settings.effects = 0;
    suppress(true, "zero effects volume should suppress the level-up cue");
    settings.effects = .85f;
    settings.master = 0;
    suppress(true, "zero master volume should suppress the level-up cue");
    settings.master = .75f;
    suppress(false, "mute-unfocused should suppress the level-up cue");
    settings.muteUnfocused = false;
    audio.update(frame, .02f, settings, false);
    require(energy(render(audio, .2f)) == 0, "restoring volume and focus must not replay suppressed cues");
    audio.playSkillLevelUp(later);
    require(audio.stats().skillLevelUpsPlayed == 3, "background playback preference should allow a fresh cue");
    require(energy(render(audio, 2)) > 1e-8, "a fresh level-up should still play after muted events");
}
void testEmotes(const std::string& assets) {
    WorldAudio audio;
    require(audio.initOffline(assets), "emote recordings should load");
    AudioSettings settings;
    settings.ambience = 0;
    WorldAudioFrame listener;
    listener.active = true;
    audio.update(listener, .02f, settings, true);
    for (uint8_t id = 1; id <= 16; ++id) {
        audio.playEmote(id, 0, 0, 0, listener);
        require(audio.stats().emotesPlayed == id, "every emote must have its own loaded recording");
        require(energy(render(audio, 4)) > 1e-9, "each emote should produce audible effects output");
    }
    audio.playEmote(15, 2, 0, 0, listener);
    const auto right = render(audio, 4);
    require(energy(right, 1) > 20 * energy(right, 0), "an emote on the right should pan right");
    listener.yaw = 3.14159265f;
    audio.playEmote(15, 2, 0, 0, listener);
    const auto left = render(audio, 4);
    require(energy(left, 0) > 20 * energy(left, 1), "turning the camera should reverse emote panning");
    audio.playEmote(15, 12, 0, 0, listener);
    const auto edge = render(audio, 4);
    require(energy(edge) > 1e-10 && energy(edge) < energy(left) * .1,
        "an emote at the audience boundary should stay audible but attenuated");
    const auto played = audio.stats().emotesPlayed;
    auto suppressed = [&] { require(audio.stats().emotesPlayed == played, "inaudible emotes must be dropped"); };
    audio.playEmote(15, 12.01f, 0, 0, listener); suppressed();
    audio.playEmote(0, 0, 0, 0, listener); suppressed();
    audio.playEmote(17, 0, 0, 0, listener); suppressed();
    audio.playEmote(15, std::numeric_limits<float>::quiet_NaN(), 0, 0, listener); suppressed();
    listener.active = false;
    audio.playEmote(15, 0, 0, 0, listener); suppressed();
    listener.active = true;
    for (int control = 0; control < 4; ++control) {
        settings = {}; settings.ambience = 0;
        if (control == 0) settings.muted = true;
        if (control == 1) settings.effects = 0;
        if (control == 2) settings.master = 0;
        audio.update(listener, .02f, settings, control != 3);
        audio.playEmote(15, 0, 0, 0, listener); suppressed();
        require(energy(render(audio, .2f)) == 0, "muted emotes should remain silent");
    }
    settings = {}; settings.ambience = 0; settings.muteUnfocused = false;
    audio.update(listener, .02f, settings, false);
    require(energy(render(audio, .2f)) == 0, "restoring focus or volume must not replay muted events");
    audio.playEmote(15, 0, 0, 0, listener);
    require(audio.stats().emotesPlayed == played + 1, "background playback preference should allow fresh emotes");
    audio.stopEmotes();
    require(energy(render(audio, .2f)) == 0, "session reset should immediately stop old emote voices");
    const auto beforeCrowd = audio.stats().emotesPlayed;
    for (int n = 0; n < 100; ++n) audio.playEmote(16, 0, 0, 0, listener);
    require(audio.stats().emotesPlayed == beforeCrowd + 17 && audio.stats().activeVoices == 17,
        "crowded emotes must respect the existing seventeen one-shot voice slots");
    require(energy(render(audio, 4)) > 1e-9, "crowded emotes should mix finite bounded output");
    require(energy(render(audio, 1)) == 0, "overflow emotes must be dropped, never queued");

    WorldAudio baseline, social;
    require(baseline.initOffline(assets) && social.initOffline(assets), "cadence fixtures should load");
    listener = {}; listener.active = listener.footsteps = true;
    settings = {}; settings.ambience = 0;
    for (bool swimming : {false, true}) {
        listener.swimming = swimming;
        for (int tick = 0; tick < 180; ++tick) {
            listener.x += .08f;
            listener.underwater = swimming && tick > 60 && tick < 120;
            baseline.update(listener, .02f, settings, true);
            social.update(listener, .02f, settings, true);
            social.setSettings(settings, true);
            social.playEmote(1, listener.x, 0, 0, listener);
            render(baseline, .02f); render(social, .02f);
            social.stopEmotes();
        }
    }
    const auto expected = baseline.stats(), actual = social.stats();
    require(expected.footstepsPlayed > 0 && expected.swimStrokesPlayed > 0 && expected.diveEntriesPlayed > 0,
        "cadence fixture must exercise walking, swimming and diving");
    require(actual.footstepsPlayed == expected.footstepsPlayed && actual.swimStrokesPlayed == expected.swimStrokesPlayed &&
        actual.diveEntriesPlayed == expected.diveEntriesPlayed && actual.surfacingsPlayed == expected.surfacingsPlayed,
        "emote controls refresh must preserve footstep/swim cadence and water transition state");
}
void testDeviceLifecycle(const std::string& assets) {
    WorldAudio audio;
    SDL_setenv("SDL_AUDIODRIVER", "yonder_missing_audio_driver", 1);
    require(!audio.init(assets), "missing audio device should fail nonfatally");
    require(!audio.error().empty(), "device failure should report a diagnostic");
    audio.update(fireFrame(), .02f, {}, true);
    audio.playAlarm();
    audio.playSkillLevelUp();
    require(energy(render(audio, .1f)) == 0, "unavailable audio should remain silent");
    audio.close();
    SDL_setenv("SDL_AUDIODRIVER", "dummy", 1);
    for (int attempt = 0; attempt < 2; ++attempt) {
        require(audio.init(assets), "SDL dummy audio device should open");
        audio.update(fireFrame(), .02f, {}, true);
        audio.playAlarm();
        SDL_Delay(25);
        audio.update(fireFrame(), .02f, {}, false);
        audio.update(fireFrame(), .02f, {}, true);
        audio.close();
        require(!audio.available(), "closing audio should reset availability");
    }
    require(!audio.initOffline(assets + "/missing"), "missing recordings should be reported");
    audio.playAlarm();
    require(energy(render(audio, .5f)) > 1e-6, "missing recordings should leave the alarm functional");
    audio.close();
    SDL_Quit();
}
void writeLE(std::ostream& output, uint32_t value, int bytes) {
    for (int i = 0; i < bytes; ++i) output.put(char((value >> (8 * i)) & 255));
}
void preview(const std::string& assets, const std::string& path) {
    WorldAudio audio;
    require(audio.initOffline(assets), "preview recordings should load");
    std::ofstream output(path, std::ios::binary);
    require(bool(output), "preview output should open");
    constexpr int Seconds = 26, Rate = 48000, Frames = Rate / 50;
    output.write("RIFF", 4); writeLE(output, Seconds * Rate * 4 + 36, 4);
    output.write("WAVEfmt ", 8); writeLE(output, 16, 4); writeLE(output, 1, 2); writeLE(output, 2, 2);
    writeLE(output, Rate, 4); writeLE(output, Rate * 4, 4); writeLE(output, 4, 2); writeLE(output, 16, 2);
    output.write("data", 4); writeLE(output, Seconds * Rate * 4, 4);
    std::vector<float> block(Frames * 2);
    for (int tick = 0; tick < Seconds * 50; ++tick) {
        const float t = tick / 50.f;
        WorldAudioFrame frame;
        frame.active = frame.footsteps = true;
        frame.x = t * 2.75f;
        if (t < 5) { frame.grass = .65f; frame.insects = .8f; frame.birds = .5f; }
        else if (t < 10) {
            frame.grass = .3f;
            frame.insects = .45f;
            frame.yaw = (t - 5) * .75f;
            frame.fireCount = 1;
            frame.fires[0] = {42, 20, 0, -1, 1};
        } else if (t < 16) { frame.rain = 1; frame.wind = .7f; frame.thunder = 1; frame.surface = SoundSurface::Water; }
        else if (t < 21) { frame.snow = 1; frame.wind = 1; frame.surface = SoundSurface::Snow; }
        else { frame.water = 1; frame.waterPan = -.7f; frame.birds = .4f; frame.surface = SoundSurface::Stone; }
        audio.update(frame, .02f, {}, true);
        audio.render(block.data(), Frames);
        for (float sample : block) writeLE(output, uint16_t(int16_t(std::clamp(sample, -1.f, 1.f) * 32767)), 2);
    }
    require(bool(output), "preview audio should be written completely");
    std::cout << "Audio preview: " << path << '\n';
}
}

int main(int argc, char** argv) {
    try {
        SDL_SetMainReady();
        require(argc >= 2, "pass the game assets directory");
        const std::string assets = argv[1];
        testPanningAndMix(assets);
        testMovement(assets);
        testSwimming(assets);
        testActions(assets);
        testControlsAndThunder(assets);
        testSkillLevelUp(assets);
        testEmotes(assets);
        testDeviceLifecycle(assets);
        if (argc >= 3) preview(assets, argv[2]);
        std::cout << "World audio checks passed\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << "World audio test failed: " << error.what() << '\n';
        return 1;
    }
}
