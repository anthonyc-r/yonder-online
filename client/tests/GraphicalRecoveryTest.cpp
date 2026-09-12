#include "ClientApp.h"
#include <chrono>
#include <filesystem>
#include <iostream>
#include <stdexcept>
#include <thread>
namespace yonder {
struct NetClientTest {
    static size_t pending(const NetClient &client) { return client.commands_.size(); }
};
} // namespace yonder
static void require(bool value) {
    if (!value)
        throw std::runtime_error("Graphical recovery assertion failed");
}
struct ClientRecoveryCheck {
    static void wait(ClientApp &app, size_t count) {
        auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
        do {
            app.run(1);
            if (app.loggedIn_ && app.inventory_.size() == count && !yonder::NetClientTest::pending(app.net_) &&
                app.world_.loadedChunkCount())
                return;
        } while (std::chrono::steady_clock::now() < deadline);
        require(false);
    }
    static void run(ClientApp &app) {
        wait(app, 2);
        app.sendAction(6);
        require(yonder::NetClientTest::pending(app.net_) == 1);
        std::cout << "DROPPED" << std::endl;
        std::string resume;
        std::getline(std::cin, resume);
        require(resume == "reconnect");
        app.net_.close();
        app.tryConnect();
        wait(app, 1);
        app.run(12, (std::filesystem::temp_directory_path() / "yonder-graphical-recovery.bmp").string());
        std::cout << "PASS real C++ client PostgreSQL recovery with lost acknowledgement\nPASS production Vulkan frame "
                     "loop, terrain and inventory after reconnect\n";
    }
};
int main(int argc, char **argv) {
    try {
        require(argc >= 2);
        auto settings = std::filesystem::temp_directory_path() / "yonder-recovery-settings";
        SDL_setenv("YONDER_SETTINGS_DIR", settings.string().c_str(), 1);
        ClientApp app("127.0.0.1", uint16_t(std::stoi(argv[1])), "cpp_recovery", "fixture", true);
        app.init(false, argc > 2 ? argv[2] : "");
        ClientRecoveryCheck::run(app);
        app.shutdown();
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
