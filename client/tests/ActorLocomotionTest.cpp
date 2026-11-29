#include "ActorLocomotion.h"
#include <cstdlib>
#include <iostream>
#include <limits>
using namespace yonder;
static void require(bool ok, const char* message) { if (!ok) { std::cerr << message << '\n'; std::abort(); } }
static void near(float a, float b, const char* message) { require(std::abs(a-b)<.0001f,message); }
int main() {
    for (uint16_t type : {0,119,121,146,148,150,152,174,398,400,402}) {
        const float stride=actorStrideMetres(type);
        ActorLocomotion slow,fast;
        for(int i=0;i<60;++i) {slow.travel(stride*.75f/60);slow.tick(1.f/30,stride);}
        for(int i=0;i<120;++i) {fast.travel(stride*.75f/120);fast.tick(1.f/120,stride);}
        near(slow.phase,.75f,"Slow actor gait lost distance");
        near(fast.phase,slow.phase,"Cadence depends on frame rate or wall time");
        near(slow.weight,1,"Continuous motion failed to settle into gait");
        const float stopped=fast.phase;
        fast.tick(.08f,stride);
        require(!fast.moving && fast.weight>0 && fast.weight<1,"Stopping does not blend");
        near(fast.phase,stopped,"Stopping invented a footstep");
        fast.tick(.08f,stride);
        near(fast.weight,0,"Idle blend failed to settle");
        fast.travel(stride*.1f);fast.tick(.06f,stride);
        near(fast.phase,.85f,"Resuming reset the gait phase");
        near(fast.weight,.5f,"Starting locomotion snapped its pose");
        fast.travel(stride*.1f);fast.tick(0,stride);fast.tick(.1f,stride);
        near(fast.phase,.95f,"Zero-time asset ticks consumed movement");
        fast.reset(42);
        near(fast.phase,0,"Teleport retained gait phase");
        near(fast.weight,0,"Teleport retained gait blending");
        require(!fast.moving && !fast.pendingMetres,"Teleport retained movement");
    }
    {
        ActorLocomotion reference;
        for(int frames:{1,30,60,144}) {
            ActorLocomotion actor;
            for(float metresPerSecond:{4.3f,3.2f,1.4f,0.f,4.3f})
                for(int frame=0;frame<frames;++frame) {
                    actor.travel(metresPerSecond/frames);
                    actor.tick(1.f/frames,1.50f,3.01f);
                }
            if(frames==1)reference=actor;
            else near(actor.phase,reference.phase,"Walk/run transition cadence depends on frame rate");
        }
        ActorLocomotion running;
        running.travel(4);running.tick(1,1.50f,3.01f);
        const float integrated=4*(.16f*std::log(3.01f/1.50f)/(3.01f-1.50f)+.84f/3.01f);
        near(running.phase,std::fmod(integrated,1.f),"Run blend does not integrate foot travel");
        near(running.runWeight,1,"Fast player did not reach running");
        running.tick(.08f,1.50f,3.01f);
        near(running.runWeight,1,"Stopping changed the planted run pose into a walk");
    }
    {
        ActorLocomotion actor;
        actor.travel(-1);actor.travel(std::numeric_limits<float>::infinity());
        actor.travel(std::numeric_limits<float>::quiet_NaN());
        near(actor.pendingMetres,0,"Invalid distance corrupted locomotion");
        actor.travel(.150f);
        for(float dt:{-1.f,0.f,std::numeric_limits<float>::infinity(),std::numeric_limits<float>::quiet_NaN()})
            actor.tick(dt,1.50f);
        near(actor.pendingMetres,.150f,"Invalid frame delta consumed travel");
        actor.tick(.1f,1.50f);
        near(actor.phase,.1f,"Valid frame did not recover after invalid delta");
        actor.travel(.150f);actor.tick(.1f,0);
        near(actor.phase,.1f,"Invalid stride corrupted locomotion phase");
    }
    // Use the shipped per-species calibrations: small animals must transition
    // well below human running speed instead of accelerating a tiny walk cycle.
    for(uint16_t type:{119,121,146,148,150,152,174,398,400,402}) {
        const float walk=actorStrideMetres(type),run=actorRunStrideMetres(type);
        const float start=actorRunStartMetresPerSecond(type),full=actorRunFullMetresPerSecond(type);
        require(walk>0 && run>walk && start>0 && full>start,"Invalid species gait calibration");
        ActorLocomotion reference;
        for(int frames:{1,30,60,144}) {
            ActorLocomotion actor;
            for(float speed:{start*.7f,full+.5f,start+(full-start)*.3f,0.f,full+1.f})
                for(int frame=0;frame<frames;++frame) {
                    actor.travel(speed/frames);
                    actor.tick(1.f/frames,walk,run,start,full);
                }
            if(frames==1)reference=actor;
            else near(actor.phase,reference.phase,"Species gait changes footfall phase with frame rate");
        }
        ActorLocomotion actor;
        actor.travel(start*.7f);actor.tick(1,walk,run,start,full);
        near(actor.runWeight,0,"Animal runs below its walk threshold");
        actor.travel(full+.5f);actor.tick(1,walk,run,start,full);
        near(actor.runWeight,1,"Animal still walks at pursuit speed");
    }
    std::cout << "Actor distance, cadence, transitions and discontinuities passed\n";
}
