#include "LocalMovement.h"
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
    require(near(move.sample(6,.9f,open).y,10.185f)); // Speculation bounded to 250 ms.
    require(near(move.sample(10,4,open).y,10.185f));
    move.reset(20,20,10); // Respawn/reconnect discards all old input and offsets.
    require(near(move.sample(11,1,open).y,20));
    move.input(11,0,1,1,.25f); // Exhausted and diagonal match the server (normalized).
    auto diagonal=move.sample(11.1,.1f,open);
    require(near(diagonal.x,20.f+.025f/std::sqrt(2.f)) && near(diagonal.y,20.f+.025f/std::sqrt(2.f)));
    require(newerMove(0,0xffffffffu) && !newerMove(0xffffffffu,0) && !newerMove(1,1));
    move.acknowledge(0xffffffffu,30,30,11.1);
    require(near(move.sample(11.1,0,open).x,30)); // Large corrections snap.
    move.acknowledge(0,30.01f,30.01f,11.2);
    require(near(move.sample(12,1,open).x,30.01f+.0625f/std::sqrt(2.f)));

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
    // Corrections converge during continuous walking instead of accumulating drift.
    move.reset(0,0,0);move.input(0,0,1,0,.5f);
    for(int i=1;i<=40;++i) {
        const double sent=i*.05, received=sent+.1;
        move.acknowledge(uint32_t(i),0,float(sent*.5),sent);
        const auto p=move.sample(received,.05f,open);
        require(std::abs(p.y-float(received*.5))<.01f);
    }
    std::cout<<"PASS immediate movement, delayed/stale/wrapped acknowledgements, stop, bounded replay, reset, speed, walls and trees\n";
}
