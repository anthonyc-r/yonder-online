#include "AvatarSwimming.h"
#include "WorldView.h"
#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <filesystem>
#include <chrono>
#include <iostream>
#include <stdexcept>
#include <thread>
using namespace yonder;
static void require(bool ok,const char* text) { if(!ok) throw std::runtime_error(text); }
int main(int argc,char** argv) {
    try {
        const auto mesh=graphics::readYms(std::string(YONDER_ASSET_DIR)+"/player.yms");
        for(const auto& clip:mesh->animations) if(clip.name=="swim" || clip.name=="swim_idle") {
            for(int i=0;i<32;++i) {
                auto pose=graphics::animate(*mesh,clip.name,clip.duration*i/32.f);
                anchorSwimmingPose(*mesh,pose);
                const auto head=glm::vec3(pose[21]*glm::inverse(mesh->bones[21].inverseBind)[3]);
                require(glm::length(head-glm::vec3(0,swimEyeHeight-.08f,0))<.001f,"Swimming head floated away from its authoritative anchor");
                glm::vec3 lo(100),hi(-100);
                for(const auto& vertex:mesh->vertices) {
                    glm::vec4 p(0);
                    for(int j=0;j<4;++j)if(vertex.weights[j]>0)p+=pose[vertex.joints[j]]*glm::vec4(vertex.position,1)*vertex.weights[j];
                    lo=glm::min(lo,glm::vec3(p));hi=glm::max(hi,glm::vec3(p));
                }
                if(clip.name=="swim")require(lo.y> -swimFloorClearance+.04f,"Prone swimmer intersects the seabed at minimum clearance");
                require(hi.y<.55f && hi.y>.25f && lo.y<0,"Swimming body failed waterline alignment");
                require(std::abs(lo.z)<2 && std::abs(hi.z)<2,"Swimming clip retained authored root travel");
            }
        }
        WorldView world;world.init();ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.waterHeight=-100;
        world.applySnapshot(snapshot);ChunkData chunk;chunk.tileW=chunk.tileH=32;chunk.corners.assign(33*33,{0,Material::Sand});world.applyChunk(chunk);
        for(int i=0;i<2000 && !world.assetsReady();++i){world.tick(.001f);std::this_thread::sleep_for(std::chrono::milliseconds(5));}
        require(world.assetsReady(),"Could not load visual test assets");
        GroundItem stick;stick.id=123;stick.type=ItemType::Stick;stick.tileX=10;stick.tileY=10;world.spawnItem(stick);
        graphics::Camera camera;camera.position={42,2,-38};
        bool found=false;
        for(const auto& draw:world.extract(camera).draws)if(draw.object==123) {
            glm::dvec3 lo(1000),hi(-1000);
            for(const auto& v:draw.mesh->vertices) {
                const auto p=draw.position+glm::dvec3(draw.rotation*(v.position*draw.scale));
                lo=glm::min(lo,p);hi=glm::max(hi,p);
            }
            require(hi.y-lo.y<.20 && std::max(hi.x-lo.x,hi.z-lo.z)>.3,"Dropped stick is upright");
            require(lo.y>=-.001 && lo.y<.05,"Dropped stick does not rest on the ground");found=true;
        }
        require(found,"Dropped stick missing from scene");
        if(argc>1) {
            SDL_SetMainReady();require(SDL_Init(SDL_INIT_VIDEO)==0,SDL_GetError());
            require(SDL_Vulkan_LoadLibrary(argc>2?argv[2]:nullptr)==0,SDL_GetError());
            auto* window=SDL_CreateWindow("Swimming and dropped-stick review",50,50,1000,700,SDL_WINDOW_VULKAN);
            require(window,SDL_GetError());
            {
                graphics::Renderer renderer(window,true);
                const std::filesystem::path out=argv[1];std::filesystem::create_directories(out);
                camera.aspect=1000.f/700;camera.position={42,.65,-40.9};camera.pitch=-.4f;
                Climate climate;climate.worldHeight=32;climate.timeOfDayMs=climate.dayLengthMs/2;world.applyClimate(climate);
                auto capture=[&](const char* name) {
                    for(int i=0;i<32;++i){SDL_PumpEvents();world.tick(.03f);renderer.draw(world.extract(camera));}
                    renderer.draw(world.extract(camera),nullptr,(out/name).string());
                };
                capture("dropped-stick.bmp");
                snapshot.waterHeight=0;world.applySnapshot(snapshot);chunk.corners.assign(33*33,{-30,Material::Sand});world.applyChunk(chunk);world.applyClimate(climate);
                world.addPlayer({2,10.5f,11.3f,.05f,3.14159265f,"Swimmer"},false);
                camera.position={42,1.1,-41};camera.pitch=-.26f;
                capture("idle-swimmer.bmp");
                require(!renderer.validationErrors(),"Visual fix capture had Vulkan errors");
            }
            SDL_DestroyWindow(window);SDL_Quit();
        }
        world.shutdown();
        std::cout<<"PASS swim idle/forward waterline and root-motion anchoring; dropped stick rests flat\n";
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
