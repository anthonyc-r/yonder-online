#include "WorldView.h"
#include "LightSources.h"
#include <chrono>
#include <thread>
#include <iostream>
#include <stdexcept>

using namespace yonder;
static void require(bool condition,const char* message) {
    if(!condition) throw std::runtime_error(message);
}
int main() {
    try {
        WorldView world;world.init();
        ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.chunkSize=32;snapshot.waterHeight=-100;
        world.applySnapshot(snapshot);
        auto until=std::chrono::steady_clock::now()+std::chrono::seconds(10);
        while(!world.assetsReady() && std::chrono::steady_clock::now()<until) {
            world.tick(.001f);std::this_thread::sleep_for(std::chrono::milliseconds(1));
        }
        require(world.assetsReady(),"Surface lighting assets failed to load");
        graphics::Camera camera;camera.position={42,2,-42};
        auto flameCount=[](const graphics::Scene& scene) {
            unsigned count=0;
            for(const auto& draw:scene.draws)if(draw.flags & graphics::Flame)++count;
            return count;
        };
        {
            GroundItem candle;candle.id=100;candle.type=ItemType(133);
            candle.tileX=candle.tileY=10;candle.lightSeconds=2;world.spawnItem(candle);
            const auto nearby=world.extract(camera);
            require(flameCount(nearby)==1 && nearby.lights.size()==1,"Placed candle fixture did not light");
            const auto light=nearby.lights.front();
            glm::dvec3 wick;
            for(const auto& draw:nearby.draws)if(draw.flags & graphics::Flame)wick=draw.position;
            // The candle's six-metre illumination radius must not also hide
            // its flame or lit surroundings from an observer farther away.
            auto distant=camera;
            for(double distance : {15.9,16.1,40.0,120.0}) {
                distant.position=wick+glm::dvec3(distance,0,0);
                const auto scene=world.extract(distant);
                require(flameCount(scene)==1 && scene.lights.size()==1,
                        "Placed candle disappeared beyond its old camera-distance cutoff");
                require(glm::length(scene.lights.front().position-light.position)<.001 &&
                        glm::length(scene.lights.front().color-light.color)<.001f &&
                        scene.lights.front().radius==light.radius,
                        "Viewing a candle from farther away changed its physical light");
            }
            world.tick(2.1f);
            const auto expired=world.extract(distant);
            require(flameCount(expired)==0 && expired.lights.empty(),"Distant placed candle kept burning after fuel expired");
            world.removeItem(candle.id);
        }
        for(uint16_t type : {uint16_t(483),uint16_t(484),uint16_t(492),uint16_t(133)})for(int turn=0;turn<4;++turn) {
            const float angle=turn*1.5707963268f;
            const glm::vec2 anchors[]={{.3f,-.2f},{-.2f,-.3f},{-.3f,.2f},{.2f,.3f}};
            GroundItem table;table.id=200;table.type=ItemType(454);table.tileX=table.tileY=10;
            RenderPart support;support.type=454;support.yaw=angle;
            RenderPart lamp;lamp.type=type;lamp.targetKind=12;lamp.targetX=3;lamp.expectedChild=901;
            lamp.lightSeconds=2;lamp.x=anchors[turn].x;lamp.y=.7952f;lamp.z=anchors[turn].y;
            lamp.sx=1.2f;lamp.sy=.9f;lamp.sz=.8f;lamp.yaw=.6f+angle;
            table.renderParts={support,lamp};world.spawnItem(table);
            auto scene=world.extract(camera);
            const graphics::Draw* body=nullptr;const graphics::Draw* flame=nullptr;
            unsigned bodies=0,flames=0;
            for(const auto& draw:scene.draws) {
                if(draw.object==table.id) {++bodies;if(draw.objectPart==1)body=&draw;}
                if(draw.flags & graphics::Flame) {++flames;flame=&draw;}
            }
            require(body && flame && bodies==2 && flames==1 && scene.lights.size()==1,
                    "Supported lamp did not keep one body, flame and point light");
            const glm::dvec3 expectedBody{42+anchors[turn].x,.7952,-42-anchors[turn].y};
            require(glm::length(body->position-expectedBody)<.001,"Rotated surface lamp missed its authored anchor");
            require(glm::length(body->rotation*glm::vec3(1,0,0)-glm::vec3(std::cos(lamp.yaw),0,std::sin(lamp.yaw)))<.001f,
                    "Supported lamp lost its own yaw when the parent turned");
            auto profile=lightProfile(type);
            glm::vec3 wick{profile.wickX,profile.height,profile.wickZ};
            if(type==133)wick={(body->mesh->minimum.x+body->mesh->maximum.x)*.5f,body->mesh->maximum.y,
                              (body->mesh->minimum.z+body->mesh->maximum.z)*.5f};
            wick*=glm::vec3(1.2f,.9f,.8f);
            auto expected=expectedBody+glm::dvec3(std::cos(lamp.yaw)*wick.x-std::sin(lamp.yaw)*wick.z,wick.y,
                                                std::sin(lamp.yaw)*wick.x+std::cos(lamp.yaw)*wick.z);
            if(type==133)expected.y+=.008f;
            require(glm::length(flame->position-expected-glm::dvec3(0,profile.flameOffset,0))<.001,
                    "Supported lamp flame missed its transformed wick");
            require(glm::length(scene.lights.front().position-expected-glm::dvec3(0,profile.flameHeight*.35f,0))<.001,
                    "Supported point light did not follow the rotated wick");
            require(flame->flags & graphics::NoShadowCast,"Supported flame casts a shadow");
            auto mesh=body->mesh;
            const auto light=scene.lights.front();
            auto distant=camera;distant.position=expected+glm::dvec3(120,0,0);
            scene=world.extract(distant);
            require(flameCount(scene)==1 && scene.lights.size()==1,
                    "Supported lamp disappeared when viewed from a distance");
            require(glm::length(scene.lights.front().position-light.position)<.001 &&
                    glm::length(scene.lights.front().color-light.color)<.001f &&
                    scene.lights.front().radius==light.radius,
                    "Viewing a supported lamp from farther away changed its physical light");
            world.tick(2.1f);scene=world.extract(distant);
            require(scene.lights.empty(),"Supported lamp fuel failed to expire locally");
            for(const auto& draw:scene.draws) {
                require(!(draw.flags & graphics::Flame),"Expired supported lamp kept its flame");
                if(draw.object==table.id && draw.objectPart==1)require(draw.mesh==mesh,"Lamp expiration rebuilt its mesh");
            }
            world.removeItem(table.id);
        }
        // A furnished village retains every physical flame but uploads at most
        // eight point lights, with one slot reserved for the player's lamp.
        for(unsigned tableIndex=0;tableIndex<2;++tableIndex) {
            GroundItem table;table.id=300+tableIndex;table.type=ItemType(454);table.tileX=table.tileY=10;
            RenderPart support;support.type=454;table.renderParts.push_back(support);
            for(unsigned n=0;n<8;++n) {
                RenderPart lamp;lamp.type=492;lamp.targetKind=12;lamp.targetX=uint16_t(n);
                lamp.expectedChild=1000+tableIndex*8+n;lamp.lightSeconds=20;
                lamp.x=float(tableIndex)*1.9f+float(n)*.15f;lamp.y=.7952f;
                table.renderParts.push_back(lamp);
            }
            world.spawnItem(table);
        }
        for(double distance : {0.0,120.0})for(bool carried : {false,true}) {
            auto observer=camera;observer.position.x+=distance;
            world.updateLighting(16,16,2,carried?10:0,0);
            const auto scene=world.extract(observer);
            require(flameCount(scene)==16 && scene.lights.size()==kLocalLightCapacity,
                    "Nearby or distant surface lights lost visible flames or bypassed the point-light limit");
            if(carried)require(glm::length(scene.lights.front().position-observer.position-glm::dvec3(0,-.4,0))<.001,
                    "Supported lamps displaced carried illumination");
            for(size_t n=carried?2:1;n<scene.lights.size();++n)
                require(glm::length(scene.lights[n-1].position-observer.position)<=
                        glm::length(scene.lights[n].position-observer.position),
                        "Surface lights stopped selecting the nearest sources first");
        }
        std::cout<<"Surface lighting passed\n";return 0;
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
