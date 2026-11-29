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
        SDL_KeyboardEvent escapeKey{}; escapeKey.keysym.sym = SDLK_ESCAPE;
        app.keyPressed(escapeKey);
        require(app.running_, "Escape quit during gameplay");
        app.loginVisible_ = true;
        app.keyPressed(escapeKey);
        require(app.running_, "Escape quit at login");
        app.loginVisible_ = false;
        SDL_KeyboardEvent movementKey{}; movementKey.keysym.sym = SDLK_w;
        app.loading_ = true;
        app.keyPressed(movementKey);
        require(!app.keyW_ && app.gameplayKeysBlocked(), "Loading allowed movement");
        app.loading_ = false;
        app.hud_.quitConfirmationOpen = true;
        app.keyPressed(movementKey);
        require(!app.keyW_ && app.gameplayKeysBlocked(), "Quit confirmation allowed movement");
        app.hud_.quitConfirmationOpen = false;
        app.autoWalk_ = true; app.keyW_ = app.keyA_ = app.keyS_ = app.keyD_ = true;
        app.releaseMovementKeys();
        require(app.autoWalk_ && !app.keyW_ && !app.keyA_ && !app.keyS_ && !app.keyD_,
                "Focus loss stopped auto-walk or left a held key stuck");
        SDL_KeyboardEvent toggleWalk{}; toggleWalk.keysym.sym = SDLK_x;
        app.keyPressed(toggleWalk);
        require(!app.autoWalk_, "X did not stop auto-walk after focus returned");
        app.autoWalk_ = true; app.stopMovementInput();
        require(!app.autoWalk_, "Explicit movement stop kept auto-walk active");
        for (uint16_t action : {1984,1985}) {
            app.autoWalk_ = app.keyW_ = true;
            Incoming climbing;climbing.kind=Incoming::Kind::ActionStarted;climbing.actionId=action;
            climbing.durationMs=10000;app.handleIncoming(climbing);
            require(app.climbingRope() && !app.autoWalk_ && !app.keyW_,
                    "Starting a rope traversal retained walking input");
            app.keyPressed(movementKey);app.keyPressed(toggleWalk);
            require(!app.keyW_ && !app.autoWalk_,"Rope traversal allowed walking or auto-walk input");
            app.localX_=app.localY_=2;app.localZ_=15;
            app.setAuthPos(3,4,10,0);
            app.tickLocalMove(.1f);
            require(app.localX_>2 && app.localX_<3 && app.localY_>2 && app.localY_<4 &&
                    app.localZ_>10 && app.localZ_<15,"Rope traversal did not follow the server in all three axes");
            app.tickActionTimer(20);
            require(app.climbingRope(),"Rope traversal unlocked before authoritative completion");
            Incoming done;done.kind=Incoming::Kind::ActionDone;app.handleIncoming(done);
            require(!app.climbingRope(),"Rope traversal stayed locked after completion");
            app.keyPressed(movementKey);require(app.keyW_,"Movement did not resume after rope traversal");
            app.stopMovementInput();
        }
        app.startActionTimer(1985,"Climb down",10000);
        app.keyPressed(escapeKey);
        require(!app.climbingRope(),"Escape did not stop rope traversal");
        NetClientTest::clear(app.net_);
        app.localX_=app.localY_=16;app.localZ_=1;app.setAuthPos(16,16,1,0);
        auto& io = ImGui::GetIO();
        io.WantCaptureMouse = true;
        const ContextTarget original{7, 12, 13, 0, 101};
        const ContextTarget next{10, 0, 0, 3, 202};
        auto expect = [&](const std::vector<uint8_t>& expected, const char* message) {
            require(NetClientTest::request(app.net_) == expected, message);
            NetClientTest::clear(app.net_);
        };
        app.inventory_ = {{101, ItemType::Stick}, {303, ItemType::Rock}, {404, ItemType::Stick}};
        app.menuItems_ = {101,202,303}; // 202 disappeared after opening the menu.
        app.menuTarget_ = {6,0,0,0,101};
        app.runMenu(2);
        require(NetClientTest::commands(app.net_) == 1, "Group Drop was not one command");
        expect(encodeDropItems({101,202,303}), "Group Drop changed the selection before server validation");
        app.menuItems_ = {101,202,303};
        app.menuTarget_ = {6,0,0,0,101};
        app.menuToken_=24;
        Incoming pileMenu;
        pileMenu.kind=Incoming::Kind::ContextMenu;pileMenu.token=24;pileMenu.actions={{31,0,"Drop as pile"}};
        app.handleIncoming(pileMenu);
        require(app.menuAll_.size()==1 && app.menuAll_[0].label=="Drop 3 selected items as pile",
                "Group Drop as pile did not describe the selected group");
        app.runMenu(31);
        require(NetClientTest::commands(app.net_) == 1, "Group Drop as pile was not one command");
        expect(encodeDropPileItems({101,202,303}), "Group Drop as pile changed the selection before server validation");
        app.containerOpen_=true;
        app.containerId_=app.menuContainer_=(4ULL<<56)|900;
        app.menuItems_={707,708,709};
        app.menuTarget_={9,0,0,0,707};
        app.menuToken_=25;
        Incoming menu;
        menu.kind=Incoming::Kind::ContextMenu;menu.token=25;menu.actions={{5,0,"Take"}};
        app.handleIncoming(menu);
        require(app.menuAll_.size()==1 && app.menuAll_[0].label=="Take 3 selected items",
                "External context Take did not describe the selected group");
        app.runMenu(5);
        require(NetClientTest::commands(app.net_)==1,"External context Take sent separate commands");
        expect(encodeContainerTransfer((4ULL<<56)|900,0,{707,708,709}),"External context Take lost its source or selection");
        app.menuContainer_=900;app.menuItems_={707,708};app.menuTarget_={9,0,0,0,707};
        app.runMenu(5);
        expect({},"Stale external context Take transferred from a different container");
        app.menuContainer_=app.containerId_;app.menuTarget_={9,0,0,0,707};
        for(int i=0;i<61;++i) app.menuItems_.push_back(1000+i);
        app.runMenu(5);
        require(!app.chatLines_.empty() && app.chatLines_.back().text.find("at most 60")!=std::string::npos,
                "Oversized external selection did not explain the batch limit");
        expect({},"Oversized external selection split into individual transfers");
        app.containerOpen_=false;
        app.runMenu(65535);
        expect({}, "A stale local Kick was sent to the server");
        app.lastAction_ = 0;
        app.hud_.hoverTarget = next;
        app.repeatLastAction();
        expect({}, "R without a previous action sent work");
        app.sendContextAction(1, original);
        expect(encodeContextAct(1, original), "Examine without prior work was not sent");
        app.repeatLastAction();
        expect({}, "Examine became the first repeatable action");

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

        app.menuTarget_ = original;
        app.runMenu(1);
        expect(encodeContextAct(1, original), "Context-menu Examine was not sent");
        app.repeatLastAction();
        expect(encodeContextAct(705, app.hud_.hoverTarget), "Context-menu Examine replaced the previous action");
        app.sendContextAction(1, {11, 0, 0, 0, 406});
        expect(encodeContextAct(1, {11, 0, 0, 0, 406}), "Animal inspection was not sent");
        app.repeatLastAction();
        expect(encodeContextAct(705, app.hud_.hoverTarget), "Animal inspection replaced the previous action");

        app.actionActive_ = true;
        app.sendStopAction();
        NetClientTest::clear(app.net_);
        app.repeatLastAction();
        expect(encodeContextAct(705, app.hud_.hoverTarget), "Stop overwrote last attempted action");

        // Incremental crafting uses the same context action and repeat route
        // for carried and placed projects, without a crafting window.
        app.menuTarget_ = {6, 0, 0, 0, 901};
        app.runMenu(2160);
        expect(encodeContextAct(2160, app.menuTarget_), "Continue craft was not sent");
        app.handleIncoming(failure);
        app.hud_.hoverTarget = {4, 12, 13, 0, 902};
        app.repeatLastAction();
        expect(encodeContextAct(2160, app.hud_.hoverTarget), "Continue repeat lost its ground target");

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
        require(app.gameplayKeysBlocked(),"Focused chat did not block movement");
        app.chatDraft_="Hello reef";
        app.sendChat();
        require(!app.chatFocus_ && !app.hud_.chatFocus && !app.hud_.requestChatFocus && app.hud_.unfocusChat,
                "Sending chat retained a focus request");
        require(!app.gameplayKeysBlocked(),"Sending chat left movement blocked");
        expect(encodeChat("Hello reef"),"Chat submission did not send the typed message");
        app.keyPressed(movementKey);
        require(app.keyW_,"Movement did not resume after sending chat");
        app.setChatFocus(true);
        require(!app.keyW_ && app.gameplayKeysBlocked(),"Opening chat did not stop resumed movement");
        app.keyPressed(escapeKey);
        require(!app.chatFocus_ && !app.hud_.chatFocus && !app.hud_.requestChatFocus && !app.gameplayKeysBlocked(),
                "Escape left chat focus or movement blocking active");
        expect({},"Escape sent a chat message");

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
        app.sendContextAction(1, original);
        expect(encodeContextAct(1, original), "Examine after legacy craft was not sent");
        app.repeatLastAction();
        expect(encodeEmpty(5), "Examine replaced the legacy craft action or its wire protocol");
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

        // Writ menu actions open a focused form for the referenced item; they do not
        // enter the durable work queue or replace the repeatable world action.
        const auto last=app.lastAction_;
        app.menuTarget_={6,0,0,0,900};
        app.runMenu(2201);
        require(app.hud_.civicVisible && app.hud_.civicAction==2201 && app.hud_.civicTarget.id==900,
                "Use writ did not open founding dialog for its item");
        require(app.lastAction_==last && NetClientTest::commands(app.net_)==0,
                "Writ UI action entered work queue or changed repeat action");
        require(app.hud_.civicRefresh,"Writ dialog did not schedule its item-specific records request");
        expect({}, "Writ dialog sent work before its form was shown");
        app.menuTarget_.id=901;
        app.runMenu(761);
        require(app.hud_.civicVisible && app.hud_.civicAction==2200 && app.hud_.civicTarget.id==901,
                "Read charter did not open records for the chosen writ");
        expect({}, "Read charter sent work before its records were drawn");
        Incoming civic; civic.kind=Incoming::Kind::CivicState;
        civic.civicAction=2200;civic.civicTarget={6,0,0,0,901};
        civic.civicRecords={{1,0,333,0,20,20,5,"Other settlement",""}};
        app.handleIncoming(civic);
        require(app.hud_.civicReady && app.hud_.civicRecords.size()==1 && app.hud_.civicRecords[0].id==333,
                "Read charter did not retain the writ's linked settlement");

        app.menuTarget_={4,0,0,0,902};
        app.runMenu(762);
        expect(encodeCivicContext(2234,{4,0,0,0,902}), "Trader purchase did not send the priced civic command");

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

        // Displayed containers open by their child identity while preserving
        // the parent + slot + expected-child command used for server fencing.
        app.localId_=901;
        RestState seated;seated.actor=app.localId_;seated.life=1;seated.revision=1;
        seated.mode=1;seated.support=902;seated.surfaceHeight=.455f;
        require(app.world_.setRestState(seated),"Seated container fixture failed");
        const EntityId tableId=(4ULL<<56)|7100,basketId=(4ULL<<56)|7101,cellarId=(4ULL<<56)|7102;
        const ContextTarget basketTarget{12,3,0,0,tableId,basketId};
        app.sendContextAction(6,basketTarget);
        expect(encodeContextAct(6,basketTarget),"Displayed Open changed its exact parent, slot or child wire identity");
        require(app.containerOpenPending_&&app.requestedContainerId_==basketId&&app.hud_.inlineContainerId==0,
                "Displayed Open expects the parent table or opens an inventory chevron");
        contents.containerId=tableId;contents.containerLabel="wrong table response";
        app.handleIncoming(contents);
        require(app.containerOpenPending_&&!app.containerOpen_,"Displayed Open accepted contents from its parent table");
        contents.containerId=basketId;contents.containerLabel="Reed table basket";
        contents.containerItems={{(4ULL<<56)|7201,ItemType(505)}};
        app.handleIncoming(contents);app.syncHud();
        require(app.containerOpen_&&!app.containerOpenPending_&&app.hud_.containerId==basketId&&
                app.hud_.containerTitle=="Reed table basket"&&app.hud_.containerItems->front().id==((4ULL<<56)|7201),
                "Displayed basket contents or server title did not reach the standalone container window");
        const auto bread=contents.containerItems.front().id;
        app.requestContainedMenu(bread);
        expect(encodeContextQuery(app.menuToken_,{9,0,0,0,bread}),"Displayed content context lost the exact contained item");
        app.runMenu(5);
        expect(encodeContextAct(5,{9,0,0,0,bread}),"Displayed content Take did not use the existing contained target");
        contents.containerItems.clear();app.handleIncoming(contents);app.syncHud();
        require(app.hud_.containerOpen&&app.hud_.containerItems->empty(),"Last Take closed or retained stale basket contents");
        app.sendContextAction(10,{6,0,0,0,bread});
        expect(encodeContextAct(10,{6,0,0,0,bread}),"Eating taken food did not use its inventory identity");
        require(app.world_.restState(app.localId_)->mode==1,"Opening, taking or eating locally woke a seated player");
        const ContextTarget cellarTarget{12,7,0,0,tableId,cellarId};
        app.sendContextAction(6,cellarTarget);
        expect(encodeContextAct(6,cellarTarget),"Opening another tabletop container reused the old surface slot");
        contents.containerId=basketId;contents.containerItems={{bread,ItemType(505)}};
        app.handleIncoming(contents);
        require(app.containerOpenPending_&&app.containerItems_.empty(),"Old basket refresh replaced the pending cellar contents");
        contents.containerId=cellarId;contents.containerLabel="Clay salt cellar";contents.containerItems={{7202,ItemType(351)}};
        app.handleIncoming(contents);app.syncHud();
        require(app.hud_.containerId==cellarId&&app.hud_.containerItems->front().id==7202,
                "Second tabletop Open failed to switch to the confirmed child");
        closed.containerId=basketId;app.handleIncoming(closed);app.syncHud();
        require(app.hud_.containerOpen&&app.hud_.containerId==cellarId,"Late close for another child closed the new container");
        closed.containerId=cellarId;app.handleIncoming(closed);app.syncHud();
        require(!app.hud_.containerOpen&&app.hud_.containerItems->empty(),"Server invalidation left tabletop contents open");
        app.handleIncoming(contents);app.syncHud();
        require(!app.hud_.containerOpen,"Unrequested contents reopened an invalidated tabletop container");
        app.sendContextAction(6,basketTarget);NetClientTest::clear(app.net_);
        rejection.text="That table slot has changed.";app.handleIncoming(rejection);
        require(!app.containerOpenPending_&&!app.hud_.inlineContainerExpanded,
                "Rejected displayed Open retained pending container UI");
        app.world_.removePlayer(app.localId_);app.localId_=0;

        WorldPick pile;pile.kind=WorldPick::Kind::Pile;pile.id=(4ULL<<56)|8100;
        const auto pileTarget=app.targetFromPick(pile);
        require(pileTarget.kind==14&&pileTarget.id==pile.id,"Pile pick lost its representative item identity");
        app.sendContextAction(6,pileTarget);
        expect(encodeContextAct(6,pileTarget),"Pile Open did not use its dedicated context target");
        const auto pileContainer=(1ULL<<63)|pile.id;
        require(app.containerOpenPending_&&app.requestedContainerId_==pileContainer&&app.hud_.inlineContainerId==0,
                "Pile Open did not request the virtual container");
        contents.containerId=pileContainer;contents.containerLabel="Pile of items";
        contents.containerItems={{pile.id,ItemType::Stick},{pile.id+1,ItemType::Rock}};
        app.handleIncoming(contents);app.syncHud();
        require(app.hud_.containerOpen&&app.hud_.containerId==pileContainer&&app.hud_.containerItems->size()==2,
                "Pile contents failed to open the normal container window");
        Incoming removed;removed.kind=Incoming::Kind::ItemRemove;removed.itemId=pile.id;
        app.handleIncoming(removed);
        contents.containerItems.erase(contents.containerItems.begin());
        app.handleIncoming(contents);app.syncHud();
        require(app.hud_.containerOpen&&app.hud_.containerId==pileContainer&&app.hud_.containerItems->size()==1,
                "Removing the pile anchor closed its live container view");
        closed.containerId=pileContainer;app.handleIncoming(closed);app.syncHud();
        require(!app.hud_.containerOpen,"Empty pile server close left its container window open");

        app.keyW_ = true;
        app.looking_ = true;
        app.repeatRequested_ = true;
        const float deathX = app.localX_, deathY = app.localY_;
        Incoming died; died.kind = Incoming::Kind::Died;
        died.death = {7200,true,"You drowned.","Swim back to shore before your stamina runs out.",""};
        app.handleIncoming(died);
        require(app.hud_.deathVisible && !app.hud_.respawnPending, "Death prompt missing");
        require(app.hud_.death.protectionSeconds==7200 && app.hud_.death.canReviveAtBody &&
            app.hud_.death.cause==died.death.cause && app.hud_.death.survivalTip==died.death.survivalTip,
            "Death explanation or protected choice was lost");
        require(!app.keyW_ && !app.looking_ && !app.repeatRequested_, "Death left input active");
        require(app.localX_ == deathX && app.localY_ == deathY, "Death teleported before OK");
        SDL_KeyboardEvent escape{}; escape.keysym.sym = SDLK_ESCAPE;
        app.keyPressed(escape);
        require(app.running_ && app.hud_.deathVisible, "Escape bypassed the death prompt");
        app.repeatLastAction();
        expect({}, "Death allowed gameplay commands");
        app.confirmRespawn(true);
        expect(encodeRespawn(true), "Revive did not request the body option");
        require(app.hud_.respawnAtBody,"Revive pending text selected the wrong destination");
        app.confirmRespawn(true);
        expect({}, "Double confirmation sent another respawn request");
        died.death.canReviveAtBody=false;died.death.unavailableReason="There is no safe footing near your body.";
        app.handleIncoming(died);
        require(!app.hud_.respawnPending && !app.hud_.death.canReviveAtBody &&
            app.hud_.death.unavailableReason==died.death.unavailableReason,"Rejected revive did not refresh the death choice");
        app.confirmRespawn(true);
        expect({},"Unavailable body revival was submitted");
        app.confirmRespawn(false);
        expect(encodeRespawn(false),"Return to spawn did not send spawn mode");
        app.confirmRespawn(false);
        expect({},"Pending spawn allowed a duplicate request");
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
