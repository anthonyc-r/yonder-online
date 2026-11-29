#include "ClientApp.h"
#include <sys/socket.h>
#include <unistd.h>
#include <cmath>
#include <iostream>
#include <stdexcept>

static void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}
static bool near(float a, float b) { return std::abs(a-b)<.0001f; }

namespace yonder {
struct NetClientTest {
    static void attach(NetClient& net, int socket) {
        net.sock_=socket;
        net.commandReady_=true;
    }
    static MoveIntent intent(const NetClient& net) { return net.heldMove_; }
};
}

struct ClientMountedControlsCheck {
    ClientApp app{"localhost",4000,"fixture","fixture"};
    static constexpr yonder::EntityId horse=(uint64_t(5)<<56)|17;

    ClientMountedControlsCheck() {
        using namespace yonder;
        int sockets[2];
        require(socketpair(AF_UNIX,SOCK_STREAM,0,sockets)==0,"socketpair failed");
        NetClientTest::attach(app.net_,sockets[0]);
        ::close(sockets[1]);
        app.loggedIn_=true;app.localId_=77;
        // The world supplies the avatar pose fallback used by the riding
        // camera. This initializes assets without creating a renderer.
        app.world_.init();
        ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.chunkSize=32;
        app.world_.applySnapshot(snapshot);
        ChunkData chunk;chunk.tileW=chunk.tileH=32;
        chunk.corners.resize(33*33,{10,Material::Grass});app.world_.applyChunk(chunk);
        app.localX_=app.authX_=10;app.localY_=app.authY_=10;app.localZ_=app.authZ_=1.05f;
        app.authYaw_=.4f;app.camYaw_=1.6f;app.camPitch_=-.2f;
        app.locomotion_.walkSpeed=8;
        app.world_.addPlayer({77,10,10,1.05f,.4f,"Rider"},true);
        resetHistory();
    }
    ~ClientMountedControlsCheck() { app.world_.shutdown(); }
    void resetHistory() {
        app.localMovement_.reset(app.authX_,app.authY_,yonder::movementNow(),app.authZ_);
    }
    void equipment(yonder::EntityId mount, uint64_t revision, uint64_t life=1,
                   yonder::EntityId actor=77) {
        yonder::Incoming msg;msg.kind=yonder::Incoming::Kind::Equipment;
        msg.equipment.actor=actor;msg.equipment.life=life;msg.equipment.revision=revision;
        msg.equipment.mount=mount;app.handleIncoming(msg);
    }
    void key(SDL_Keycode code, bool down) {
        SDL_KeyboardEvent event{};event.keysym.sym=code;
        if(down)app.keyPressed(event);else app.keyReleased(event);
    }
    yonder::MoveIntent intent() const { return yonder::NetClientTest::intent(app.net_); }
    yonder::MovePosition predicted() {
        return app.localMovement_.project(yonder::movementNow()+.2,
            [](yonder::MovePosition, yonder::MovePosition next) { return next; });
    }
    void stationary(const char* message) {
        const auto p=predicted();
        require(near(p.x,app.authX_) && near(p.y,app.authY_) && near(p.z,app.authZ_),message);
    }
    void direction(int forward, const char* message) {
        const auto p=predicted();const float x=p.x-app.authX_,y=p.y-app.authY_;
        const float along=x*std::sin(app.localYaw_)+y*std::cos(app.localYaw_);
        const float sideways=x*std::cos(app.localYaw_)-y*std::sin(app.localYaw_);
        require(along*forward>.05f && std::abs(sideways)<.001f,message);
    }
    void run() {
        // Mounting discards previous walking strafe prediction and adopts the
        // authoritative facing, even when the camera looks elsewhere.
        key(SDLK_d,true);
        require(intent().strafe==1 && near(intent().yaw,app.camYaw_),"On-foot strafe fixture failed");
        const double walkingAt=yonder::movementNow()-.1;
        app.localMovement_.reset(app.authX_,app.authY_,walkingAt,app.authZ_);
        app.localMovement_.input(walkingAt,app.camYaw_,0,1,2);
        equipment(horse,1);
        require(near(app.localYaw_,.4f) && near(intent().yaw,.4f) && !intent().strafe,
                "Mount did not adopt authoritative heading and remove strafe");
        stationary("Mount retained walking strafe history");
        app.tickLocalMove(.1f);
        require(near(app.localYaw_,.55f) && !intent().forward && !intent().strafe,
                "Mounted D did not turn in place through the normal movement tick");
        require(near(app.camera_.yaw,1.6f) && near(app.camera_.pitch,-.2f),
                "Steering rotated the viewing camera");
        stationary("Turn-only mounted input translated the rider");
        app.syncMovementInput(-1);
        require(near(app.localYaw_,.55f),"Negative elapsed time reversed steering");
        app.syncMovementInput(10);
        require(near(app.localYaw_,.7f),"Long frame exceeded the steering time cap");
        key(SDLK_a,true);app.syncMovementInput(.1f);
        require(near(app.localYaw_,.7f),"Opposing steering keys did not cancel");
        key(SDLK_d,false);app.syncMovementInput(.1f);
        require(near(app.localYaw_,.55f),"Mounted A did not turn left");
        key(SDLK_a,false);

        // Forward and reverse travel follow horse heading, never the camera.
        for(int forward:{1,-1}) {
            app.stopMovementInput();resetHistory();
            key(forward>0?SDLK_w:SDLK_s,true);key(SDLK_d,true);
            app.syncMovementInput(.1f);
            require(intent().forward==forward && !intent().strafe && !intent().vertical &&
                    near(intent().yaw,app.localYaw_),"Steering lost forward/reverse movement");
            resetHistory();app.syncMovementInput();direction(forward,"Mounted prediction followed the camera or strafed");
        }
        app.stopMovementInput();resetHistory();key(SDLK_w,true);
        const float heading=app.localYaw_;
        app.looking_=true;
        SDL_MouseMotionEvent mouse{};mouse.xrel=100;mouse.yrel=-40;
        app.mouseMoved(mouse);app.updateCamera();
        require(near(app.camYaw_,2.1f) && near(app.camPitch_,0) && near(app.camera_.yaw,2.1f),
                "Mounted freelook did not move the camera");
        require(near(app.localYaw_,heading) && near(intent().yaw,heading) && intent().forward==1 && !intent().strafe,
                "Mounted freelook redirected outgoing movement");
        direction(1,"Mounted freelook redirected predicted movement");
        app.looking_=false;

        // Actual A/D events keep toggled riding movement active. Releasing a
        // steering key stops rotation without cancelling that movement.
        app.stopMovementInput();key(SDLK_x,true);
        for(SDL_Keycode turn:{SDLK_a,SDLK_d}) {
            const float before=app.localYaw_;
            key(turn,true);app.syncMovementInput(.1f);
            require(app.autoWalk_ && intent().forward==1 && !intent().strafe && !near(app.localYaw_,before),
                    "Mounted steering cancelled auto-walk");
            key(turn,false);const float stopped=app.localYaw_;app.syncMovementInput(.1f);
            require(near(app.localYaw_,stopped) && intent().forward==1,"Released steering kept turning");
        }

        // Every UI blocker suppresses both travel and rotation, including
        // keys that were already held before the UI opened.
        app.stopMovementInput();
        bool* blockers[]={&app.loading_,&app.loginVisible_,&app.hud_.quitConfirmationOpen,
                          &app.chatFocus_,&app.hud_.deathVisible,&ImGui::GetIO().WantTextInput};
        for(bool* blocked:blockers) {
            app.keyW_=app.keyD_=true;resetHistory();const float before=app.localYaw_;
            *blocked=true;app.syncMovementInput(.1f);
            require(near(app.localYaw_,before) && !intent().forward && !intent().strafe,
                    "Blocked UI allowed mounted movement or steering");
            stationary("Blocked UI kept predicting mounted travel");
            key(SDLK_w,false);key(SDLK_d,false);*blocked=false;
            app.syncMovementInput(.1f);
            require(!app.keyW_ && !app.keyD_ && near(app.localYaw_,before),
                    "Key release during blocked UI left mounted input stuck");
        }
        key(SDLK_w,true);key(SDLK_d,true);app.releaseMovementKeys();app.syncMovementInput(.1f);
        require(!intent().forward && !intent().strafe && !app.keyD_,"Focus release left riding input held");
        app.autoWalk_=true;key(SDLK_d,true);app.releaseMovementKeys();
        const float released=app.localYaw_;app.syncMovementInput(.1f);
        require(app.autoWalk_ && intent().forward==1 && near(app.localYaw_,released),
                "Focus release failed to preserve auto-walk while releasing steering");
        app.stopMovementInput();

        // Accepted same-mount updates preserve steering. Old/duplicate or
        // remote equipment cannot rotate or dismount the local horse.
        app.authYaw_=-.8f;
        equipment(horse,2);equipment(0,1);equipment(0,2);equipment(0,999,0);equipment(0,99,1,88);
        require(app.hud_.equipment.mount==horse && near(app.localYaw_,released),
                "Unrelated or stale equipment reset mounted heading");
        equipment(horse+1,3);
        require(near(app.localYaw_,-.8f),"Changing horses did not adopt authoritative heading");
        equipment(0,4);
        require(!app.hud_.equipment.mount && near(app.localYaw_,app.camYaw_),
                "Dismount did not restore camera-facing controls");
        equipment(horse,3);
        require(!app.hud_.equipment.mount,"Stale equipment remounted the player");
        key(SDLK_x,true);key(SDLK_d,true);
        require(!app.autoWalk_ && intent().strafe==1 && near(intent().yaw,app.camYaw_),
                "Dismount did not restore walking strafe and auto-walk cancellation");
        app.looking_=true;mouse.xrel=20;mouse.yrel=0;app.mouseMoved(mouse);
        require(near(intent().yaw,app.camYaw_) && near(app.localYaw_,app.camYaw_) && intent().strafe==1,
                "On-foot mouse look did not restore movement facing");
        app.stopMovementInput();
        equipment(horse,1,2);
        require(app.hud_.equipment.mount==horse && near(app.localYaw_,app.authYaw_),
                "New-life mount update was rejected because its revision was lower");
    }
};

int main() {
    SDL_setenv("SDL_VIDEODRIVER","dummy",1);
    if(SDL_Init(SDL_INIT_VIDEO)!=0) {std::cerr<<SDL_GetError()<<'\n';return 1;}
    ImGui::CreateContext();
    try {
        ClientMountedControlsCheck().run();
        ImGui::DestroyContext();SDL_Quit();
        std::cout<<"Mounted steering, freelook, prediction, equipment ordering and input guards passed\n";
        return 0;
    } catch(const std::exception& error) {
        ImGui::DestroyContext();SDL_Quit();std::cerr<<error.what()<<'\n';return 1;
    }
}
