#include "WorldView.h"
#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <filesystem>
#include <iostream>
#include <thread>
using namespace yonder;

// GPU captures complement WorldStateTest's texture, lifecycle and picking checks.
int main(int argc,char** argv) {
    try {
        SDL_SetMainReady();
        if (SDL_Init(SDL_INIT_VIDEO)!=0) throw std::runtime_error(SDL_GetError());
        if (SDL_Vulkan_LoadLibrary(argc>1?argv[1]:nullptr)!=0) throw std::runtime_error(SDL_GetError());
        auto* window=SDL_CreateWindow("Paving terrain checks",50,50,960,600,SDL_WINDOW_VULKAN);
        if (!window) throw std::runtime_error(SDL_GetError());
        {
            graphics::Renderer renderer(window,true);
            WorldView world;world.init();
            ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.chunkSize=32;snapshot.waterHeight=-100;
            world.applySnapshot(snapshot);
            ChunkData chunk;chunk.tileW=chunk.tileH=32;
            for (int y=0;y<=32;++y) for (int x=0;x<=32;++x)
                chunk.corners.push_back({100+(x-14)*2+(y-14)*3+((x+y)%2)*3,Material::Grass});
            world.applyChunk(chunk);
            for (int n=0;!world.assetsReady() && n<1000;++n) {
                world.tick(.016f);std::this_thread::sleep_for(std::chrono::milliseconds(10));
            }
            if (!world.assetsReady()) throw std::runtime_error("Assets did not load");
            Climate climate;climate.worldHeight=32;climate.timeOfDayMs=climate.dayLengthMs/2;
            world.applyClimate(climate);
            const std::filesystem::path output=argc>2?argv[2]:"/tmp/yonder-paving-captures";
            std::filesystem::create_directories(output);
            graphics::Camera camera;camera.aspect=1.6f;camera.position={58,23,-34};camera.pitch=-.5f;
            auto capture=[&](const char* name) {
                for (int n=0;n<12;++n) {SDL_PumpEvents();world.tick(.016f);renderer.draw(world.extract(camera));}
                renderer.draw(world.extract(camera),nullptr,(output/name).string());
            };
            capture("natural.bmp");
            const uint16_t types[]{90,92,93,368,369};
            for (int y=12;y<17;++y) for (int x=12;x<17;++x) {
                GroundItem paving;paving.id=1000+(y-12)*5+x-12;paving.type=ItemType(types[x-12]);
                paving.tileX=x;paving.tileY=y;world.spawnItem(paving);
            }
            capture("paved-slope.bmp");
            camera.position={58,12,-45};camera.pitch=-.12f;
            capture("paved-low-angle.bmp");
            world.setCorner(14,14,135,Material::Grass);
            camera.position={58,23,-34};camera.pitch=-.5f;
            capture("paved-edited-ground.bmp");
            if (renderer.validationErrors()) throw std::runtime_error("Vulkan validation errors");
            world.shutdown();
            std::cout<<"Paving captures: "<<output<<'\n';
        }
        SDL_DestroyWindow(window);SDL_Quit();
    } catch (const std::exception& e) {std::cerr<<e.what()<<'\n';return 1;}
}
