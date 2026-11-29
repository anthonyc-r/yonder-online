#include "ClientApp.h"
#include <imgui_internal.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <unistd.h>
#include <poll.h>
#include <chrono>
#include <thread>
#include <future>
#include <cstring>
#include <iostream>
#include <filesystem>
using namespace yonder;
void require(bool value, const char *text) {
    if (!value)
        throw std::runtime_error(text);
}
struct Wire {
    std::vector<uint8_t> data;
    template <class T> Wire &add(T value) {
        auto *p = reinterpret_cast<uint8_t *>(&value);
        data.insert(data.end(), p, p + sizeof(T));
        return *this;
    }
    void send(int fd, uint16_t kind) {
        auto bytes = frame(kind, data.data(), uint32_t(data.size()));
        size_t offset = 0;
        while (offset < bytes.size()) {
            auto n = ::send(fd, bytes.data() + offset, bytes.size() - offset, 0);
            require(n > 0, "fixture send");
            offset += n;
        }
    }
};
std::vector<uint8_t> receiveRaw(int fd) {
    uint32_t size = 0;
    require(recv(fd, &size, 4, MSG_WAITALL) == 4 && size >= 2 && size < 4096, "fixture frame header");
    std::vector<uint8_t> data(size);
    require(recv(fd, data.data(), size, MSG_WAITALL) == size, "fixture frame body");
    return data;
}
uint16_t receive(int fd) {
    auto data = receiveRaw(fd);
    return uint16_t(data[0]) | uint16_t(data[1]) << 8;
}
struct ClientRecoveryCheck {
    static void wait(ClientApp &app, size_t inventory) {
        auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
        bool capturedLoading = false;
        do {
            std::string capture;
            if (app.loading_ && !capturedLoading) {
                if (const char* directory = std::getenv("YONDER_TEST_CAPTURES")) {
                    std::filesystem::create_directories(directory);
                    capture = (std::filesystem::path(directory) / "loading.bmp").string();
                }
                capturedLoading = true;
            }
            app.run(1, capture);
            if (app.loggedIn_ && !app.loading_ && app.inventory_.size() == inventory && app.world_.treeCount() == 1 &&
                app.world_.loadedChunkCount() == 1)
                return;
        } while (std::chrono::steady_clock::now() < deadline);
        throw std::runtime_error("client snapshot timeout");
    }
    static void run(ClientApp &app, std::promise<void> &close, std::future<void> &closed) {
        wait(app, 2);
        require(!app.loginVisible_, "login dialog remained visible");
        require(app.world_.assetsReady() && app.world_.initialViewReady(app.localX_, app.localY_),
                "Loading screen dismissed before models and nearby scenery were ready");
        Incoming guide;guide.kind=Incoming::Kind::DocumentView;guide.itemId=98765;
        guide.documentPage=guide.documentPages=1;guide.documentQuality=100;
        guide.text="THE WAYFARER'S FIRST LESSONS\nActivate a tool, then right-click its target.";
        guide.documentCharacters=uint32_t(guide.text.size());
        app.handleIncoming(guide);
        require(!app.hud_.documentVisible,"Unsolicited ordinary page opened a document");
        // A previous character may have left the shared Read window collapsed.
        app.hud_.documentVisible=true;app.hud_.documentReady=true;app.hud_.documentText=guide.text;
        app.run(2);ImGui::SetWindowCollapsed("Read",true,ImGuiCond_Always);
        app.hud_.documentVisible=false;
        guide.documentMode=2;app.handleIncoming(guide);
        require(app.hud_.documentVisible && app.hud_.documentReady &&
                app.hud_.documentMode==Hud::DocumentMode::Read &&
                app.hud_.documentId==guide.itemId && app.hud_.documentText==guide.text,
                "First-login guide did not open with its readable page");
        app.run(2);
        require(ImGui::FindWindowByName("Read") && !ImGui::FindWindowByName("Read")->Collapsed,
                "First-login guide inherited the previous Read window's collapsed state");
        if(const char* captures=std::getenv("YONDER_TEST_CAPTURES")) {
            std::filesystem::create_directories(captures);
            app.run(3,(std::filesystem::path(captures)/"first-login-guide.bmp").string());
        }
        app.hud_.documentVisible=false;guide.documentMode=0;app.handleIncoming(guide);
        require(!app.hud_.documentVisible,"Late page reply reopened a dismissed guide");
        SDL_RaiseWindow(app.window_);
        SDL_SetWindowInputFocus(app.window_);
        app.run(5);
        // macOS delivers foreground activation asynchronously. Warm shader
        // caches can render five frames before the window receives focus.
        const auto focusDeadline = std::chrono::steady_clock::now() + std::chrono::seconds(2);
        while (SDL_GetKeyboardFocus() != app.window_ && std::chrono::steady_clock::now() < focusDeadline)
            app.run(1);
        require(SDL_GetKeyboardFocus() == app.window_, "test window could not acquire keyboard focus");
        SDL_Event input{};
        input.type = SDL_KEYDOWN;
        input.key.keysym.sym = SDLK_w;
        input.key.keysym.scancode = SDL_SCANCODE_W;
        SDL_PushEvent(&input);
        float startY = app.localY_;
        app.run(12);
        require(app.keyW_ && app.localY_ > startY, "movement input/prediction failed");
        input = {};
        input.type = SDL_WINDOWEVENT;
        input.window.event = SDL_WINDOWEVENT_FOCUS_LOST;
        SDL_PushEvent(&input);
        app.run(1);
        require(!app.keyW_, "focus loss did not release held movement keys");
        input = {}; input.type = SDL_KEYDOWN;
        input.key.keysym.sym = SDLK_x; input.key.keysym.scancode = SDL_SCANCODE_X;
        SDL_PushEvent(&input); app.run(1);
        require(app.autoWalk_, "X did not start auto-walk");
        startY = app.localY_;
        input = {}; input.type = SDL_WINDOWEVENT; input.window.event = SDL_WINDOWEVENT_FOCUS_LOST;
        SDL_PushEvent(&input); app.run(12);
        require(app.autoWalk_ && !app.keyW_ && app.localY_ > startY,
                "Focus loss cancelled X auto-walk in the running client");
        input = {}; input.type = SDL_KEYDOWN;
        input.key.keysym.sym = SDLK_x; input.key.keysym.scancode = SDL_SCANCODE_X;
        SDL_PushEvent(&input); app.run(1);
        require(!app.autoWalk_, "X did not stop auto-walk after focus loss");
        // Authoritative airborne Z must survive the normal terrain footing path.
        const float groundZ=app.authZ_;
        Incoming state; state.kind=Incoming::Kind::Locomotion; state.locomotion.mode=1;
        app.handleIncoming(state);
        require(app.hud_.locomotionMode==1, "climbing HUD state missing");
        app.hud_.skills.climbing=25.f;
        if(const char* captures=std::getenv("YONDER_TEST_CAPTURES")) {
            std::filesystem::create_directories(captures);
            app.run(3,(std::filesystem::path(captures)/"climbing.bmp").string());
        }
        state.locomotion.mode=2;app.handleIncoming(state);
        Incoming pose;pose.kind=Incoming::Kind::Moved;pose.playerId=app.localId_;
        pose.x=app.authX_;pose.y=app.authY_;pose.z=groundZ+10;
        app.handleIncoming(pose);app.tickLocalMove(.5f);
        require(app.localZ_>groundZ+8, "falling position was snapped to terrain");
        if(const char* captures=std::getenv("YONDER_TEST_CAPTURES"))
            app.run(3,(std::filesystem::path(captures)/"falling.bmp").string());
        pose.z=groundZ;app.handleIncoming(pose);state.locomotion.mode=0;app.handleIncoming(state);
        app.tickLocalMove(.5f);
        require(std::abs(app.localZ_-groundZ)<.1f, "landing did not restore footing");
        require(app.hud_.locomotionMode==0,"landing left falling HUD state active");
        Incoming rest;rest.kind=Incoming::Kind::RestState;
        rest.rest.actor=app.localId_;rest.rest.life=1;rest.rest.revision=1;
        rest.rest.mode=1;rest.rest.support=99001;rest.rest.surfaceHeight=.455f;rest.rest.yaw=.7f;
        app.keyW_=true;app.handleIncoming(rest);
        require(!app.keyW_ && app.camYaw_==.7f,"Sitting did not stop old input or use furniture facing");
        app.world_.tick(1.f);app.tickLocalMove(.25f);
        require(std::abs(app.camera_.position.y-(app.authZ_+app.world_.playerEyeOffset(app.localId_).y))<.001,
                "Seated camera did not follow the avatar eye");
        const float seatedX=app.localX_,seatedY=app.localY_;
        app.keyW_=true;app.tickLocalMove(.25f);
        require(app.localX_==seatedX && app.localY_==seatedY,
                "Unconfirmed movement slid a seated player across the floor");
        app.camYaw_=1.1f;app.handleIncoming(rest);
        require(app.camYaw_==1.1f && app.keyW_,"Duplicate posture reset camera or fresh movement input");
        rest.rest.revision=2;rest.rest.mode=0;rest.rest.support=0;rest.rest.surfaceHeight=0;
        app.handleIncoming(rest);app.stopMovementInput();app.world_.tick(2.f);app.tickLocalMove(.5f);
        require(!app.world_.restViewActive(app.localId_),"Standing left camera attached to furniture");
        WorldPick cup;cup.kind=WorldPick::Kind::SurfaceItem;cup.id=99002;cup.x=3;cup.expectedChild=99003;
        const auto target=app.targetFromPick(cup);
        require(target.kind==12 && target.id==cup.id && target.x==3 && target.expectedChild==cup.expectedChild,
                "Surface menu lost the exact object that the player selected");
        close.set_value();
        require(closed.wait_for(std::chrono::seconds(10)) == std::future_status::ready, "fixture disconnect timeout");
        for (int i = 0; i < 10; ++i)
            app.run(1);
        require(!app.loggedIn_ && app.loginVisible_, "disconnect did not restore login");
        app.tryConnect();
        wait(app, 1);
        require(!app.hud_.documentVisible,"Returning login reopened the first-login guide");
        app.run(20);
        if (const char *captures = std::getenv("YONDER_TEST_CAPTURES")) {
            std::filesystem::create_directories(captures);
            app.demo();
            Climate climate;
            climate.timeOfDayMs = climate.dayLengthMs / 2;
            WeatherSystem rain;
            rain.intensity = 255;
            rain.x = app.localX_;
            rain.y = app.localY_;
            rain.radius = 200;
            climate.systems.push_back(rain);
            app.world_.applyClimate(climate);
            GroundItem fire;
            fire.id = 900;
            fire.type = ItemType(136);
            fire.tileX = uint16_t(app.localX_);
            fire.tileY = uint16_t(app.localY_ + 2);
            fire.ox = fire.oy = .5f;
            fire.lightSeconds = 60;
            app.world_.spawnItem(fire);
            app.run(100, (std::filesystem::path(captures) / "rain.bmp").string());
            climate.systems.clear();
            climate.timeOfDayMs = 0;
            app.world_.applyClimate(climate);
            app.run(30, (std::filesystem::path(captures) / "night.bmp").string());
        }
        require(app.validationErrors() == 0, "client validation errors");
    }
};
int main(int argc, char **argv) {
    try {
        const auto settings =
            std::filesystem::temp_directory_path() / ("yonder-integration-" + std::to_string(getpid()));
        std::filesystem::create_directories(settings);
        setenv("YONDER_SETTINGS_DIR", settings.c_str(), 1);
        int listener = socket(AF_INET, SOCK_STREAM, 0);
        require(listener >= 0, "socket");
        sockaddr_in address{};
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        require(bind(listener, reinterpret_cast<sockaddr *>(&address), sizeof(address)) == 0, "bind");
        socklen_t length = sizeof(address);
        getsockname(listener, reinterpret_cast<sockaddr *>(&address), &length);
        listen(listener, 2);
        std::promise<void> closeFirst, closed;
        auto closeSignal = closeFirst.get_future();
        auto closedSignal = closed.get_future();
        auto server = std::async(std::launch::async, [&] {
            for (int attempt = 0; attempt < 2; ++attempt) {
                pollfd ready{listener, POLLIN, 0};
                require(poll(&ready, 1, 15000) > 0, "fixture accept timeout");
                int peer = accept(listener, nullptr, nullptr);
                require(peer >= 0, "accept");
                timeval timeout{15, 0};
                setsockopt(peer, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
#ifdef SO_NOSIGPIPE
                int enabled = 1;
                setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
#endif
                require(receive(peer) == 1, "handshake not sent");
                Wire{}.add<uint16_t>(kProtocolVersion).send(peer, 100);
                require(receive(peer) == 2, "login not sent");
                Wire{}.add<uint64_t>(1).add<float>(16).add<float>(16).add<float>(1.05).add<float>(0).send(peer, 101);
                Wire{}.add<uint16_t>(32).add<uint16_t>(32).add<uint16_t>(32).add<int32_t>(-100).add<uint16_t>(0).send(
                    peer, 103);
                Wire chunk;
                chunk.add<uint64_t>(1).add<uint16_t>(0).add<uint16_t>(0).add<uint16_t>(32).add<uint16_t>(32);
                for (int i = 0; i < 33 * 33; ++i)
                    chunk.add<int32_t>(10).add<uint8_t>(0);
                for (int i = 0; i < 256; ++i) chunk.add<uint8_t>(0);
                chunk.add<uint16_t>(0).add<uint16_t>(0).add<uint16_t>(0).send(peer, 137);
                Wire{}
                    .add<uint64_t>(1)
                    .add<uint32_t>(0)
                    .add<uint8_t>(1)
                    .add<uint16_t>(0)
                    .add<uint16_t>(0)
                    .add<uint16_t>(0)
                    .add<uint16_t>(0)
                    .add<uint16_t>(1)
                    .add<uint64_t>(42)
                    .add<uint8_t>(0)
                    .add<uint8_t>(0)
                    .add<uint16_t>(16)
                    .add<uint16_t>(20)
                    .add<float>(.5)
                    .add<float>(.5)
                    .add<uint8_t>(0)
                    .add<uint8_t>(128)
                    .send(peer, 138);
                Wire inv;
                inv.add<uint8_t>(255).add<uint16_t>(2 - attempt);
                for (int i = 0; i < 2 - attempt; ++i)
                    inv.add<uint64_t>(i + 100)
                        .add<uint16_t>(0)
                        .add<uint8_t>(0)
                        .add<uint16_t>(1000)
                        .add<uint8_t>(0)
                        .add<uint32_t>(100);
                inv.add<uint32_t>(0).send(peer, 111);
                if (!attempt) {
                    require(closeSignal.wait_for(std::chrono::seconds(20)) == std::future_status::ready,
                            "close timeout");
                    bool moved = false;
                    for (int i = 0; i < 20 && !moved; ++i) {
                        auto packet = receiveRaw(peer);
                        moved = packet.size() == 13 && packet[0] == 3 && packet[10] == 1;
                    }
                    require(moved, "movement never reached server");
                    shutdown(peer, SHUT_RDWR);
                    ::close(peer);
                    closed.set_value();
                } else {
                    char byte;
                    while (recv(peer, &byte, 1, 0) > 0) {
                    }
                    ::close(peer);
                }
            }
        });
        {
            ClientApp app("127.0.0.1", ntohs(address.sin_port), "fixture", "fixture", true);
            app.init(true, argc > 1 ? argv[1] : "");
            ClientRecoveryCheck::run(app, closeFirst, closedSignal);
            app.shutdown();
        }
        server.get();
        ::close(listener);
        std::filesystem::remove_all(settings);
        std::cout
            << "PASS real client login, paged scenery, inventory, movement, focus loss, disconnect and reconnect\n";
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
