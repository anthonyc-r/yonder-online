#include "ClientApp.h"
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <stdexcept>

static void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}

struct ClientGraphicsCheck {
    static void run() {
        ClientApp app("localhost", 4000, "", "");
        require(app.graphicsSettings_.renderScale == 1.f, "First launch must use native resolution");
        app.uiScale_ = 1.25f;
        app.audioSettings_.master = .42f;
        app.setRenderScale(2.f / 3.f);
        ClientApp restored("localhost", 4000, "", "");
        restored.loadSettings();
        require(std::abs(restored.graphicsSettings_.renderScale - 2.f / 3.f) < .00001f,
                "Render scale did not survive reload");
        require(restored.uiScale_ == 1.25f && restored.audioSettings_.master == .42f,
                "Render scale altered UI scale or sound preferences");

        const auto path = std::filesystem::path(std::getenv("YONDER_SETTINGS_DIR")) / "settings.cfg";
        const auto write = [&](const std::string& value) {
            std::ofstream file(path);
            file << "render_scale " << value << "\nui_scale 1.5\naudio_master 0.6\n";
        };
        for (const char* invalid : {"nan", "inf", "-inf", "1e100", "garbage", ".75oops", "", ".75 extra"}) {
            write(invalid);
            ClientApp malformed("localhost", 4000, "", "");
            malformed.loadSettings();
            require(malformed.graphicsSettings_.renderScale == 1.f,
                    "Malformed render scale must preserve native default");
            require(malformed.uiScale_ == 1.5f && malformed.audioSettings_.master == .6f,
                    "Malformed render scale prevented later settings from loading");
        }
        write("0.1");
        restored.loadSettings();
        require(restored.graphicsSettings_.renderScale == .5f, "Small render scale was not bounded to 50%");
        write("2");
        restored.loadSettings();
        require(restored.graphicsSettings_.renderScale == 1.f, "Large render scale was not bounded to native");

        app.setRenderScale(.5f);
        restored.loadSettings();
        require(restored.graphicsSettings_.renderScale == .5f, "Performance scale did not survive reload");
        app.setRenderScale(std::numeric_limits<float>::quiet_NaN());
        restored.loadSettings();
        require(restored.graphicsSettings_.renderScale == 1.f, "Nonfinite scale was persisted or applied");
        require(app.uiScale_ == 1.25f, "Render scale changed UI scale");
    }
};

int main() {
    const auto path = std::filesystem::temp_directory_path() /
        ("yonder-graphics-settings-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    std::filesystem::create_directories(path);
    SDL_setenv("YONDER_SETTINGS_DIR", path.string().c_str(), 1);
    try {
        ClientGraphicsCheck::run();
        std::filesystem::remove_all(path);
        std::cout << "Client graphics settings passed\n";
        return 0;
    } catch (const std::exception& error) {
        std::filesystem::remove_all(path);
        std::cerr << error.what() << '\n';
        return 1;
    }
}
