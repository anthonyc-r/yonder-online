#include "WorldView.h"
#include "Diving.h"
#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <filesystem>
#include <chrono>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <thread>

using namespace yonder;
static void require(bool ok,const char* message) { if(!ok) throw std::runtime_error(message); }
int main(int argc,char** argv) {
    try {
        SDL_SetMainReady();require(SDL_Init(SDL_INIT_VIDEO)==0,SDL_GetError());
        require(SDL_Vulkan_LoadLibrary(argc>1?argv[1]:nullptr)==0,SDL_GetError());
        auto* window=SDL_CreateWindow("Yonder - underwater review",50,50,1280,800,SDL_WINDOW_VULKAN);
        require(window,SDL_GetError());
        {
            graphics::Renderer renderer(window,true);WorldView world;world.init();
            ZoneSnapshot snapshot;snapshot.width=snapshot.height=64;world.applySnapshot(snapshot);
            for(int cy=0;cy<2;++cy)for(int cx=0;cx<2;++cx) {
                ChunkData c;c.x=cx;c.y=cy;c.tileW=c.tileH=32;c.habitat.fill(255);
                for(int y=0;y<=32;++y)for(int x=0;x<=32;++x) {
                    const float wx=cx*32+x,wy=cy*32+y;
                    const float h=-2.0f-wx*.16f-std::max(0.f,wx-38.f)*1.1f+std::sin(wx*.32f)*.7f+std::cos(wy*.28f)*.65f;
                    c.corners.push_back({int32_t(std::round(h*10)),Material::Sand});
                }
                world.applyChunk(c);
            }
            Climate climate;climate.worldHeight=64;climate.temperatureOverride=50;
            climate.timeOfDayMs=climate.dayLengthMs/2;world.applyClimate(climate);
            for(int i=0;!world.assetsReady() && i<3000;++i) {world.tick(.01f);std::this_thread::sleep_for(std::chrono::milliseconds(5));}
            require(world.assetsReady(),"Asset loading timed out");
            // A diver's replicated depth must remain below the surface.
            const float floor=world.terrainY(30.5f,30.5f);
            require(std::abs(world.groundedPlayerZ(30.5f,30.5f,-3)+3)<.001f,"Diver snapped to surface");
            LocomotionState swim;swim.mode=3;
            auto p=world.predictMove({30.5f,30.5f,-3},{30.5f,30.5f,-100},-3,swim);
            require(std::abs(p.z-(floor+swimFloorClearance))<.001f,"Diver escaped seabed");
            p=world.predictMove({30.5f,30.5f,-3},{30.5f,30.5f,100},-3,swim);
            require(std::abs(p.z-.05f)<.001f,"Diver escaped surface");
            const auto pick=world.pick({{122,-3,-122},{0,-1,0}},30.5f,30.5f);
            require(pick.kind==WorldPick::Kind::Tile,"Seabed cannot be selected underwater");
            world.addPlayer({2,32.8f,32.5f,-4.8f,.4f,"Reef explorer"},false);
            require(std::string(world.playerAnimation(2))=="swim","Stationary diver needs prone seabed clearance");
            world.movePlayer(2,32.8f,32.5f,-4.6f,.4f);
            require(std::string(world.playerAnimation(2))=="swim","Vertical swimming lost animation");
            const std::filesystem::path out=argc>2?argv[2]:"/tmp/yonder-diving-review";
            std::filesystem::create_directories(out);
            std::ofstream metrics(out/"metrics.json");metrics<<"{\"captures\":[";
            bool first=true;
            auto capture=[&](const char* name,glm::dvec3 eye,float yaw,float pitch) {
                graphics::Camera camera;camera.aspect=1.6f;camera.position=eye;camera.yaw=yaw;camera.pitch=pitch;
                double extractionMs=0;
                for(int i=0;i<32;++i) {
                    SDL_PumpEvents();world.tick(.04f);
                    const auto start=std::chrono::steady_clock::now();
                    const auto scene=world.extract(camera);
                    extractionMs+=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
                    renderer.draw(scene);
                }
                extractionMs/=32;
                renderer.draw(world.extract(camera),nullptr,(out/(std::string(name)+".bmp")).string());
                const auto stats=renderer.stats();
                if(!first) metrics<<",";first=false;
                metrics<<"{\"name\":\""<<name<<"\",\"cpu_prepare_ms\":"<<stats.cpuPrepareMs
                    <<",\"world_extract_ms\":"<<extractionMs<<",\"gpu_main_ms\":"<<stats.gpuMainMs<<",\"resident_bytes\":"<<stats.residentBytes<<"}";
                std::cout<<name<<": extraction "<<extractionMs<<" ms; CPU "<<stats.cpuPrepareMs<<" ms; GPU main "<<stats.gpuMainMs<<" ms; resident "<<stats.residentBytes<<" bytes\n";
                require(stats.residentBytes<size_t(1024)*1024*1024,"Underwater scene exceeded 1 GiB");
            };
            capture("reef",{120,-4.4,-116},.35f,-.15f);
            capture("surface-window",{120,-4.4,-116},.4f,.8f);
            capture("deep",{192,-17.8,-142},-.6f,-.1f);
            capture("surface",{120,.30,-116},.35f,-.25f);
            // A crowded resident zone must not multiply the ecology height
            // lookups by every item. Keep this benchmark outside visual captures.
            for(int i=0;i<1200;++i) {
                GroundItem item;item.id=10000+i;item.type=ItemType::Stick;
                item.tileX=i%16;item.tileY=(i/16)%64;world.spawnItem(item);
            }
            graphics::Camera crowded;crowded.position={120,-4.4,-116};crowded.yaw=.35f;
            for(int i=0;i<3;++i)world.extract(crowded);
            const auto extraction=[&](bool life) {
#ifdef _WIN32
                _putenv_s("YONDER_NO_UNDERWATER_LIFE",life?"":"1");
#else
                if(life)unsetenv("YONDER_NO_UNDERWATER_LIFE");else setenv("YONDER_NO_UNDERWATER_LIFE","1",1);
#endif
                const auto begin=std::chrono::steady_clock::now();
                world.extract(crowded);
                return std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-begin).count();
            };
            std::vector<double> offSamples,onSamples;
            for(int i=0;i<110;++i) {
                double off,on;
                if(i%2){on=extraction(true);off=extraction(false);}else{off=extraction(false);on=extraction(true);}
                if(i>=10){offSamples.push_back(off);onSamples.push_back(on);}
            }
            extraction(true);
            std::sort(offSamples.begin(),offSamples.end());std::sort(onSamples.begin(),onSamples.end());
            const double noLife=offSamples[50],withLife=onSamples[50];
            std::cout<<"Crowded extraction (1200 resident items): "<<noLife<<" ms without ecology; "<<withLife<<" ms with ecology\n";
            require(!renderer.validationErrors(),"Vulkan validation errors");
            metrics<<"],\"crowded_without_life_ms\":"<<noLife<<",\"crowded_with_life_ms\":"<<withLife<<",\"validation_errors\":0}\n";
            world.shutdown();
        }
        SDL_DestroyWindow(window);SDL_Quit();
        std::cout<<"PASS underwater depth, collision, picking, animation and Vulkan captures\n";
    } catch(const std::exception& error) {std::cerr<<error.what()<<'\n';return 1;}
}
