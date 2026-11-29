#include "WorldView.h"
#include <chrono>
#include <iostream>
#include <stdexcept>
#include <thread>

using namespace yonder;
static void require(bool value,const char* message) {if(!value)throw std::runtime_error(message);}
static glm::vec3 jointPoint(const graphics::Mesh& mesh,const std::vector<glm::mat4>& skin,int joint) {
    return glm::vec3(skin[joint]*glm::inverse(mesh.bones[joint].inverseBind)[3]);
}
int main() {
    try {
        const auto body=graphics::readYms(std::string(YONDER_ASSET_DIR)+"/player.yms");
        for(float surface:{1.1f,1.37f,1.65f}) {
            const auto pose=makeAvatarRestPose(*body,3,surface);
            require(pose.joints.size()==24,"Riding pose lost its avatar skeleton");
            const auto skin=graphics::animate(*body,"idle",0,false,&pose.joints,1);
            const auto hip=jointPoint(*body,skin,0);
            const auto left=jointPoint(*body,skin,3),right=jointPoint(*body,skin,7);
            require(hip.y>surface && hip.y<surface+.25f,"Rider hips miss the horse's back");
            require(left.x>.25f && right.x<-.25f,"Rider feet do not straddle the horse");
            require(left.y>surface-.75f && left.y<surface-.4f,"Rider feet reach for terrain instead of hanging beside horse");
            require(pose.eye.y>surface+.6f && pose.eye.y<surface+1.f,"Riding camera misses the rider's head");
            for(const auto& bone:skin)
                require(std::isfinite(glm::determinant(bone)) && std::abs(glm::determinant(bone)-1.f)<.02f,
                        "Riding pose collapses or scales a bone");
        }
        WorldView world;world.init();
        ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.chunkSize=32;snapshot.waterHeight=0;
        world.applySnapshot(snapshot);
        ChunkData chunk;chunk.tileW=chunk.tileH=32;chunk.corners.resize(33*33,{10,Material::Grass});world.applyChunk(chunk);
        const auto deadline=std::chrono::steady_clock::now()+std::chrono::seconds(30);
        while(!world.assetsReady() && std::chrono::steady_clock::now()<deadline) {
            world.tick(.016f,0);std::this_thread::sleep_for(std::chrono::milliseconds(5));
        }
        require(world.assetsReady(),"Horse and avatar assets did not load");
        constexpr EntityId horseId=(uint64_t(5)<<56)|17;
        GroundItem horse;horse.id=horseId;horse.type=ItemType(150);horse.tileX=horse.tileY=4;horse.ox=horse.oy=.5f;
        RenderPart part;part.type=150;part.sx=part.sy=part.sz=1;horse.renderParts={part};world.spawnItem(horse);
        world.addPlayer({9,4.5f,4.5f,1.05f,0,"Rider"},true);
        EquipmentState equipment;equipment.actor=9;equipment.life=1;equipment.revision=1;equipment.mount=horseId;
        require(world.setEquipment(equipment) && world.mountedHorse(9)==horseId,"Mount equipment was not applied");
        require(std::string(world.playerAnimation(9))=="ride","Mounted rider uses walking animation");
        require(world.playerEyeOffset(9).y>1.95f,"Mounted camera stayed at walking eye height");
        world.updateLocalPlayerPose(9,6,6,1.05f,.7f);
        graphics::Camera camera;camera.position={24,4,-21};
        const auto scene=world.extract(camera);
        bool foundHorse=false,foundRider=false;
        for(const auto& draw:scene.draws) {
            if(draw.object==horseId) {
                foundHorse=true;
                require(std::abs(draw.position.x-24)<.001 && std::abs(draw.position.z+24)<.001,
                        "Horse trails behind the rider's predicted position");
                require(std::abs(draw.position.y-1)<.001,"Horse does not share its rider's terrain footing");
            }
            if(draw.object==9)foundRider=true;
        }
        require(foundHorse && foundRider,"Mounted scene lost horse or rider");
        graphics::Ray ray;ray.origin={24,4,-24};ray.direction={0,-1,0};
        const auto target=world.pick(ray,6,6);
        require(target.kind==WorldPick::Kind::Item && target.id==horseId,"Mounted horse cannot be selected to dismount");
        const auto barebackEye=world.playerEyeOffset(9);
        RenderPart saddle;saddle.type=541;saddle.y=1.41f;
        RenderPart blanket;blanket.type=543;blanket.y=1.35f;
        RenderPart bridle;bridle.type=542;bridle.y=1.55f;bridle.z=-1.02f;
        horse.renderParts={part,blanket,saddle,bridle};world.spawnItem(horse);
        require(world.playerEyeOffset(9).y>barebackEye.y+.24f,"Rider is embedded in a fitted saddle");
        size_t horseParts=0;bool fittedBridle=false;
        for(const auto& draw:world.extract(camera).draws)if(draw.object==horseId) {
            ++horseParts;
            if(draw.objectPart==3) {
                const auto expected=glm::angleAxis(3.14159265f-.7f,glm::vec3(0,1,0))*glm::vec3(0,1.55f,1.02f);
                require(glm::length(draw.position-glm::dvec3(24+expected.x,1+expected.y,-24+expected.z))<.001,
                        "Horse tack offsets do not rotate with mounted facing");
                fittedBridle=true;
            }
        }
        require(horseParts==4 && fittedBridle,"Fitted tack is missing from the horse's scene");
        LocomotionState locomotion;locomotion.walkSpeed=7;locomotion.exhaustedSpeed=7;
        auto predict=[&](MovePosition a,MovePosition b) {return world.predictMove(a,b,1.05f,locomotion,false,0,true,true);};
        require(predict({6,6,1.05f},{6.2f,6,1.05f}).x>6.19f,"Horse cannot move over dry level terrain");
        for(int y=8;y<=9;++y)for(int x=8;x<=9;++x)world.setCorner(x,y,-5,Material::Grass);
        const auto wet=predict({8.2f,8.5f,1.05f},{8.3f,8.5f,1.05f});
        require(wet.x==8.2f,"Horse prediction enters shallow water");
        for(int y=10;y<=11;++y) {world.setCorner(10,y,10,Material::Grass);world.setCorner(11,y,40,Material::Grass);}
        require(predict({10.2f,10.5f,1.05f},{10.3f,10.5f,1.05f}).x==10.2f,"Horse prediction enters a climbing slope");
        GroundItem mine;mine.id=99;mine.type=ItemType(88);mine.tileX=mine.tileY=12;
        mine.mine.present=true;mine.mine.entrance=true;mine.mine.status=1;world.spawnItem(mine);
        require(predict({11.9f,12.5f,1.05f},{12.1f,12.5f,1.05f}).x==11.9f,"Horse prediction enters a mine opening");
        equipment.revision=2;equipment.mount=0;require(world.setEquipment(equipment),"Dismount equipment rejected");
        require(!world.mountedHorse(9) && world.playerEyeOffset(9)==glm::vec3(0,1.52f,0),"Dismount did not restore walking view");
        equipment.revision=1;equipment.mount=horseId;require(!world.setEquipment(equipment),"Stale mount update remounted player");
        world.shutdown();
        std::cout<<"Riding pose, camera, selection, prediction and mount ordering passed\n";
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
