#include "ClientApp.h"
#include <sys/socket.h>
#include <unistd.h>
#include <iostream>
#include <stdexcept>

static void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}

namespace yonder {
// Inspect real encoded requests without a renderer or a network worker.
struct NetClientTest {
    static void attach(NetClient& net, int socket) {
        net.sock_ = socket;
        net.commandReady_ = true;
    }
    static void clear(NetClient& net) {
        net.commands_.clear();
        net.writes_.clear();
    }
    static size_t commands(NetClient& net) { return net.commands_.size(); }
    static std::vector<uint8_t> writes(NetClient& net) { return net.writes_; }
    static std::vector<uint8_t> request(NetClient& net) {
        return net.commands_.empty() ? net.writes_ : net.commands_.back().raw;
    }
};
}

struct ClientActionCheck {
    static void run() {
        using namespace yonder;
        ClientApp app("localhost", 4000, "fixture", "fixture");
        int sockets[2];
        require(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0, "socketpair failed");
        NetClientTest::attach(app.net_, sockets[0]);
        ::close(sockets[1]);
        app.loggedIn_ = true;
        auto& io = ImGui::GetIO();
        io.WantCaptureMouse = true;
        const ContextTarget original{7, 12, 13, 0, 101};
        const ContextTarget next{10, 0, 0, 3, 202};
        auto expect = [&](const std::vector<uint8_t>& expected, const char* message) {
            require(NetClientTest::request(app.net_) == expected, message);
            NetClientTest::clear(app.net_);
        };
        app.hud_.hoverTarget = next;
        app.repeatLastAction();
        expect({}, "R without a previous action sent work");

        // Retaliating must bypass both stale inventory revisions and an
        // outstanding durable command. Exercise the actual right-click path.
        app.sendContextAction(9, original);
        require(NetClientTest::commands(app.net_) == 1, "Fixture did not queue durable work");
        const ContextTarget opponent{5, 0, 0, 0, 404};
        auto expectedWrites = NetClientTest::writes(app.net_);
        const auto attack = encodeCombat(1, 1, opponent.id);
        expectedWrites.insert(expectedWrites.end(), attack.begin(), attack.end());
        app.menuTarget_ = opponent;
        app.runMenu(743);
        require(NetClientTest::commands(app.net_) == 1, "Attack entered the inventory command queue");
        require(NetClientTest::writes(app.net_) == expectedWrites,
                "Right-click attack did not immediately send sequenced combat intent");
        NetClientTest::clear(app.net_);
        app.hud_.hoverTarget = {5, 0, 0, 0, 405};
        app.repeatLastAction();
        expect(encodeCombat(1, 2, 405), "Repeat attack did not retarget with a fresh combat sequence");
        app.net_.sendBytes(encodePourFluid(101,202,ItemType(308)));
        require(NetClientTest::commands(app.net_)==1,"Fluid transfer bypassed reconnect-safe command queue");
        expect(encodePourFluid(101,202,ItemType(308)),"Fluid transfer changed identities or type");
        app.menuTarget_ = {11, 0, 0, 0, 406};
        app.runMenu(743);
        expect(encodeCombat(1, 3, 406), "Wildlife menu attack used an inventory command");
        app.menuTarget_ = {4, 0, 0, 0, 407};
        app.runMenu(743);
        expect(encodeCombat(1, 4, 407), "Legacy animal target used an inventory command");
        app.hud_.hoverTarget = {6, 0, 0, 0, 408};
        app.repeatLastAction();
        expect({}, "Repeat attack on an inventory item sent work");

        app.hud_.hoverTarget = next;
        app.menuTarget_ = original;
        app.runMenu(705); // A full 16-bit action, before any server result.
        expect(encodeContextAct(705, original), "Menu attempt was not sent");
        Incoming failure;
        failure.kind = Incoming::Kind::ActionDone;
        app.handleIncoming(failure);
        app.repeatLastAction();
        expect(encodeContextAct(705, next), "Repeat lost the action or reused the original target");
        app.hud_.hoverTarget = {6, 0, 0, 0, 303};
        app.repeatLastAction();
        expect(encodeContextAct(705, app.hud_.hoverTarget), "Repeat did not retarget inventory item");

        app.actionActive_ = true;
        app.sendStopAction();
        NetClientTest::clear(app.net_);
        app.repeatLastAction();
        expect(encodeContextAct(705, app.hud_.hoverTarget), "Stop overwrote last attempted action");

        // Stop also works between print pages, before the next action timer arrives.
        app.hud_.autoPrinting=true;app.actionActive_=false;
        app.sendStopAction();
        expect(encodeContextAct(0, {}), "Stop between print pages did not cancel the server action");
        require(!app.hud_.autoPrinting,"Stop left automatic printing enabled");
        app.hud_.documentPending=true;
        failure.actionStatus=1;app.handleIncoming(failure);
        require(!app.hud_.documentPending,"Cancelled writing left Finish disabled");

        app.hud_.documentVisible=true;app.hud_.documentId=505;
        app.hud_.documentMode=Hud::DocumentMode::Contract;app.hud_.documentPending=true;
        app.hud_.contractGold=1001;
        Incoming rejection;rejection.kind=Incoming::Kind::Error;rejection.text="Your contract limit is 1 silver.";
        app.handleIncoming(rejection);
        require(!app.hud_.documentPending && app.hud_.documentVisible && app.hud_.contractGold==1001,"Rejected contract lost its terms or left Finish disabled");
        require(!app.chatLines_.empty() && app.chatLines_.back().kind==ChatKind::Fail && app.chatLines_.back().text==rejection.text,"Server contract limits were not shown as an error");
        app.hud_.documentVisible=false;

        SDL_KeyboardEvent enter{};enter.keysym.sym=SDLK_RETURN;
        for(auto mode:{Hud::DocumentMode::Write,Hud::DocumentMode::Contract,Hud::DocumentMode::Read}) {
            app.hud_.documentVisible=true;app.hud_.documentMode=mode;
            app.keyPressed(enter);
            require(!app.chatFocus_ && !app.hud_.requestChatFocus,"Enter stole focus from a document window");
        }
        app.hud_.documentVisible=false;
        io.WantTextInput=true;app.keyPressed(enter);
        require(!app.chatFocus_,"Enter stole focus from a text field");
        io.WantTextInput=false;io.WantCaptureKeyboard=true;app.keyPressed(enter);
        require(!app.chatFocus_,"Enter bypassed UI keyboard capture");
        io.WantCaptureKeyboard=false;app.keyPressed(enter);
        require(app.chatFocus_ && app.hud_.requestChatFocus,"Enter no longer opens chat during gameplay");
        app.setChatFocus(false);

        app.chatFocus_ = true;
        app.repeatLastAction();
        expect({}, "Repeat fired while chatting");
        app.chatFocus_ = false;
        io.WantTextInput = true;
        app.repeatLastAction();
        expect({}, "Repeat fired while typing");
        io.WantTextInput = false;
        app.hud_.menuOpen = true;
        app.repeatLastAction();
        expect({}, "Repeat fired through context menu");
        app.hud_.menuOpen = false;
        app.hud_.hoverTarget = {};
        app.hover_.kind = WorldPick::Kind::Tree;
        app.repeatLastAction();
        expect({}, "Empty UI space repeated on stale world hover");

        SDL_KeyboardEvent key{};
        key.keysym.sym = SDLK_r;
        key.repeat = 1;
        app.keyPressed(key);
        require(!app.repeatRequested_, "Held R requested another action");
        key.repeat = 0;
        app.keyPressed(key);
        require(app.repeatRequested_, "R did not request a repeat");
        expect({}, "R sent an action before current hover was resolved");
        app.repeatRequested_ = false;
        app.loginVisible_ = true;
        app.keyPressed(key);
        require(!app.repeatRequested_, "Login input requested a repeat");
        app.loginVisible_ = false;

        app.hud_.hoverTarget = next;
        app.sendAction(8);
        expect(encodeEmpty(8), "Dig shortcut changed");
        app.repeatLastAction();
        expect(encodeContextAct(9, next), "Dig shortcut repeated wrong context action");
        app.sendAction(6);
        expect(encodeEmpty(6), "Drop shortcut changed");
        app.repeatLastAction();
        expect(encodeContextAct(2, next), "Drop shortcut repeated wrong context action");
        app.sendAction(5);
        expect(encodeEmpty(5), "Craft shortcut changed");
        app.repeatLastAction();
        expect(encodeEmpty(5), "Targetless craft repeat changed");
        app.sendForage();
        NetClientTest::clear(app.net_);
        app.repeatLastAction();
        expect(encodeContextAct(4, next), "Forage shortcut did not become last action");

        // Picking must use the cursor/camera now, even if the cached hover is old.
        app.window_ = SDL_CreateWindow("repeat fixture", 0, 0, 640, 480, SDL_WINDOW_HIDDEN);
        require(app.window_ != nullptr, "Fixture window failed");
        ZoneSnapshot snapshot;
        snapshot.width = snapshot.height = 32;
        snapshot.waterHeight = -100;
        app.world_.applySnapshot(snapshot);
        ChunkData chunk;
        chunk.tileW = chunk.tileH = 32;
        chunk.corners.resize(33 * 33, {0, Material::Grass});
        app.world_.applyChunk(chunk);
        app.camera_.position = {66, 10, -66};
        app.camera_.pitch = -1.5f;
        app.mouseX_ = 320;
        app.mouseY_ = 240;
        app.hud_.hoverTarget = {};
        io.WantCaptureMouse = false;
        app.repeatLastAction();
        require(app.hover_.kind == WorldPick::Kind::Tile, "Repeat did not refresh world picking");
        expect(encodeContextAct(4, app.targetFromPick(app.hover_)), "Repeat missed current world target");
        app.camera_.pitch = 1.5f;
        app.repeatLastAction();
        expect({}, "Repeat fired with no world target");
        SDL_DestroyWindow(app.window_);
        app.window_ = nullptr;

        // Writ menu actions open UI and refresh the referenced item; they do not
        // enter the durable work queue or replace the repeatable world action.
        const auto last=app.lastAction_;
        app.menuTarget_={6,0,0,0,900};
        app.runMenu(760);
        require(app.hud_.civicVisible && app.hud_.foundingSettlement && app.hud_.settlementWrit==900,
                "Use writ did not open founding dialog for its item");
        require(app.lastAction_==last && NetClientTest::commands(app.net_)==0,
                "Writ UI action entered work queue or changed repeat action");
        expect(encodeCivic(0,900,0,""), "Writ dialog did not request item-specific settlement state");
        app.menuTarget_.id=901;
        app.runMenu(761);
        require(app.hud_.civicVisible && !app.hud_.foundingSettlement && app.hud_.settlementWrit==901,
                "Manage did not open settlement UI for the chosen writ");
        expect(encodeCivic(0,901,0,""), "Manage did not refresh the chosen writ");
        Incoming civic; civic.kind=Incoming::Kind::CivicState;
        civic.civicRecords={{1,0,333,0,20,20,5,"Other settlement",""}};
        app.handleIncoming(civic);
        require(app.hud_.managedSettlement==333, "Manage did not select the writ's linked settlement");

        app.menuTarget_={4,0,0,0,902};
        app.runMenu(762);
        expect(encodeCivic(34,902,0,""), "Trader purchase did not send the priced civic command");

        app.sendContextAction(6, {6,0,0,0,303});
        expect(encodeContextAct(6,{6,0,0,0,303}), "Inline container did not send Open");
        require(app.hud_.inlineContainerId == 303 && app.hud_.inlineContainerExpanded, "Carried Open was not inline");
        Incoming contents; contents.kind = Incoming::Kind::Container; contents.containerId = 303;
        contents.containerItems = {{404, ItemType::Water}};
        contents.containerItems[0].weight = 1.f;
        app.handleIncoming(contents); app.syncHud();
        require(app.hud_.containerId == 303 && app.hud_.containerItems->at(0).weight == 1.f,
                "Container response did not reach inline HUD");
        contents.containerItems[0].weight = .9f;
        app.handleIncoming(contents); app.syncHud();
        require(app.hud_.containerItems->at(0).weight == .9f, "Water update did not refresh inline HUD");
        app.sendContextAction(920, {9,0,0,0,404});
        expect(encodeContextAct(920,{9,0,0,0,404}), "Water activation did not target contained item");
        Incoming activated; activated.kind = Incoming::Kind::Inventory;
        activated.activeWaterContainer = 303; activated.activeWaterItem = 404;
        app.handleIncoming(activated);
        require(app.hud_.activeWaterContainer == 303 && app.hud_.activeWaterItem == 404, "Active water confirmation missing");
        activated.activeWaterContainer = activated.activeWaterItem = 0;
        app.handleIncoming(activated);
        require(app.hud_.activeWaterItem == 0, "Depleted/deactivated water remained active");
        Incoming closed; closed.kind = Incoming::Kind::ContainerClosed; closed.containerId = 303;
        app.handleIncoming(closed);
        require(!app.hud_.inlineContainerExpanded && app.hud_.inlineContainerId == 0, "Server close retained inline contents");
        app.sendContextAction(6, {4,0,0,0,505});
        expect(encodeContextAct(6,{4,0,0,0,505}), "Ground container did not send Open");
        require(app.hud_.inlineContainerId == 0, "Ground container was routed into inventory");

        app.keyW_ = true;
        app.looking_ = true;
        app.repeatRequested_ = true;
        const float deathX = app.localX_, deathY = app.localY_;
        Incoming died; died.kind = Incoming::Kind::Died;
        app.handleIncoming(died);
        require(app.hud_.deathVisible && !app.hud_.respawnPending, "Death prompt missing");
        require(!app.keyW_ && !app.looking_ && !app.repeatRequested_, "Death left input active");
        require(app.localX_ == deathX && app.localY_ == deathY, "Death teleported before OK");
        SDL_KeyboardEvent escape{}; escape.keysym.sym = SDLK_ESCAPE;
        app.keyPressed(escape);
        require(app.running_ && app.hud_.deathVisible, "Escape bypassed the death prompt");
        app.repeatLastAction();
        expect({}, "Death allowed gameplay commands");
        app.confirmRespawn();
        expect(encodeRespawn(), "OK did not request respawn");
        app.confirmRespawn();
        expect({}, "Double OK sent another respawn request");
        require(app.hud_.deathVisible && app.hud_.respawnPending, "Prompt closed before server response");
        Incoming respawn; respawn.kind = Incoming::Kind::Respawned;
        respawn.x = 10; respawn.y = 11; respawn.z = 1;
        app.handleIncoming(respawn);
        require(!app.hud_.deathVisible && !app.hud_.respawnPending, "Respawn left the prompt open");
        require(app.localX_ == 10 && app.localY_ == 11, "Respawn did not apply spawn position");
        app.handleIncoming(died);
        app.showLogin();
        require(!app.hud_.deathVisible && !app.hud_.respawnPending, "Disconnect retained death UI");

        app.net_.close();
        app.repeatLastAction();
        expect({}, "Repeat sent while disconnected");
        // Ocean terrain must not select swimming eye height while on a deck.
        ZoneSnapshot ocean; ocean.width=ocean.height=32; ocean.waterHeight=0;
        app.world_.applySnapshot(ocean);
        ChunkData seabed; seabed.tileW=seabed.tileH=32;
        seabed.corners.resize(33*33,{-100,Material::Sand});
        app.world_.applyChunk(seabed);
        app.localX_=app.localY_=10; app.localZ_=0;
        app.updateCamera(100);
        require(std::abs(app.camera_.position.y-.25)<.001,"Swimmer eye height changed");
        app.localShip_=99; app.localZ_=1.85f;
        app.updateCamera(.016f);
        require(std::abs(app.camera_.position.y-3.37)<.001,"Deck camera remained at swimming height");
        app.localShip_=0;

    }
};

int main() {
    SDL_setenv("SDL_VIDEODRIVER", "dummy", 1);
    if (SDL_Init(SDL_INIT_VIDEO) != 0) {
        std::cerr << SDL_GetError() << '\n';
        return 1;
    }
    ImGui::CreateContext();
    try {
        ClientActionCheck::run();
        ImGui::DestroyContext();
        SDL_Quit();
        std::cout << "PASS repeat attempts, current targets, shortcuts, stop, typing and key repeat guards\n";
        return 0;
    } catch (const std::exception& error) {
        ImGui::DestroyContext();
        SDL_Quit();
        std::cerr << error.what() << '\n';
        return 1;
    }
}
