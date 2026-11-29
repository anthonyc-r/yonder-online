#include "AvatarRestPose.h"
#include "AvatarAssembly.h"
#include "WorldView.h"
#include <chrono>
#include <iostream>
#include <stdexcept>
#include <thread>

using namespace yonder;
void require(bool ok,const char* message){if(!ok)throw std::runtime_error(message);}
glm::vec3 skinPoint(const graphics::Vertex& v,const std::vector<glm::mat4>& skin) {
    glm::vec4 p(0);for(int k=0;k<4;++k)if(v.weights[k]>0)p+=skin[v.joints[k]]*glm::vec4(v.position,1)*v.weights[k];
    return glm::vec3(p);
}
int main() {
    try {
        const auto body=graphics::readYms(std::string(YONDER_ASSET_DIR)+"/player.yms");
        AvatarAssembly assembly;assembly.reset(body);
        auto garment=graphics::readYms(std::string(YONDER_ASSET_DIR)+"/worn_253.yms");
        assembly.garment(253,garment,std::vector<uint8_t>(body->indices.size()/3,0));
        EquipmentState clothes;clothes.actor=9;clothes.worn[1].id=91;clothes.worn[1].type=ItemType(253);
        for(uint8_t mode:{1,2})for(float support:mode==1?std::initializer_list<float>{.355f,.404f,.407f,.451f,.455f,.47025f,.5f,.51f}:
                                                        std::initializer_list<float>{.028f,.029f,.058f,.105f,.58f}) {
            const auto pose=makeAvatarRestPose(*body,mode,support);
            require(pose.joints.size()==24,"Rest pose lost canonical skeleton");
            const auto skin=graphics::animate(*body,"idle",0,false,&pose.joints,1);
            glm::vec3 lo(100),hi(-100);float sole=100;
            for(const auto& v:body->vertices) {
                const auto p=skinPoint(v,skin);
                require(std::isfinite(p.x)&&std::isfinite(p.y)&&std::isfinite(p.z),"Rest pose contains nonfinite vertices");
                lo=glm::min(lo,p);hi=glm::max(hi,p);
                if(v.position.y<.13f)sole=std::min(sole,p.y);
            }
            if(mode==1) {
                require(hi.y>support+.55f && hi.y<support+1.05f,"Seated torso is not upright above its seat");
                if(!(sole>-.005f && sole<.04f)) {
                    std::cerr<<"Seated support "<<support<<" sole "<<sole<<" bounds "<<lo.y<<".."<<hi.y<<'\n';
                    throw std::runtime_error("Seated feet do not meet the ground");
                }
                const auto hip=glm::vec3(skin[1]*glm::inverse(body->bones[1].inverseBind)[3]);
                const auto knee=glm::vec3(skin[2]*glm::inverse(body->bones[2].inverseBind)[3]);
                require(knee.z>hip.z+.20f,"Seated knees point through the backrest");
            } else {
                require(hi.z-lo.z>1.35f && hi.y-lo.y<.6f,"Sleeping avatar is not reclining");
                require(lo.y>support-.10f && lo.y<support+.055f,"Sleeping avatar misses its mattress");
                require(std::abs(lo.z+hi.z)<.015f,"Sleeping avatar is not centred on bedding");
                require(std::abs(sole-support)<.035f,"Sleeping heels float above their bedding");
                require(pose.eye.y>support+.08f && pose.eye.y<support+.5f,"Reclining eye height misses the head");
            }
            for(float blend:{0.f,.25f,.5f,.75f,1.f}) {
                graphics::Draw draw;draw.mesh=body;draw.object=9;
                draw.bones=graphics::animate(*body,"idle",.3f,true,&pose.joints,blend);
                for(const auto& joint:draw.bones) {
                    require(std::isfinite(glm::determinant(joint)) && std::abs(glm::determinant(joint)-1)<.02f,
                            "Rest blending scales or collapses a bone");
                }
                auto dressed=assembly.assemble(draw,&clothes);
                require(dressed.size()==2 && dressed[0].pose==dressed[1].pose,"Resting garment does not share body pose");
            }
        }
        WorldView world;world.init();
        ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.waterHeight=-100;world.applySnapshot(snapshot);
        RestState rest;rest.actor=9;rest.life=2;rest.revision=3;rest.mode=1;rest.support=51;rest.surfaceHeight=.455f;rest.yaw=3.14159265f;
        require(world.setRestState(rest),"Pre-join rest state rejected");
        world.addPlayer({9,4,4,.05f,0,"Resting player"},false);
        require(std::string(world.playerAnimation(9))=="sit","Joined seated actor selected a locomotion clip");
        require(!world.setRestState(rest),"Duplicate rest revision accepted");
        auto old=rest;old.life=1;old.revision=99;require(!world.setRestState(old),"Previous-life rest state accepted");
        auto bad=rest;bad.revision=4;bad.surfaceHeight=std::numeric_limits<float>::quiet_NaN();
        require(!world.setRestState(bad),"Nonfinite rest support accepted");
        const auto loadDeadline=std::chrono::steady_clock::now()+std::chrono::seconds(30);
        while(!world.assetsReady() && std::chrono::steady_clock::now()<loadDeadline) {
            world.tick(.016f,0);std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        require(world.assetsReady(),"Avatar asset loading timed out");
        for(int n=0;n<90;++n)world.tick(1.f/60,0);
        require(world.restViewActive(9),"Rest camera disappeared while seated");
        const auto eye=world.playerEyeOffset(9);
        require(eye.y>.9f && eye.y<1.4f,"Seated camera still uses standing eye height");
        world.playAttack(9);require(std::string(world.playerAnimation(9))=="sit","Attack overrides active rest pose");
        rest.revision=4;rest.mode=0;rest.support=0;rest.surfaceHeight=0;
        require(world.setRestState(rest)&&world.restViewActive(9),"Standing transition snapped instead of blending");
        require(glm::length(world.playerEyeOffset(9)-eye)<.001f,"Standing transition changed the camera instantly");
        for(int n=0;n<90;++n)world.tick(1.f/60,0);
        require(!world.restViewActive(9) && world.playerEyeOffset(9)==glm::vec3(0,1.52f,0),"Standing did not release camera control");
        world.addPlayer({9,4,4,.05f,0,"Local player"},true);
        world.setHeldItem(ItemType(478),true);
        CombatState combat;combat.actor=9;combat.offHand=900;world.setCombatView(combat);
        graphics::Camera camera;camera.position={16,1.6,-16};
        auto heldCount=[&]() {
            unsigned count=0;
            for(const auto& draw:world.extract(camera).draws)
                if((draw.flags & graphics::ViewModel) && !(draw.flags & (graphics::Sky|graphics::Rain)))++count;
            return count;
        };
        require(heldCount()==2,"Standing player lost equipped hand models");
        rest.life=3;rest.revision=1;rest.mode=2;rest.support=52;rest.surfaceHeight=.058f;
        require(world.setRestState(rest),"New-life rest state rejected");
        require(heldCount()==0,"Resting player kept floating hand equipment");
        world.removePlayer(9);
        require(!world.restState(9),"Departed player's rest state retained");
        require(world.setRestState(rest),"Rest state reload rejected");world.applySnapshot(snapshot);
        require(!world.restState(9),"Snapshot retained stale rest state");
        world.shutdown();std::cout<<"Rest poses, clothing, contacts, state ordering and camera transitions passed\n";
    } catch(const std::exception& error){std::cerr<<error.what()<<'\n';return 1;}
}
