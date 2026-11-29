#include "WorldView.h"
#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <filesystem>
#include <iostream>
#include <thread>
using namespace yonder;
int main(int argc,char** argv) {
    try {
        SDL_SetMainReady();if(SDL_Init(SDL_INIT_VIDEO)!=0)throw std::runtime_error(SDL_GetError());
        if(SDL_Vulkan_LoadLibrary(argc>1?argv[1]:nullptr)!=0)throw std::runtime_error(SDL_GetError());
        auto window=SDL_CreateWindow("Climate rendering checks",50,50,960,600,SDL_WINDOW_VULKAN);
        if(!window)throw std::runtime_error(SDL_GetError());
        {
            graphics::Renderer renderer(window,true);WorldView world;world.init();
            ZoneSnapshot snapshot;snapshot.width=snapshot.height=64;snapshot.chunkSize=32;world.applySnapshot(snapshot);
            for(int cy=0;cy<2;++cy)for(int cx=0;cx<2;++cx) {
                ChunkData c;c.x=cx;c.y=cy;c.tileW=c.tileH=32;
                for(int y=0;y<=32;++y)for(int x=0;x<=32;++x)c.corners.push_back({cx*32+x<28?20:-30,Material::Tundra});
                world.applyChunk(c);
                Incoming e;e.chunk.x=cx;e.chunk.y=cy;e.revision=1;e.ecology.resize(6144,0);
                for(int i=0;i<1024;++i) {
                    e.ecology[i*4]=200;
                    int ice=cx*32+i%32>40?1400:500;
                    if(cx*32+i%32==31 && cy*32+i/32>=23 && cy*32+i/32<26)ice=0;
                    e.ecology[i*4+2]=uint8_t(ice);e.ecology[i*4+3]=uint8_t(ice>>8);
                    e.ecology[4096+i*2+1]=128;
                }
                world.applyEnvironment(e);
            }
            for(int i=0;i<5;++i) {WorldTree t;t.id=100+i;t.type=1;t.stage=3;t.scale=128;t.tileX=22;t.tileY=20+i*3;world.spawnTree(t);}
            for(int n=0;!world.assetsReady() && n<1000;++n){world.tick(.016f);std::this_thread::sleep_for(std::chrono::milliseconds(10));}
            graphics::Camera camera;camera.aspect=1.6f;camera.position={96,6,-70};camera.yaw=.35f;camera.pitch=-.18f;
            Climate c;c.worldHeight=64;c.temperatureOverride=5;c.timeOfDayMs=c.dayLengthMs/2;c.calendarDay=12;
            WeatherSystem snow;snow.kind=WeatherKind::Snow;snow.x=snow.y=32;snow.radius=1000;c.systems={snow};
            const std::filesystem::path out=argc>2?argv[2]:"/tmp/yonder-climate-captures";std::filesystem::create_directories(out);
            auto capture=[&](const char* name,int intensity,bool night) {
                c.systems[0].intensity=uint8_t(intensity);c.timeOfDayMs=night?0:c.dayLengthMs/2;world.applyClimate(c);
                for(int i=0;i<24;++i){SDL_PumpEvents();world.tick(.05f);renderer.draw(world.extract(camera));}
                renderer.draw(world.extract(camera),nullptr,(out/name).string());
                const auto stats=renderer.stats();std::cout<<name<<": CPU prepare "<<stats.cpuPrepareMs<<" ms; GPU main "<<stats.gpuMainMs<<" ms; resident "<<stats.residentBytes<<" bytes\n";
            };
            capture("clear.bmp",0,false);capture("light-snow.bmp",60,false);capture("whiteout.bmp",255,false);capture("night-snow.bmp",180,true);
            GroundItem roof;roof.id=900;roof.type=ItemType(86);roof.tileX=24;roof.tileY=17;
            RenderPart part;part.type=86;part.y=5;part.targetX=24;part.targetY=17;part.sx=1;roof.renderParts={part};world.spawnItem(roof);
            for(const auto& draw:world.extract(camera).draws)if(draw.flags & graphics::Rain)throw std::runtime_error("Precipitation beneath completed roof");
            capture("sheltered.bmp",255,false);
            world.removeItem(roof.id);
            if(renderer.validationErrors())throw std::runtime_error("Vulkan validation errors");
            world.shutdown();
        }
        SDL_DestroyWindow(window);SDL_Quit();std::cout<<"Climate render captures passed\n";
    } catch(const std::exception& e) {std::cerr<<e.what()<<'\n';return 1;}
}
