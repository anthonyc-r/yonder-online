#include "RenderWorld.h"
#include "VulkanRenderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>

using namespace yonder::render;
int main(int argc,char** argv) {
    SDL_SetMainReady();
    uint32_t trees=20000, frameLimit=0;
    bool validation=false, resizeTest=false, orbit=false;
    std::string screenshot, library;
    bool sdl=false, vulkan=false;
    SDL_Window* window=nullptr;
    try {
        auto number=[](const std::string& text,uint32_t max) {
            size_t end=0;
            const auto value=std::stoull(text,&end);
            if(end!=text.size() || value>max || text.empty() || text[0]=='-') throw std::invalid_argument("numeric option outside supported range");
            return uint32_t(value);
        };
        for(int i=1;i<argc;++i) {
            const std::string arg=argv[i];
            auto value=[&]() {if(++i>=argc) throw std::invalid_argument("missing value for "+arg); return std::string(argv[i]);};
            if(arg=="--trees") trees=number(value(),500000);
            else if(arg=="--frames") frameLimit=number(value(),10000000);
            else if(arg=="--screenshot") screenshot=value();
            else if(arg=="--vulkan-library") library=value();
            else if(arg=="--validation") validation=true;
            else if(arg=="--resize-test") resizeTest=true;
            else if(arg=="--orbit") orbit=true;
            else if(arg=="--help") {
                std::cout<<"Yonder Vulkan Lab (offline renderer experiment)\n"
                    <<"  --trees N             Candidate trees, 0..500000 (default 20000)\n"
                    <<"  --frames N            Exit after N submitted frames (0 = interactive)\n"
                    <<"  --screenshot FILE.bmp Capture the last frame (requires --frames)\n"
                    <<"  --validation          Require Khronos validation layer\n"
                    <<"  --resize-test         Resize at frames 30 and 60 (use --frames 120)\n"
                    <<"  --orbit               Rotate camera automatically\n"
                    <<"  --vulkan-library PATH Use a loader or MoltenVK dylib matching the linked library\n"
                    <<"WASD: fly, Q/E: descend/ascend, Shift: faster, right-drag: look, Esc: quit\n";
                return 0;
            } else throw std::invalid_argument("unknown option: "+arg);
        }
        if(!screenshot.empty() && !frameLimit) throw std::invalid_argument("--screenshot requires --frames N greater than zero");
        if(resizeTest && frameLimit && frameLimit<=60) throw std::invalid_argument("--resize-test needs more than 60 frames");
        if(SDL_Init(SDL_INIT_VIDEO|SDL_INIT_TIMER)!=0) throw std::runtime_error(SDL_GetError());
        sdl=true;
        if(SDL_Vulkan_LoadLibrary(library.empty()?nullptr:library.c_str())!=0) throw std::runtime_error(SDL_GetError());
        vulkan=true;
        window=SDL_CreateWindow("Yonder Vulkan Lab",SDL_WINDOWPOS_CENTERED,SDL_WINDOWPOS_CENTERED,1280,800,
            SDL_WINDOW_VULKAN|SDL_WINDOW_RESIZABLE|SDL_WINDOW_ALLOW_HIGHDPI);
        if(!window) throw std::runtime_error(SDL_GetError());
        const auto model=makeFixture(trees);
        unsigned validationErrors=0;
        {
            VulkanRenderer renderer(window,model,validation);
            Camera camera;
            bool running=true;
            uint32_t rendered=0, attempts=0;
            using Clock=std::chrono::steady_clock;
            auto start=Clock::now(), previous=start, titleTime=start;
            double extractionMs=0, renderMs=0;
            uint32_t titleFrames=0;
            while(running && (!frameLimit || rendered<frameLimit)) {
                SDL_Event event;
                while(SDL_PollEvent(&event)) {
                    if(event.type==SDL_QUIT) running=false;
                    if(event.type==SDL_KEYDOWN && event.key.keysym.sym==SDLK_ESCAPE) running=false;
                    if(event.type==SDL_WINDOWEVENT) {
                        if(event.window.event==SDL_WINDOWEVENT_SIZE_CHANGED || event.window.event==SDL_WINDOWEVENT_RESTORED) renderer.resized();
                        if(event.window.event==SDL_WINDOWEVENT_FOCUS_LOST) SDL_SetRelativeMouseMode(SDL_FALSE);
                    }
                    if(event.type==SDL_MOUSEBUTTONDOWN && event.button.button==SDL_BUTTON_RIGHT) SDL_SetRelativeMouseMode(SDL_TRUE);
                    if(event.type==SDL_MOUSEBUTTONUP && event.button.button==SDL_BUTTON_RIGHT) SDL_SetRelativeMouseMode(SDL_FALSE);
                    if(event.type==SDL_MOUSEMOTION && SDL_GetRelativeMouseMode()) {
                        camera.yaw+=event.motion.xrel*.003f;
                        camera.pitch=std::clamp(camera.pitch-event.motion.yrel*.003f,-1.5f,1.5f);
                    }
                }
                if(!running) break;
                auto now=Clock::now();
                float dt=std::min(.1f,std::chrono::duration<float>(now-previous).count()); previous=now;
                if(orbit) camera.yaw+=dt*.12f;
                const auto keys=SDL_GetKeyboardState(nullptr);
                if(SDL_GetWindowFlags(window)&SDL_WINDOW_INPUT_FOCUS) {
                    const float speed=(keys[SDL_SCANCODE_LSHIFT]?150.f:40.f)*dt;
                    const float ahead=float(keys[SDL_SCANCODE_W])-keys[SDL_SCANCODE_S];
                    const float right=float(keys[SDL_SCANCODE_D])-keys[SDL_SCANCODE_A];
                    auto f=forward(camera);
                    camera.position.x+=speed*(ahead*f.x+right*std::cos(camera.yaw));
                    camera.position.z+=speed*(ahead*f.z+right*std::sin(camera.yaw));
                    camera.position.y+=speed*(ahead*f.y+float(keys[SDL_SCANCODE_E])-keys[SDL_SCANCODE_Q]);
                }
                if(resizeTest && (attempts==30 || attempts==60)) {
                    SDL_SetWindowSize(window,attempts==30?960:1280,attempts==30?640:800);
                    renderer.resized();
                }
                ++attempts;
                int w,h; SDL_Vulkan_GetDrawableSize(window,&w,&h);
                if(w<=0 || h<=0 || (SDL_GetWindowFlags(window)&SDL_WINDOW_MINIMIZED)) {SDL_Delay(16);continue;}
                const auto extractStart=Clock::now();
                auto snapshot=extract(model,camera,float(w)/float(h));
                const auto drawStart=Clock::now();
                extractionMs+=std::chrono::duration<double,std::milli>(drawStart-extractStart).count();
                const bool submitted=renderer.draw(snapshot,frameLimit && rendered+1==frameLimit?screenshot:std::string{});
                renderMs+=std::chrono::duration<double,std::milli>(Clock::now()-drawStart).count();
                if(submitted) {++rendered;++titleFrames;} else SDL_Delay(8);
                const double titleSeconds=std::chrono::duration<double>(Clock::now()-titleTime).count();
                if(titleSeconds>=1) {
                    std::string title="Yonder Vulkan Lab | "+std::to_string(int(titleFrames/titleSeconds))+" FPS (FIFO) | "
                        +std::to_string(snapshot.instances.size()-snapshot.terrainCount)+"/"+std::to_string(trees)+" trees | "
                        +std::to_string(snapshot.terrainCount)+" patches | WASD + right-drag";
                    SDL_SetWindowTitle(window,title.c_str()); titleTime=Clock::now(); titleFrames=0;
                }
            }
            const double elapsed=std::chrono::duration<double>(Clock::now()-start).count();
            validationErrors=renderer.validationErrors();
            std::cout<<"Frames="<<rendered<<" elapsed_s="<<elapsed<<" average_fps="<<(elapsed?rendered/elapsed:0)
                <<" cpu_extract_ms="<<(rendered?extractionMs/rendered:0)<<" draw_and_present_ms="<<(rendered?renderMs/rendered:0)
                <<" validation="<<(validation?"enabled":"disabled")<<" validation_errors="<<validationErrors<<'\n';
            // FIFO presentation and CPU timing are not GPU benchmark results.
        }
        SDL_DestroyWindow(window); window=nullptr;
        SDL_Vulkan_UnloadLibrary(); vulkan=false;
        SDL_Quit(); sdl=false;
        return validationErrors?2:0;
    } catch(const std::exception& e) {
        std::cerr<<"Yonder Vulkan Lab: "<<e.what()<<'\n';
        if(window) SDL_DestroyWindow(window);
        if(vulkan) SDL_Vulkan_UnloadLibrary();
        if(sdl) SDL_Quit();
        return 1;
    }
}
