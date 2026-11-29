#include "ClientApp.h"
#include "Paths.h"
#include <array>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>

static void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}

struct ClientAudioCheck {
    static void run() {
        ClientApp app("localhost", 4000, "", "");
        app.audioSettings_ = {.31f, .42f, .53f, true, false};
        app.saveSettings();
        ClientApp restored("localhost", 4000, "", "");
        restored.loadSettings();
        const auto& saved = restored.audioSettings_;
        require(std::abs(saved.master - .31f) < .001f && std::abs(saved.ambience - .42f) < .001f &&
            std::abs(saved.effects - .53f) < .001f && saved.muted && !saved.muteUnfocused,
            "Audio preferences did not survive reload");
        {
            std::ofstream file(std::filesystem::path(std::getenv("YONDER_SETTINGS_DIR")) / "settings.cfg");
            file << "ui_scale 1.25\naudio_master 9\naudio_ambience -1\naudio_effects 0.6\n";
        }
        restored.loadSettings();
        require(restored.audioSettings_.master == 1 && restored.audioSettings_.ambience == 0 &&
            restored.uiScale_ == 1.25f, "Saved volume range or existing settings were not preserved");

        require(app.audio_.initOffline(yonder::assetDir()), "Offline mixer could not load packaged sounds");
        app.audioSettings_ = {};
        app.audioSettings_.muteUnfocused = false;
        app.world_.init();
        yonder::ZoneSnapshot snapshot;
        snapshot.width = snapshot.height = 32;
        snapshot.waterHeight = -100;
        app.world_.applySnapshot(snapshot);
        yonder::ChunkData chunk;
        chunk.tileW = chunk.tileH = 32;
        chunk.corners.resize(33 * 33, {10, yonder::Material::Grass});
        app.world_.applyChunk(chunk);
        app.localId_ = 1;
        app.world_.addPlayer({1, 16, 16, 1, 0, "Audio fixture"}, true);
        app.loggedIn_ = true;
        app.keyW_ = true;
        std::array<float, 9600> samples{};
        auto advance = [&](bool moving = true) {
            for (int n = 0; n < 12; ++n) {
                if (moving) app.localY_ += .05f;
                app.tickAudio(.1f, true);
                app.audio_.render(samples.data(), samples.size() / 2);
            }
        };
        advance();
        require(app.audio_.stats().footstepsPlayed > 0, "Actual walking did not trigger footsteps");
        auto silentSteps = [&](const char* message, bool moving = true) {
            const auto before = app.audio_.stats().footstepsPlayed;
            advance(moving);
            require(app.audio_.stats().footstepsPlayed == before, message);
        };
        silentSteps("Pushing against a wall triggered footsteps", false);
        app.keyW_ = false;
        silentSteps("Server corrections without input triggered footsteps");
        app.keyW_ = app.keyS_ = true;
        silentSteps("Opposing movement keys triggered footsteps");
        app.keyS_ = false;
        app.localShip_ = 10;
        silentSteps("A moving vessel triggered walking footsteps");
        app.localShip_ = 0;
        app.locomotion_.mode = 2;
        silentSteps("Falling triggered footsteps");
        app.locomotion_.mode = 0;
        app.hud_.deathVisible = true;
        silentSteps("Death triggered footsteps");
        app.hud_.deathVisible = false;
        app.chatFocus_ = true;
        silentSteps("Typing in chat triggered footsteps");
        app.chatFocus_ = false;
        yonder::RestState rest;
        rest.actor = 1; rest.life = rest.revision = 1; rest.mode = 1; rest.support = 2;
        require(app.world_.setRestState(rest), "Could not apply seated fixture");
        silentSteps("Resting triggered footsteps");
        rest.revision = 2; rest.mode = 0;
        app.world_.setRestState(rest);
        app.loginVisible_ = true;
        silentSteps("Login screen triggered footsteps");
        app.loginVisible_ = false;
        app.loggedIn_ = false;
        silentSteps("Disconnected client triggered footsteps");
        app.loggedIn_ = true;
        app.startActionTimer(13, "Chop", 5000);
        app.tickAudio(.1f, true);
        const auto chopping = app.audio_.stats().actionSoundsPlayed;
        require(chopping > 0, "Server-started chopping did not trigger an action sound");
        app.actionElapsed_ = 2;
        app.tickAudio(.1f, true);
        require(app.audio_.stats().actionSoundsPlayed == chopping + 1, "Ongoing chopping lost its action sound");
        app.clearActionTimer();
        app.tickAudio(.1f, true);
        require(app.audio_.stats().actionSoundsPlayed == chopping + 1, "Cancelled action kept playing strikes");
        app.startActionTimer(700, "Open mine", 5000);
        app.hud_.deathVisible = true;
        app.tickAudio(.1f, true);
        require(app.audio_.stats().actionSoundsPlayed == chopping + 1, "Death should suppress action sounds");
        app.hud_.deathVisible = false;
        app.tickAudio(.1f, true);
        require(app.audio_.stats().actionSoundsPlayed == chopping + 2, "Mining did not trigger an action sound");
        app.loginVisible_ = true;
        app.actionElapsed_ = 4;
        app.tickAudio(.1f, true);
        require(app.audio_.stats().actionSoundsPlayed == chopping + 2, "Login overlay should suppress action sounds");

        app.clearActionTimer();
        require(app.audio_.initOffline(yonder::assetDir()), "Emote audio fixture could not load sounds");
        app.loginVisible_ = false;
        app.keyW_ = false;
        app.audioSettings_.ambience = 0;
        yonder::Incoming emote;
        emote.kind = yonder::Incoming::Kind::Emote;
        emote.emoteId = 16;
        emote.emoteActor = 2; emote.emoteTarget = 1;
        emote.x = app.localX_ + 3; emote.y = app.localY_; emote.z = app.localZ_;
        emote.text = "Bramble playfully whacks Aster.";
        app.handleIncoming(emote);
        require(app.chatLines_.back().kind == yonder::ChatKind::Emote && app.chatLines_.back().text == emote.text,
            "Authoritative emote sentence should reach styled chat without a speaker prefix");
        require(app.audio_.stats().emotesPlayed == 1,
            "An actor three world tiles away should be audible at twelve renderer metres");
        require(!app.actionActive_, "Cosmetic whack must not start an action timer");
        emote.x = app.localX_ + 3.1f;
        app.handleIncoming(emote);
        require(app.audio_.stats().emotesPlayed == 1, "Emote coordinates did not convert tiles to metres");
        emote.x = app.localX_;
        app.loading_ = true;
        app.handleIncoming(emote);
        app.loading_ = false;
        app.tickAudio(.02f, true);
        require(app.audio_.stats().emotesPlayed == 1, "Loading emotes must be discarded, not delayed");
        app.audioSettings_.muted = true;
        const auto chatBeforeMute = app.chatLines_.size();
        app.handleIncoming(emote);
        require(app.audio_.stats().emotesPlayed == 1 && app.chatLines_.size() == chatBeforeMute + 1,
            "Audio mute should preserve emote chat without playing or queuing its effect");
        app.audioSettings_.muted = false;
        app.audioSettings_.muteUnfocused = true;
        app.handleIncoming(emote); // No focused window in this headless fixture.
        require(app.audio_.stats().emotesPlayed == 1, "Background emotes ignored the current focus preference");
        app.audioSettings_.muteUnfocused = false;
        app.handleIncoming(emote);
        require(app.audio_.stats().emotesPlayed == 2, "Fresh emote did not honor background audio preference");
        app.showLogin();
        app.handleIncoming(emote);
        require(app.audio_.stats().emotesPlayed == 2, "Login screen accepted a stale emote event");
        app.audio_.render(samples.data(), samples.size() / 2);
        for (float value : samples) require(value == 0, "Login screen retained a playing emote from the prior session");
        app.loginVisible_ = false;
        app.handleIncoming(emote);
        yonder::Incoming login;
        login.kind = yonder::Incoming::Kind::LoginOk; login.playerId = 1;
        app.handleIncoming(login);
        app.audio_.render(samples.data(), samples.size() / 2);
        for (float value : samples) require(value == 0, "Fresh join retained an old emote voice");
        app.loading_ = false;
        app.tickAudio(.02f, true);
        require(app.audio_.stats().emotesPlayed == 3, "Rejoin replayed a past emote event");
        app.audio_.close();
        app.world_.shutdown();
    }
};

int main() {
    const auto path = std::filesystem::temp_directory_path() /
        ("yonder-audio-settings-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    std::filesystem::create_directories(path);
    SDL_setenv("YONDER_SETTINGS_DIR", path.string().c_str(), 1);
    try {
        ClientAudioCheck::run();
        std::filesystem::remove_all(path);
        std::cout << "Client audio integration passed\n";
        return 0;
    } catch (const std::exception& error) {
        std::filesystem::remove_all(path);
        std::cerr << error.what() << '\n';
        return 1;
    }
}
