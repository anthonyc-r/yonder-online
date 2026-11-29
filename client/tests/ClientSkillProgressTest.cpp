#include "ClientApp.h"
#include <chrono>
#include <filesystem>
#include <iostream>
#include <stdexcept>

static void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}

struct ClientSkillProgressCheck {
    static void run(const std::string& assets) {
        using namespace yonder;
        ClientApp app("localhost", 4000, "fixture", "fixture");
        auto resetAudio = [&] {
            require(app.audio_.initOffline(assets), "Offline mixer could not load packaged sounds");
            WorldAudioFrame frame;
            frame.active = true;
            app.audio_.update(frame, .02f, {}, true);
        };
        resetAudio();
        Incoming skills;
        skills.kind = Incoming::Kind::Skills;
        skills.skills.fishing = 23.99f;
        app.handleIncoming(skills);
        require(app.chatLines_.empty(), "Initial skill snapshot announced old levels");
        require(app.audio_.stats().skillLevelUpsPlayed == 0, "Initial skill snapshot played a level cue");
        skills.skills.fishing = 23.999f;
        app.handleIncoming(skills);
        require(app.chatLines_.empty(), "A rounded display value announced a level early");
        require(app.audio_.stats().skillLevelUpsPlayed == 0, "A rounded display value played a level cue early");
        skills.skills.fishing = 24.f;
        app.handleIncoming(skills);
        require(app.chatLines_.size() == 1 && app.chatLines_.back().kind == ChatKind::System &&
            app.chatLines_.back().text == "Fishing increased to 24.", "Real skill gain did not reach system chat");
        require(app.audio_.stats().skillLevelUpsPlayed == 1, "Real skill gain did not trigger its audio cue");
        app.handleIncoming(skills);
        require(app.chatLines_.size() == 1, "Repeated skill snapshot duplicated a level notice");
        require(app.audio_.stats().skillLevelUpsPlayed == 1, "Repeated skill snapshot duplicated a level cue");
        skills.skills.carpentry = 2.f;
        skills.skills.foraging = 2.f;
        app.handleIncoming(skills);
        require(app.chatLines_.size() == 3 && app.chatLines_[1].text == "Carpentry increased to 2." &&
            app.chatLines_[2].text == "Foraging increased to 2.", "Concurrent skill gains lost a chat notice");
        require(app.audio_.stats().skillLevelUpsPlayed == 1, "Concurrent skill gains bypassed the shared cue cooldown");
        skills.skills.fishing = 23.5f;
        app.handleIncoming(skills);
        require(app.chatLines_.size() == 3, "A skill decrease announced a gain");
        require(app.audio_.stats().skillLevelUpsPlayed == 1, "A skill decrease played a level cue");

        // A successful fresh join must reset the baseline even when it did not
        // first pass through the login form in this client instance.
        // Reset the audio cooldown so it cannot hide an incorrect cue request.
        resetAudio();
        Incoming login;
        login.kind = Incoming::Kind::LoginOk;
        login.playerId = 1;
        app.handleIncoming(login);
        const auto joinedLines = app.chatLines_.size();
        skills.skills.fishing = 99.f;
        app.handleIncoming(skills);
        require(app.chatLines_.size() == joinedLines, "Reconnect snapshot announced already-earned levels");
        require(app.audio_.stats().skillLevelUpsPlayed == 0, "Reconnect snapshot played an already-earned level cue");
        skills.skills.fishing = 100.f;
        app.handleIncoming(skills);
        require(app.chatLines_.size() == joinedLines + 1 && app.chatLines_.back().text == "Fishing increased to 100.",
            "Gains after reconnect were suppressed");
        require(app.audio_.stats().skillLevelUpsPlayed == 1, "Real gain after reconnect did not play a level cue");

        resetAudio();
        app.showLogin();
        const auto loggedOutLines = app.chatLines_.size();
        skills.skills.foraging = 40.f;
        app.handleIncoming(skills);
        require(app.chatLines_.size() == loggedOutLines, "Login reset retained the previous skill baseline");
        require(app.audio_.stats().skillLevelUpsPlayed == 0, "Login reset retained the previous audio baseline");
        app.handleIncoming(skills);
        require(app.audio_.stats().skillLevelUpsPlayed == 0, "Repeated snapshot requested a cue outside cooldown");
    }
};

int main(int argc, char** argv) {
    if (argc != 2) {
        std::cerr << "Usage: yonder_client_skill_progress_test ASSET_DIRECTORY\n";
        return 1;
    }
    const auto path = std::filesystem::temp_directory_path() /
        ("yonder-skill-progress-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    std::filesystem::create_directories(path);
    SDL_setenv("YONDER_SETTINGS_DIR", path.string().c_str(), 1);
    try {
        ClientSkillProgressCheck::run(argv[1]);
        std::filesystem::remove_all(path);
        std::cout << "Client skill chat, audio and reconnect checks passed\n";
        return 0;
    } catch (const std::exception& error) {
        std::filesystem::remove_all(path);
        std::cerr << error.what() << '\n';
        return 1;
    }
}
