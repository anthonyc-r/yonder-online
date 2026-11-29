#include "LocalMovement.h"
#include "Diving.h"
#include "MovementCollision.h"
#include <cstdlib>
#include <iostream>

static void check(bool ok,int line) { if(!ok) {std::cerr<<"LocalMovementTest line "<<line<<'\n';std::abort();} }
#define require(x) check((x),__LINE__)
using namespace yonder;
static auto open = [](MovePosition,MovePosition next) {return next;};
static bool near(float a,float b) {return std::abs(a-b)<.0001f;}
int main() {
    LocalMovement move; move.reset(10,10,0);
    move.input(0,0,1,0,.5f);
    require(near(move.sample(.016,.016f,open).y,10.008f)); // Before any server reply.
    require(near(move.sample(.1,.084f,open).y,10.05f));
    move.input(.1,0,0,0,.5f);
    require(near(move.sample(.2,.1f,open).y,10.05f)); // Release stops prediction immediately.
    move.acknowledge(1,10,10.025f,.05);
    require(near(move.sample(.2,0,open).y,10.05f)); // Replays only movement before release.
    move.acknowledge(0,0,0,0); // Stale sequence cannot rewind authority.
    require(near(move.sample(.2,0,open).y,10.05f));
    move.acknowledge(2,10,10.06f,.1); // Stop acknowledgement settles final authority.
    require(near(move.sample(1,1,open).y,10.06f));
    // Starting after a long idle is still immediate.
    move.input(5,0,1,0,.5f);
    require(near(move.sample(5.1,.1f,open).y,10.11f));
    require(near(move.sample(6,.9f,open).y,10.435f)); // Speculation bounded to 750 ms.
    require(near(move.sample(10,4,open).y,10.435f));
    move.reset(20,20,10); // Respawn/reconnect discards all old input and offsets.
    require(near(move.sample(11,1,open).y,20));
    move.input(11,0,1,1,.25f); // Exhausted and diagonal match the server (normalized).
    auto diagonal=move.sample(11.1,.1f,open);
    require(near(diagonal.x,20.f+.025f/std::sqrt(2.f)) && near(diagonal.y,20.f+.025f/std::sqrt(2.f)));
    require(newerMove(0,0xffffffffu) && !newerMove(0xffffffffu,0) && !newerMove(1,1));
    move.acknowledge(0xffffffffu,30,30,11.1);
    require(near(move.sample(11.1,0,open).x,30)); // Large corrections snap.
    move.acknowledge(0,30.01f,30.01f,11.2);
    require(std::abs(move.sample(12,1,open).x-(30.01f+.1875f/std::sqrt(2.f)))<.025f);

    auto wall=[](bool vertical,int x,int y) {return vertical && x==1 && y==0;};
    auto collide=[&](MovePosition old,MovePosition next) {return sweepMovement(old,next,wall);};
    const auto slide=collide({.8f,.5f},{1.2f,.6f});
    require(slide.x<.941f && slide.x>=.8f && near(slide.y,.6f));
    const auto reverse=collide({1.2f,.5f},{.8f,.5f});
    require(reverse.x>1.059f);
    move.reset(.8f,.5f,0); move.input(0,1.570796327f,1,0,2.f);
    require(move.sample(.25,.25f,collide).x<=.941f);
    require(movementTreeBlocks({.8f,.5f},{.9f,.5f},1,.5f,128));
    require(!movementTreeBlocks({.9f,.5f},{.8f,.5f},1,.5f,128));
    RenderPart door; door.type=80; door.targetKind=2; door.targetEdge=1;
    door.targetX=10;door.targetY=11;door.yaw=1.570796327f;
    require(movementSection(door)==movementEdge(true,10,11));
    door.sy=.9f; require(!movementSection(door)); // Unfinished construction.
    door.sy=1;door.yaw+=1.570796327f;require(!movementSection(door)); // Open gate.
    door.yaw=1.570796327f;door.targetKind=4;require(!movementSection(door));
    for(uint8_t type : {212,213,214}) {
        RenderPart hedge;hedge.type=type;hedge.targetKind=2;hedge.targetX=10;hedge.targetY=11;
        hedge.sy=.3f;require(!movementSection(hedge));
        hedge.sy=1;require(movementSection(hedge)==movementEdge(false,10,11));
        hedge.g=.75f;hedge.b=.6f;require(movementSection(hedge).has_value());
    }
    for(uint16_t type : {410,411,412,413,414}) {
        RenderPart camp;camp.type=type;camp.targetKind=2;camp.targetX=10;camp.targetY=11;
        camp.sy=.75f;require(!movementSection(camp));
        camp.sy=1;require(movementSection(camp)==movementEdge(false,10,11));
        camp.yaw=1.570796327f;require(!movementSection(camp));
    }
    // Corrections converge during continuous walking instead of accumulating drift.
    move.reset(0,0,0);move.input(0,0,1,0,.5f);
    for(int i=1;i<=40;++i) {
        const double sent=i*.05, received=sent+.1;
        move.acknowledge(uint32_t(i),0,float(sent*.5),sent);
        const auto p=move.sample(received,.05f,open);
        require(std::abs(p.y-float(received*.5))<.01f);
    }
    // A live server speed change updates held input without replaying older
    // movement at the new rate. Matching acknowledgements do not pull it back.
    move.reset(0,0,0);move.input(0,0,1,0,.5f);
    require(near(move.sample(.1,.1f,open).y,.05f));
    move.input(.1,0,1,0,2.5f);
    require(near(move.sample(.2,.1f,open).y,.30f));
    move.acknowledge(1,0,.175f,.15);
    require(near(move.sample(.2,0,open).y,.30f));
    move.input(.2,0,1,0,.5f);
    require(near(move.sample(.3,.1f,open).y,.35f));
    move.acknowledge(2,0,.35f,.3);
    require(near(move.sample(.3,0,open).y,.35f));

    // A 450 ms network delay at a 10 Hz acknowledgement cadence must not
    // repeatedly exhaust prediction. Include a 200 ms gap in returned ACKs.
    move.reset(0,0,0);move.input(0,0,1,0,.5f);
    float previous=0;
    for(int frame=1;frame<=180;++frame) {
        const double now=frame/60.;
        if(frame>=33 && (frame-33)%6==0 && frame!=69 && frame!=75) {
            const double sent=now-.45;
            move.acknowledge(uint32_t(frame),0,float(sent*.5),sent);
        }
        const auto p=move.sample(now,1.f/60,open);
        require(near(p.y-previous,.5f/60));
        previous=p.y;
    }
    // A small backwards correction may slow walking by at most 25%, never
    // turn a walking frame into a pause. Idle then settles all remaining error.
    move.reset(0,0,0);move.input(0,0,1,0,.5f);
    previous=move.sample(.2,.2f,open).y;
    move.acknowledge(1,0,.025f,.2); // 30 cm behind the predicted position.
    for(int frame=1;frame<=60;++frame) {
        const double now=.2+frame/60.;
        if(frame%6==0) move.acknowledge(uint32_t(frame+1),0,float(now*.5-.075),now);
        const auto p=move.sample(now,1.f/60,open);
        require(p.y-previous>=.5f*.75f/60-.0001f);
        previous=p.y;
    }
    require(near(previous,1.2f*.5f-.075f+.025f));
    move.input(1.2,0,0,0,.5f);
    move.acknowledge(100,0,.525f,1.2);
    require(near(move.sample(2.2,1,open).y,.525f));
    // Local collision remains binding throughout the longer prediction window.
    move.reset(.8f,.5f,0);move.input(0,1.570796327f,1,0,2.f);
    require(move.sample(.7,.7f,collide).x<=.941f);
    // Terrain speed belongs to input replay, never to reconciliation offsets.
    // A 25 ms server sampling phase must not move the camera at zero frame dt.
    auto slow=[](MovePosition a,MovePosition b) {
        return MovePosition{a.x+(b.x-a.x)*.5f,a.y+(b.y-a.y)*.5f,b.z};
    };
    move.reset(0,0,0);move.input(0,0,1,0,.5f);
    const auto beforeAck=move.sample(.3,0,slow,open);
    move.acknowledge(1,0,.05625f,.2);
    require(near(move.sample(.3,0,slow,open).y,beforeAck.y));
    // 60 FPS walking with 10 Hz replies and a varying 0-15 ms server tick
    // phase stays at a steady 1 m/s on this half-speed surface.
    move.reset(0,0,0);move.input(0,0,1,0,.5f);previous=0;
    for(int frame=1;frame<=180;++frame) {
        const double now=frame/60.;
        if(frame>=9 && (frame-9)%6==0) {
            const double sent=now-.05,phase=(frame%4)*.005;
            move.acknowledge(uint32_t(frame),0,float((sent+phase)*.25),sent);
        }
        const auto p=move.sample(now,1.f/60,slow,open);
        require(near(p.y-previous,.25f/60));
        previous=p.y;
    }
    // Separating speed from correction still runs the collision constraint.
    move.reset(.93f,.5f,0);move.input(0,1.570796327f,1,0,.5f);
    move.acknowledge(1,.90f,.5f,0);
    require(move.sample(.1,0,slow,collide).x<=.941f);
    // Vertical-only input starts immediately, stops on release, and uses metres.
    move.reset(10,10,0,.05f); move.input(0,0,0,0,.5f,-127);
    auto dive=move.sample(.25,.25f,open);
    require(near(dive.x,10) && near(dive.y,10) && near(dive.z,-.45f));
    move.input(.25,0,0,0,.5f,0);
    require(near(move.sample(.5,.25f,open).z,-.45f));
    move.acknowledge(1,10,10,.5,-.5f);
    require(near(move.sample(1.5,1.f,open).z,-.5f));
    move.reset(0,0,0,0);move.input(0,0,1,1,.5f,-127);
    dive=move.sample(.5,.5f,open);
    require(near(std::sqrt(dive.x*dive.x*16+dive.y*dive.y*16+dive.z*dive.z),1.f));
    require(near(move.sample(10,1.f,open).z,-1.5f/std::sqrt(3.f))); // Bounded stale input.
    auto seabed=[](MovePosition,MovePosition p){p.z=swimFloor(p.z,-2,0);return p;};
    move.reset(0,0,0,-1.4f);move.input(0,0,0,0,.5f,-127);
    require(near(move.sample(.5,.5f,seabed).z,-1.45f));
    move.reset(0,0,0,-.2f);move.input(0,0,0,0,.5f,127);
    require(near(move.sample(.5,.5f,seabed).z,.05f));
    require(swimVerticalIntent(-1,1,false,false)<0);
    require(swimVerticalIntent(1,1,false,false)>0);
    require(swimVerticalIntent(-.05f,1,false,false)==0);
    require(swimVerticalIntent(1,0,false,false)==0);
    require(swimVerticalIntent(-1,1,true,false)==127);
    require(swimVerticalIntent(1,1,false,true)==-127);
    require(swimVerticalIntent(1,1,true,true)==0);
    require(near(swimmingEfficiency(1),1) && near(swimmingEfficiency(100),20));
    require(near(swimmingEfficiency(50.5f),10.5f));
    require(near(swimmingEfficiency(-100),1) && near(swimmingEfficiency(200),20));
    std::cout<<"PASS immediate movement, delayed/stale/wrapped acknowledgements, stop, bounded replay, reset, speed, walls and trees\n";
}
