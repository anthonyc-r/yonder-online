#include "ClientApp.h"
#include "SkillProgress.h"
#include "Diving.h"
#include "Paths.h"
#include "MacIcon.h"
#include "TrailerScene.h"
#include <imgui_impl_sdl2.h>
#include <SDL_vulkan.h>
#include <filesystem>
#include <sstream>
#include <iomanip>
#include <fstream>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <iostream>
#include <sys/stat.h>
#ifdef _WIN32
#include <direct.h>
#endif
using yonder::ChatKind;
using yonder::Incoming;
using yonder::WorldPick;
namespace {
constexpr float kEyeHeight = 1.52f, kSwimEyeHeight = yonder::swimEyeHeight;
constexpr size_t kTrailerResidencyBudget = size_t(1024)*1024*1024;
std::string settingsDir() {
    if (const char *isolated = std::getenv("YONDER_SETTINGS_DIR"))
        if (*isolated)
            return isolated;
#ifdef YONDER_TEST_SETTINGS_DIR
    return YONDER_TEST_SETTINGS_DIR;
#elif defined(_WIN32)
    const char *path = std::getenv("APPDATA");
    return std::string(path ? path : ".") + "/Yonder";
#else
    const char *path = std::getenv("HOME");
    return std::string(path ? path : ".") + "/.yonder";
#endif
}
std::string settingsPath() { return settingsDir() + "/settings.cfg"; }
std::string imguiIniPath() { return settingsDir() + "/imgui.ini"; }
} // namespace
ClientApp::ClientApp(std::string host, uint16_t port, std::string user, std::string pass, bool autoConnect)
    : host_(std::move(host)), port_(port), user_(std::move(user)), pass_(std::move(pass)), autoConnect_(autoConnect) {
    if (host_.empty() || !port_) {
        std::string h;
        uint16_t p = 0;
        if (yonder::bundledServer(h, p)) {
            if (host_.empty())
                host_ = h;
            if (!port_)
                port_ = p;
        }
    }
    if (host_.empty())
        host_ = yonder::bundleResourceDir().empty() ? "127.0.0.1" : YONDER_DEFAULT_HOST;
    if (!port_)
        port_ = YONDER_DEFAULT_PORT;
}
ClientApp::~ClientApp() { shutdown(); }
void ClientApp::init(bool validation, const std::string &library, int captureWidth, int captureHeight) {
    SDL_SetMainReady();
    if (SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER))
        throw std::runtime_error(SDL_GetError());
    initialized_ = true;
    std::string loader = library;
#ifdef __APPLE__
    const auto resources = yonder::bundleResourceDir();
    if (!resources.empty() && std::filesystem::exists(resources + "/vulkan/icd.d/MoltenVK_icd.json")) {
        if (!std::getenv("VK_DRIVER_FILES") && !std::getenv("VK_ICD_FILENAMES"))
            SDL_setenv("VK_DRIVER_FILES", (resources + "/vulkan/icd.d/MoltenVK_icd.json").c_str(), 0);
        if (loader.empty())
            loader = resources + "/../Frameworks/libvulkan.1.dylib";
    } else if (resources.empty()) {
        if (loader.empty())
            loader = YONDER_DEVELOPMENT_VULKAN_LIBRARY;
#ifdef YONDER_DEVELOPMENT_MOLTENVK_ICD
        if (!std::getenv("VK_DRIVER_FILES") && !std::getenv("VK_ICD_FILENAMES"))
            SDL_setenv("VK_DRIVER_FILES", YONDER_DEVELOPMENT_MOLTENVK_ICD, 0);
#endif
    }
#endif
    if (SDL_Vulkan_LoadLibrary(loader.empty() ? nullptr : loader.c_str()))
        throw std::runtime_error(SDL_GetError());
    window_ = SDL_CreateWindow("Yonder — Vulkan", SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED,
                               captureWidth?captureWidth:1280, captureHeight?captureHeight:800,
                               SDL_WINDOW_VULKAN | (captureWidth?0:(SDL_WINDOW_ALLOW_HIGHDPI | SDL_WINDOW_RESIZABLE)));
    if (!window_)
        throw std::runtime_error(SDL_GetError());
    loadSettings();
    // Capture stages a whole furnished town and dressed townspeople at once.
    // Use a fixed capture allowance sufficient for every staged wall/material.
    renderer_ = std::make_unique<yonder::graphics::Renderer>(window_, validation,
        captureWidth?kTrailerResidencyBudget:yonder::graphics::Renderer::kDefaultResidencyBudgetBytes);
    renderer_->setRenderScale(graphicsSettings_.renderScale);
    world_.init();
    audio_.init(yonder::assetDir());
    if (!audio_.error().empty())
        std::cerr << "Yonder audio: " << audio_.error() << '\n';
    audio_.update({}, 0, audioSettings_, (SDL_GetWindowFlags(window_) & SDL_WINDOW_INPUT_FOCUS) != 0);
    setupHud();
    syncFramebuffer();
    SDL_StartTextInput();
#ifdef __APPLE__
    yonder::applyAppIcon();
#else
    try {
        auto image = yonder::graphics::readTexture(yonder::iconFile());
        auto surface = SDL_CreateRGBSurfaceWithFormatFrom(image->rgba.data(), image->width, image->height, 32,
                                                          image->width * 4, SDL_PIXELFORMAT_RGBA32);
        if (surface) {
            SDL_SetWindowIcon(window_, surface);
            SDL_FreeSurface(surface);
        }
    } catch (...) {
    }
#endif
    if (autoConnect_)
        tryConnect();
    else
        showLogin();
}
void ClientApp::shutdown() {
    audio_.close();
    if (!initialized_)
        return;
    stopMovementInput();
    net_.close();
    saveSettings();
    hud_.shutdown();
    world_.shutdown();
    renderer_.reset();
    if (window_)
        SDL_DestroyWindow(window_);
    window_ = nullptr;
    SDL_Vulkan_UnloadLibrary();
    SDL_Quit();
    initialized_ = false;
}
void ClientApp::setupHud() {
    std::filesystem::create_directories(settingsDir());
    fontRasterScale_ = 2.f;
    ImFontConfig config;
    config.SizePixels = 13 * fontRasterScale_;
    ImGui::GetIO().Fonts->AddFontDefault(&config);
    hud_.setIniPath(imguiIniPath());
    ImGui::LoadIniSettingsFromDisk(imguiIniPath().c_str());
    // SDL reports UI coordinates in logical points; the backend supplies framebuffer scaling.
    displayScale_ = 1;
    hud_.rescaleLayout(savedDisplayScale_, displayScale_);
    hud_.setup(renderer_.get());
    applyUiScale();
}
void ClientApp::applyUiScale() { hud_.applyScale(uiScale_, 1, fontRasterScale_); }
void ClientApp::setRenderScale(float scale) {
    graphicsSettings_.renderScale = yonder::clampRenderScale(scale);
    if (renderer_) renderer_->setRenderScale(graphicsSettings_.renderScale);
    saveSettings();
}
void ClientApp::syncFramebuffer() {
    int w, h;
    SDL_Vulkan_GetDrawableSize(window_, &w, &h);
    if (w <= 0 || h <= 0)
        return;
    if (unsigned(w) != lastFbW_ || unsigned(h) != lastFbH_) {
        lastFbW_ = w;
        lastFbH_ = h;
        camera_.aspect = float(w) / h;
        renderer_->resized();
    }
}
void ClientApp::run(uint32_t frames, const std::string &screenshot, bool resizeTest) {
    using Clock = std::chrono::steady_clock;
    auto previous = Clock::now(), started = previous;
    uint32_t rendered = 0;
    const bool captureBatch=!avatarCaptures_.empty();
    unsigned caseFrames=0,caseIndex=0;bool caseApplied=false,caseTiming=false;
    auto caseStarted=started;
    bool resize1 = false, resize2 = false;
    auto diagnosticCamera = camera_;
    bool useDiagnosticCamera = false;
    if (std::getenv("YONDER_GPU_TRACE")) {
        if (const char* pose = std::getenv("YONDER_GPU_CAMERA")) {
            std::istringstream input(pose);
            if (!(input >> diagnosticCamera.position.x >> diagnosticCamera.position.y >> diagnosticCamera.position.z >>
                  diagnosticCamera.yaw >> diagnosticCamera.pitch) ||
                !std::isfinite(diagnosticCamera.position.x) || !std::isfinite(diagnosticCamera.position.y) ||
                !std::isfinite(diagnosticCamera.position.z) || !std::isfinite(diagnosticCamera.yaw) ||
                !std::isfinite(diagnosticCamera.pitch))
                throw std::runtime_error("YONDER_GPU_CAMERA requires finite x y z yaw pitch");
            useDiagnosticCamera = true;
        }
    }
    while (running_ && (!frames || rendered < frames)) {
        SDL_Event event;
        while (SDL_PollEvent(&event)) {
            ImGui_ImplSDL2_ProcessEvent(&event);
            if (event.type == SDL_QUIT)
                running_ = false;
            if (event.type == SDL_WINDOWEVENT) {
                if (event.window.event == SDL_WINDOWEVENT_FOCUS_LOST) {
                    releaseMovementKeys();
                    looking_ = false;
                    SDL_SetRelativeMouseMode(SDL_FALSE);
                }
                if (event.window.event == SDL_WINDOWEVENT_SIZE_CHANGED ||
                    event.window.event == SDL_WINDOWEVENT_RESTORED)
                    renderer_->resized();
            }
            if (preview_) { preview_->event(event); continue; }
            if (event.type == SDL_KEYDOWN && !event.key.repeat)
                keyPressed(event.key);
            if (event.type == SDL_KEYUP)
                keyReleased(event.key);
            if (event.type == SDL_MOUSEMOTION)
                mouseMoved(event.motion);
            if (event.type == SDL_MOUSEBUTTONDOWN)
                mousePressed(event.button);
            if (event.type == SDL_MOUSEBUTTONUP)
                mouseReleased(event.button);
        }
        if (!running_)
            break;
        auto now = Clock::now();
        const double elapsedSeconds = std::chrono::duration<double>(now - previous).count();
        float dt = std::clamp(float(elapsedSeconds), .00001f, .1f);
        previous = now;
        if (resizeTest && rendered >= 30 && !resize1) {
            SDL_SetWindowSize(window_, 960, 640);
            resize1 = true;
        }
        if (resizeTest && rendered >= 60 && !resize2) {
            SDL_SetWindowSize(window_, 1280, 800);
            resize2 = true;
        }
        syncFramebuffer();
        if(captureBatch && !caseApplied) {
            const auto& shot=avatarCaptures_.front();
            if(previewScene_!=shot.scene) {preview_->load(world_,camera_,shot.scene);previewScene_=shot.scene;}
            preview_->reviewOutfit(world_,shot.outfit);
            preview_->reviewAnimation(world_,shot.clip,shot.seconds);
            caseApplied=true;
        }
        const auto updatesStarted = Clock::now();
        tick(dt, elapsedSeconds);
        hud_.cpuUpdatesMs = std::chrono::duration<double, std::milli>(Clock::now() - updatesStarted).count();
        if (SDL_GetWindowFlags(window_) & SDL_WINDOW_MINIMIZED) {
            SDL_Delay(16);
            continue;
        }
        renderer_->beginUi();
        if (preview_) { if(!captureBatch)preview_->draw(world_, camera_); }
        else drawHud();
        ImGui::Render();
        const auto extractionStarted = Clock::now();
        // Diagnostic render pose only; never changes the player's server position.
        if (useDiagnosticCamera) {
            camera_.position = diagnosticCamera.position;
            camera_.yaw = diagnosticCamera.yaw;
            camera_.pitch = diagnosticCamera.pitch;
        }
        auto scene = world_.extract(camera_);
        if (preview_) preview_->appendScene(scene);
        hud_.cpuExtractionMs = std::chrono::duration<double, std::milli>(Clock::now() - extractionStarted).count();
        // Preview captures must contain the imported models, not their loading
        // placeholders. Count capture frames only after asynchronous import.
        const bool captureReady = !preview_ || (screenshot.empty() && !captureBatch) || world_.assetsReady();
        if(captureBatch && captureReady && !caseTiming) {caseStarted=Clock::now();caseTiming=true;}
        // Require multiple successful frames and >3 mirror refresh periods.
        // This also drains frames already in flight from the previous pose.
        const bool batchShot=captureBatch && captureReady && caseFrames+1>=avatarCaptures_.front().frames &&
            std::chrono::duration<double>(Clock::now()-caseStarted).count()>=.15;
        const std::string target=batchShot?avatarCaptures_.front().path:
            frames && captureReady && rendered+1==frames?screenshot:std::string{};
        if (renderer_->draw(scene, ImGui::GetDrawData(), target)) {
            if (loading_ && loggedIn_ && loadingSnapshotReceived_ && loadingInventoryReceived_ && world_.assetsReady() &&
                world_.initialViewReady(localX_, localY_) && renderer_->sceneUploadsReady()) {
                // Upload and present complete scenery behind the overlay before
                // allowing input or revealing the first playable frame.
                if (++loadingReadyFrames_ >= 2) loading_ = false;
            } else loadingReadyFrames_ = 0;
            if (captureReady) {++rendered;if(captureBatch)++caseFrames;}
            if(batchShot) {
                std::cout<<"Avatar capture index="<<caseIndex++<<" frames="<<caseFrames
                    <<" elapsed="<<std::chrono::duration<double>(Clock::now()-caseStarted).count()
                    <<" validation_errors="<<validationErrors()<<" path="<<std::quoted(target)<<std::endl;
                avatarCaptures_.pop_front();caseFrames=0;caseApplied=false;caseTiming=false;
                if(avatarCaptures_.empty())break;
            }
        } else
            SDL_Delay(8);
    }
    if (frames || captureBatch)
        std::cout << "Client frames=" << rendered
                  << " elapsed=" << std::chrono::duration<double>(Clock::now() - started).count()
                  << " chunks=" << world_.loadedChunkCount() << " trees=" << world_.treeCount()
                  << " candidates=" << renderer_->stats().candidates << " visible=" << renderer_->stats().visible
                  << " indirect_draws=" << renderer_->stats().draws << " validation_errors=" << validationErrors()
                  << '\n';
}
unsigned ClientApp::validationErrors() const { return renderer_ ? renderer_->validationErrors() : 0; }
void ClientApp::renderTrailer(const std::string& shot, const std::string& directory, unsigned fps, unsigned frames) {
    if(!yonder::TrailerScene::validShot(shot) || fps<1 || fps>120 || !frames || frames>72000)
        throw std::invalid_argument("Invalid trailer capture options");
    const auto output=std::filesystem::absolute(directory);
    if(std::filesystem::exists(output) && !std::filesystem::is_empty(output))
        throw std::runtime_error("Trailer frame directory must be empty: "+output.string());
    std::filesystem::create_directories(output);
    offline_=true;loginVisible_=false;audio_.close();
    yonder::TrailerScene trailer;trailer.load(world_,shot);
    SDL_SetWindowTitle(window_,("Yonder Trailer — "+shot).c_str());
    SDL_ShowCursor(SDL_DISABLE);
    const float dt=1.f/fps;
    unsigned frame=0,warmed=0;
    const auto started=std::chrono::steady_clock::now();
    while(frame<frames) {
        SDL_Event event;
        while(SDL_PollEvent(&event)) {
            if(event.type==SDL_QUIT || (event.type==SDL_KEYDOWN && event.key.keysym.sym==SDLK_ESCAPE))
                throw std::runtime_error("Trailer capture cancelled; completed frames are preserved");
            if(event.type==SDL_WINDOWEVENT && event.window.event==SDL_WINDOWEVENT_SIZE_CHANGED)renderer_->resized();
        }
        if(SDL_GetWindowFlags(window_)&SDL_WINDOW_MINIMIZED) {SDL_Delay(16);continue;}
        syncFramebuffer();
        // WorldView prepares two terrain/surface pages per tick. Allow every
        // fixture page to drain after model import as well as GPU residency.
        const bool ready=warmed>=(shot=="coastal-camp"?240u:64u);
        const double duration=double(frames)/fps;
        trailer.pose(world_,camera_,ready?double(frame)/fps:0,duration);
        // The local-map still also settles seated poses while its larger terrain
        // export prepares. Fixed-step trailer clips keep their clocks frozen.
        world_.tick(shot=="coastal-camp"?.05f:0,shot=="coastal-camp"?.05:0);
        world_.tickVessels(0);
        auto scene=world_.extract(camera_);trailer.append(scene);
        std::ostringstream filename;filename<<"frame-"<<std::setfill('0')<<std::setw(6)<<frame<<".bmp";
        if(renderer_->draw(scene,nullptr,ready?(output/filename.str()).string():std::string{})) {
            if(renderer_->stats().residentBytes>=kTrailerResidencyBudget)
                throw std::runtime_error("Trailer exceeds its 1 GiB asset residency budget; simplify the staged scene before recording");
            if(ready) {
                ++frame;
                world_.tick(dt,dt);world_.tickVessels(dt);
                if(frame%fps==0)std::cout<<"Trailer "<<shot<<" "<<frame<<"/"<<frames
                    <<" resident_bytes="<<renderer_->stats().residentBytes<<std::endl;
            } else if(world_.assetsReady() && renderer_->sceneUploadsReady())++warmed;
        } else SDL_Delay(8);
        if(!ready && std::chrono::duration<double>(std::chrono::steady_clock::now()-started).count()>180)
            throw std::runtime_error("Trailer assets did not become ready within 180 seconds");
    }
    if(validationErrors())throw std::runtime_error("Trailer capture had Vulkan validation errors");
    std::ofstream manifest(output/"capture.json");
    manifest<<"{\n  \"shot\": \""<<shot<<"\",\n  \"fps\": "<<fps<<",\n  \"frames\": "<<frames
        <<",\n  \"width\": "<<lastFbW_<<",\n  \"height\": "<<lastFbH_
        <<",\n  \"resident_bytes\": "<<renderer_->stats().residentBytes
        <<",\n  \"audio\": false,\n  \"validation_errors\": 0\n}\n";
    if(!manifest)throw std::runtime_error("Could not write trailer capture manifest");
}
void ClientApp::assetPreview(int scene, const std::string &focus,const std::string &clip,float clipTime,const std::string &outfit) {
    offline_ = true;
    loginVisible_ = false;
    preview_ = std::make_unique<AssetPreview>();
    preview_->load(world_, camera_, scene);
    previewScene_=scene;
    if(!clip.empty())preview_->reviewAnimation(world_,clip,clipTime);
    if(!outfit.empty())preview_->reviewOutfit(world_,outfit);
    if (!focus.empty() && !preview_->inspect(camera_, focus))
        throw std::runtime_error("Preview asset not found: " + focus);
    SDL_SetWindowTitle(window_, "Yonder Asset Preview");
}
void ClientApp::avatarCaptures(const std::string& manifest) {
    if(!preview_ || (previewScene_!=9 && previewScene_!=10 && previewScene_!=11))throw std::runtime_error("Avatar captures require an equipment preview");
    std::ifstream input(manifest);if(!input)throw std::runtime_error("Cannot open avatar capture manifest");
    avatarCaptures_=readAvatarCaptures(input);
}
void ClientApp::tick(float dt, double elapsedSeconds) {
    if (preview_) { preview_->tick(world_, camera_, dt); return; }
    // Advance from real elapsed time before applying a newly received clock.
    // Movement's clamped dt must not slow shared wildlife after a stalled frame.
    world_.advanceAmbientClock(elapsedSeconds < 0 ? double(dt) : elapsedSeconds);
    fps_ = fps_ > 1 ? fps_ * .9f + .1f / dt : 1 / dt;
    if (!offline_ && (net_.connected() || loggedIn_)) {
        std::vector<Incoming> messages;
        if (!net_.poll(messages)) {
            loggedIn_ = false;
            hud_.tradeVisible=false; hud_.documentVisible=false; hud_.autoPrinting=false;hud_.documentDropMode=-1;
            hud_.documentText.clear(); hud_.documentClue.clear();
            stopMovementInput();
            clearActionTimer();
            showLogin();
            if (loginStatus_.rfind("Login failed:", 0) != 0)
                loginStatus_ = "Disconnected. Sign in to reconnect.";
        } else
            for (const auto &message : messages)
                handleIncoming(message);
    }
    if (loggedIn_ && !offline_ && civicArrivalChecks_>0) {
        civicArrivalDelay_-=dt;
        if(civicArrivalDelay_<=0) {
            net_.sendBytes(yonder::encodeCivic(0,0,0,""));
            --civicArrivalChecks_; civicArrivalDelay_=3;
        }
    }
    hud_.currentSpeedKms = 0;
    if (loggedIn_) {
        const float previousX = localX_, previousY = localY_;
        if (offline_) {
            const float speed = .5f * dt;
            localX_ +=
                speed * (std::sin(camYaw_) * (int(keyW_ || autoWalk_) - int(keyS_)) + std::cos(camYaw_) * (int(keyD_) - int(keyA_)));
            localY_ +=
                speed * (std::cos(camYaw_) * (int(keyW_ || autoWalk_) - int(keyS_)) - std::sin(camYaw_) * (int(keyD_) - int(keyA_)));
            localZ_ = world_.standY(localX_, localY_);
            updateCamera(dt);
        } else {
            const bool blocked=gameplayKeysBlocked();
            world_.vesselInput(localId_,camYaw_,blocked?0:int(keyW_ || autoWalk_)-int(keyS_),blocked?0:int(keyD_)-int(keyA_),condition_.stamina>0,2.f*hud_.burden.speed);
            world_.tickVessels(dt);
            tickLocalMove(dt);
        }
        world_.updateLocalPlayerPose(localId_, localX_, localY_, localZ_, hud_.equipment.mount ? localYaw_ : camYaw_);
        // Horizontal positions are in 4-metre tiles; report actual ground speed.
        if (dt > 0 && !hud_.deathVisible)
            hud_.currentSpeedKms = std::hypot(localX_ - previousX, localY_ - previousY) * .004f / dt;
        tickVitals(dt);
        tickActionTimer(dt);
        if (!looking_ && !hud_.menuOpen && !yonder::Hud::wantCaptureMouse())
            updateHover();
    }
    world_.tick(dt, 0);
    const bool audioFocused = window_ && (SDL_GetWindowFlags(window_) & SDL_WINDOW_INPUT_FOCUS) &&
        !(SDL_GetWindowFlags(window_) & SDL_WINDOW_MINIMIZED);
    tickAudio(dt, audioFocused);
    clockAcc_ += dt;
    if (clockAcc_ > 1) {
        clockAcc_ = 0;
        refreshTitle();
    }
}
void ClientApp::tickAudio(float dt, bool focused) {
    yonder::WorldAudioFrame frame;
    if (loggedIn_ && !loginVisible_ && !loading_ && !preview_) {
        frame = world_.audioFrame(localX_, localY_, localZ_, camYaw_);
        frame.action = actionActive_ && !hud_.deathVisible ? actionId_ : 0;
        frame.actionElapsed = actionElapsed_;
        const auto rest = world_.restState(localId_);
        const int forward = int(keyW_ || autoWalk_) - int(keyS_);
        const int strafe = int(keyD_) - int(keyA_);
        frame.footsteps = frame.active && (forward || strafe) && !hud_.deathVisible &&
            !localShip_ && !hud_.equipment.mount && locomotion_.mode != 2 && !(rest && rest->mode) && !gameplayKeysBlocked();
    }
    audio_.update(frame, dt, audioSettings_, focused);
}
void ClientApp::updateHover() {
    if (!loggedIn_)
        return;
    int w, h;
    SDL_GetWindowSize(window_, &w, &h);
    if (w < 1 || h < 1)
        return;
    hover_ = world_.pick(camera_.ray(float(mouseX_) / w, float(mouseY_) / h), localX_, localY_);
    world_.setHighlight(hover_.kind==yonder::WorldPick::Kind::None && yonder::movementNow()<trapHighlightUntil_ ? trapHighlight_ : hover_);
}
void ClientApp::updateCamera() { updateCamera(100); }
void ClientApp::updateCamera(float dt) {
    const bool swimming = !localShip_ && !hud_.equipment.mount && !world_.undergroundAt(localX_, localY_, localZ_) && world_.inWater(localX_, localY_);
    if (!localShip_ && swimming != wasSwimming_ && dt < 1)
        visEyeHeight_ -= (localZ_ - lastLocalZ_);
    wasSwimming_ = swimming;
    lastLocalZ_ = localZ_;
    visEyeHeight_ += ((swimming ? kSwimEyeHeight : kEyeHeight) - visEyeHeight_) *
                     (1 - std::exp(-std::max(0.f, dt) / (swimming ? .55f : .35f)));
    if (localShip_) visEyeHeight_ = kEyeHeight;
    camera_.position = {double(localX_) * 4, localZ_ + visEyeHeight_, -double(localY_) * 4};
    if (world_.restViewActive(localId_) || world_.mountedHorse(localId_))
        camera_.position = glm::dvec3(double(localX_) * 4, localZ_, -double(localY_) * 4) +
                           glm::dvec3(world_.playerEyeOffset(localId_));
    hud_.swimming = swimming;
    hud_.diveDepth = swimming ? std::max(0.f,world_.waterMetres()-float(camera_.position.y)) : 0.f;
    camera_.yaw = camYaw_;
    camera_.pitch = camPitch_;
}
void ClientApp::demo(bool civic) {
    offline_ = true;
    loggedIn_ = true;
    loginVisible_ = false;
    localId_ = 1;
    localX_ = 32;
    localY_ = 22;
    camYaw_ = 0;
    camPitch_ = -.05f;
    user_ = "Renderer test";
    yonder::ZoneSnapshot snapshot;
    snapshot.width = snapshot.height = 128;
    snapshot.waterHeight = -10;
    world_.applySnapshot(snapshot);
    world_.addPlayer({1, 32, 22, 2, 0, user_}, true);
    yonder::Climate climate;
    climate.timeOfDayMs = 10800000;
    world_.applyClimate(climate);
    for (uint16_t cy = 0; cy < 4; ++cy)
        for (uint16_t cx = 0; cx < 4; ++cx) {
            yonder::ChunkData c;
            c.x = cx;
            c.y = cy;
            c.tileW = c.tileH = 32;
            for (int y = 0; y <= 32; ++y)
                for (int x = 0; x <= 32; ++x) {
                    float wx = cx * 32 + x, wy = cy * 32 + y;
                    c.corners.push_back(
                        {int32_t(20 * std::sin(wx * .04f) * std::cos(wy * .05f)), yonder::Material::Grass});
                }
            world_.applyChunk(c);
        }
    for (uint64_t i = 0; i < 1800; ++i) {
        uint32_t h = uint32_t(i) * 1664525u + 1013904223u;
        yonder::WorldTree t;
        t.id = i + 100;
        t.tileX = uint16_t(2 + h % 124);
        t.tileY = uint16_t(2 + (h / 127) % 124);
        t.scale = uint8_t(90 + h % 90);
        t.yaw = uint8_t(h % 256);
        if (std::hypot(float(t.tileX) - 32, float(t.tileY) - 25) > 6)
            world_.spawnTree(t);
    }
    for (int i = 0; i < 16; ++i) {
        yonder::GroundItem item;
        item.id = 5000 + i;
        item.type = yonder::ItemType(i + 23);
        item.tileX = uint16_t(29 + i % 8);
        item.tileY = uint16_t(25 + i / 8);
        world_.spawnItem(item);
    }
    world_.addPlayer({2, 33, 27, world_.standY(33, 27), 3.14f, "Test player"}, false);
    yonder::GroundItem animal;
    animal.id = (uint64_t(5) << 56) | 1;
    animal.type = yonder::ItemType(146);
    animal.tileX = 35;
    animal.tileY = 27;
    yonder::RenderPart part;
    part.type = 146;
    animal.renderParts.push_back(part);
    world_.spawnItem(animal);
    for (int i = 0; i < 12; ++i) {
        yonder::InvItem item;
        item.id = 6000 + i;
        item.type = yonder::ItemType(i + 23);
        inventory_.push_back(item);
    }
    if(civic) {
        hud_.openCivic(2200,{6,0,0,0,6100});
        // Offline fixtures exercise the same single-purpose views as world actions.
        if(const char* view=std::getenv("YONDER_CIVIC_PREVIEW_TAB")) {
            const std::string name=view;
            if(name=="Founding") hud_.openCivic(2201,{1,32,25,0,0});
            else if(name=="Markets") hud_.openCivic(2236,{4,0,0,0,9011});
            else if(name=="Courts") hud_.openCivic(2219,{4,0,0,0,9030});
            else if(name=="Applications") hud_.openCivic(2235,{4,0,0,0,9001});
            else if(name=="Guards") hud_.openCivic(2230,{4,0,0,0,9001});
        }
        hud_.civicReady=true; hud_.civicRefresh=false;
        hud_.civicSummary="Offline preview | Alignment: 0 | Lawful | Lawkeeper: 1.0\nSettlement: Alderbrook\nKingdoms emerge automatically. Towers can be attacked at any time.";
        hud_.civicRecords={
            {1,0,9001,9010,32,22,16,"Alderbrook","Leader: Rowan | Active residents: 12\nKingdom of Alderbrook | Lawful\nGuard service: Accepting payments | 1 silver per slot per day. Maximum 10 guards."},
            {1,0,9002,9010,69,22,16,"Stoneford","Leader: Ash | Active residents: 8"},
            {2,0,9003,9001,36,26,40,"West watchtower","Quality: 50 | Capacity: 5\nGuards at home: 3 | Deployed: 2 | Attackable at any time"},
            {2,0,9004,9002,73,26,40,"East watchtower","Quality: 50 | Capacity: 5\nGuards at home: 3 | Deployed: 2 | Attackable at any time"},
            {3,0,9010,0,0,0,0,"Kingdom of Alderbrook","Leader: Rowan | Capital: Alderbrook\nSales tax: 5%"},
            {7,0,9011,9001,34,24,1,"Alderbrook market","Completed market. Guard service: 1 silver per slot per day."},
            {12,0,1,9001,0,0,0,"Guard slot 1","Guard alive; replacements unfunded. Renew this slot to fund replacements."},
            {10,0,9020,9001,40,40,16,"Starter refuge","Controller: Alderbrook. Newcomers continue arriving under its current ruler."}};
    }
    pushChat(ChatKind::System, "Offline rendering fixture — live gameplay connects through the login screen.");
    localZ_ = world_.standY(localX_, localY_);
    updateCamera();
}
void ClientApp::loadSettings() {
    std::ifstream f(settingsPath());
    if (!f)
        return;
    std::string line;
    while (std::getline(f, line)) {
        std::istringstream setting(line);
        std::string key;
        if (!(setting >> key)) continue;
        if (key == "ui_scale") {
            float v = 1.0f;
            if (setting >> v && std::isfinite(v))
                uiScale_ = std::max(0.5f, std::min(3.0f, v));
        } else if (key == "ui_display_scale") {
            float value = 1.f;
            if (setting >> value && std::isfinite(value))
                savedDisplayScale_ = std::clamp(value, 1.f, 4.f);
        } else if (key == "render_scale") {
            float value = 1.f;
            std::string extra;
            if (setting >> value && std::isfinite(value) && !(setting >> extra))
                graphicsSettings_.renderScale = yonder::clampRenderScale(value);
        } else if (key == "audio_master" || key == "audio_ambience" || key == "audio_effects") {
            float value = 0;
            if (setting >> value && std::isfinite(value)) {
                value = std::clamp(value, 0.f, 1.f);
                if (key == "audio_master") audioSettings_.master = value;
                else if (key == "audio_ambience") audioSettings_.ambience = value;
                else audioSettings_.effects = value;
            }
        } else if (key == "audio_muted" || key == "audio_mute_unfocused") {
            int value = 0;
            if (setting >> value) {
                if (key == "audio_muted") audioSettings_.muted = value != 0;
                else audioSettings_.muteUnfocused = value != 0;
            }
        } else if (key == "user") {
            std::string v;
            if (setting >> v && user_.empty())
                user_ = v;
        }
    }
}

void ClientApp::saveSettings() {
    const std::string path = settingsPath();
    const std::string dir = settingsDir();
#if defined(_WIN32)
    _mkdir(dir.c_str());
#else
    ::mkdir(dir.c_str(), 0755);
#endif
    std::ofstream f(path);
    if (!f)
        return;
    f << "ui_scale " << uiScale_ << "\n";
    f << "ui_display_scale " << displayScale_ << "\n";
    f << "render_scale " << yonder::clampRenderScale(graphicsSettings_.renderScale) << "\n";
    f << "audio_master " << audioSettings_.master << "\n";
    f << "audio_ambience " << audioSettings_.ambience << "\n";
    f << "audio_effects " << audioSettings_.effects << "\n";
    f << "audio_muted " << audioSettings_.muted << "\n";
    f << "audio_mute_unfocused " << audioSettings_.muteUnfocused << "\n";
    if (!user_.empty())
        f << "user " << user_ << "\n";
}

void ClientApp::showLogin() {
    audio_.stopEmotes();
    loginVisible_ = true;
    loading_ = loadingSnapshotReceived_ = loadingInventoryReceived_ = false;
    loadingReadyFrames_ = 0;
    skillsReceived_ = false;
    localShip_=0;hud_.vessel.reset();hud_.vesselPlacementAction=0;world_.removeItem(0);
    hud_.deathVisible = hud_.respawnPending = false;
    hud_.civicVisible=false; hud_.civicPending=false; hud_.civicPendingAction=0;
    looking_ = false;
    setChatFocus(false);
}

void ClientApp::hideLogin() { loginVisible_ = false; }

void ClientApp::tryConnect() {
    showLogin();
    if (user_.empty() || pass_.empty()) {
        loginStatus_ = "Enter a name and password.";
        return;
    }
    if (user_.size() > 16 || pass_.size() > 64) {
        loginStatus_ = "Name or password is too long.";
        return;
    }
    stopMovementInput();
    net_.close();
    loggedIn_ = false;
    loginStatus_ = "Connecting...";
    if (!net_.connectTo(host_, port_)) {
        loginStatus_ = "Could not reach the server.";
        return;
    }
    net_.sendBytes(yonder::encodeHandshake(yonder::kProtocolVersion));
}

void ClientApp::startActionTimer(uint16_t id, const std::string &label, uint32_t durationMs) {
    actionActive_ = true;
    actionId_ = id;
    actionStopsOnMove_ = (id == 10 || id == 11);
    actionLabel_ = label.empty() ? "Action" : label;
    actionDuration_ = std::max(0.001f, durationMs / 1000.f);
    actionElapsed_ = 0.f;
    if (climbingRope()) {
        stopMovementInput();
        localMovement_.reset(authX_, authY_, yonder::movementNow(), authZ_);
    }
}

void ClientApp::clearActionTimer() {
    actionActive_ = false;
    actionStopsOnMove_ = false;
    actionElapsed_ = 0.f;
}

void ClientApp::sendStopAction() {
    if (!actionActive_ && !hud_.autoPrinting && !hud_.documentPending && hud_.queuedActions == 0 && !hud_.combat.target)
        return;
    hud_.autoPrinting=false;
    clearActionTimer();
    if (net_.connected()) {
        yonder::ContextTarget t;
        net_.sendBytes(yonder::encodeContextAct(0, t));
    }
}

void ClientApp::tickActionTimer(float dt) {
    if (!actionActive_)
        return;
    actionElapsed_ = std::min(actionDuration_, actionElapsed_ + dt);
}

void ClientApp::tickVitals(float dt) {
    auto ease = [dt](float vis, float target) {
        const float k = 1.f - std::exp(-14.f * dt);
        return vis + (target - vis) * k;
    };
    float total = 0.f;
    for (int i = 0; i < yonder::kBodyPartCount; ++i)
        total += condition_.damage[i];
    visDamage_ = ease(visDamage_, total);
    visStamina_ = ease(visStamina_, condition_.stamina);
    visHunger_ = ease(visHunger_, condition_.hunger);
    visThirst_ = ease(visThirst_, condition_.thirst);
    visMalnutrition_ = ease(visMalnutrition_, condition_.malnutrition);
    visTemperature_ = ease(visTemperature_, condition_.temperature);
}

void ClientApp::setInvVisible(bool on) { invVisible_ = on; }

void ClientApp::setSkillsVisible(bool on) { skillsVisible_ = on; }

void ClientApp::syncHud() {
    hud_.loginVisible = loginVisible_;
    hud_.loading = loading_;
    hud_.user = &user_;
    hud_.pass = &pass_;
    hud_.loginStatus = loginStatus_;
    hud_.invVisible = invVisible_;
    hud_.skillsVisible = skillsVisible_;
    hud_.chatFocus = chatFocus_;
    hud_.chatDraft = &chatDraft_;
    hud_.chatLines = &chatLines_;
    hud_.civicX = localX_; hud_.civicY = localY_;
    hud_.inventory = &inventory_;
    hud_.selected = selected_;
    hud_.containerOpen = containerOpen_;
    hud_.containerId = containerId_;
    hud_.containerTitle = containerTitle_;
    hud_.containerItems = &containerItems_;
    hud_.skills = skills_;
    hud_.condition = condition_;
    hud_.visDamage = visDamage_;
    hud_.visStamina = visStamina_;
    hud_.visHunger = visHunger_;
    hud_.visThirst = visThirst_;
    hud_.visMalnutrition = visMalnutrition_;
    hud_.visTemperature = visTemperature_;
    hud_.actionActive = actionActive_;
    hud_.actionLabel = actionLabel_;
    hud_.actionDuration = actionDuration_;
    hud_.actionElapsed = actionElapsed_;
    hud_.menuX = menuX_;
    hud_.menuY = menuY_;
    hud_.menuAll = &menuAll_;
    hud_.contextDocumentId=menuTarget_.id;
    hud_.contextTarget=menuTarget_;
    hoverLabel_ = hover_.label;
    if (const auto *tool = activeItem())
        hoverLabel_ += world_.terrainInspectionLabel(hover_, localX_, localY_, skills_.digging, tool->type);
    hud_.hoverLabel = (hover_.kind != WorldPick::Kind::None) ? hoverLabel_.c_str() : nullptr;
    hud_.uiScale = uiScale_;
    hud_.audioSettings = audioSettings_;
    hud_.graphicsSettings = graphicsSettings_;
    hud_.fsr2Supported = renderer_ && renderer_->capabilities().fsr2;
    if (renderer_) hud_.graphicsSettings.renderScale = renderer_->renderScale();
    hud_.fps = fps_;
}

void ClientApp::drawHud() {
    syncHud();
    if (loading_ || loginVisible_) drawLoadingScreen();
    yonder::HudCallbacks cb;
    cb.quit = [this]() { running_ = false; };
    cb.audioChanged = [this](const yonder::AudioSettings& settings) {
        audioSettings_ = settings;
        saveSettings();
    };
    cb.graphicsChanged = [this](const yonder::GraphicsSettings& settings) {
        setRenderScale(settings.renderScale);
    };
    cb.pourFluid=[this](yonder::EntityId source,yonder::EntityId target,yonder::ItemType fluid) {
        net_.sendBytes(yonder::encodePourFluid(source,target,fluid));
    };
    cb.tradeCommand = [this](uint8_t op,yonder::EntityId id,uint32_t rev,yonder::EntityId item,uint32_t qty) { net_.sendBytes(yonder::encodeTrade(op,id,rev,item,qty)); };
    cb.identityCommand = [this](uint8_t op,yonder::EntityId target,const std::string& text) {
        const auto tool=op!=0 && hud_.selected<inventory_.size()?inventory_[hud_.selected].id:0;
        return net_.sendBytes(yonder::encodeIdentity(op,target,tool,text));
    };
    cb.documentCommand = [this](uint8_t op,yonder::EntityId id,yonder::EntityId aux,const std::string& text) {
        if(op==0 && (!hud_.documentVisible || hud_.documentId!=id)) {
            hud_.documentMode=yonder::Hud::DocumentMode::Read;hud_.documentId=id;
            hud_.documentVisible=true;hud_.documentReady=false;hud_.documentText.clear();hud_.documentClue.clear();
        }
        if(net_.sendBytes(yonder::encodeDocument(op,id,aux,text))) {
            if(op>=1 && op<=3) {hud_.submittedWriting=text;hud_.submittedWritingTarget=id;hud_.documentPending=true;}
            if(op==13) {hud_.autoPrinting=true;hud_.documentPress=aux;}
        }
    };
    cb.civicContext = [this](uint16_t action,const yonder::ContextTarget& target,uint64_t argument,uint64_t auxiliary,const std::string& text) {
        if(offline_) return false;
        if(net_.sendBytes(yonder::encodeCivicContext(action,target,argument,auxiliary,text))) return true;
        pushChat(ChatKind::Fail,"The action could not be queued; please try again.");
        return false;
    };
    cb.respawn = [this](bool atBody) { confirmRespawn(atBody); };
    cb.tryConnect = [this]() { tryConnect(); };
    cb.sendChat = [this]() { sendChat(); };
    cb.selectSlot = [this](uint8_t slot) {
        if (net_.connected())
            net_.sendBytes(yonder::encodeSelect(slot));
    };
    cb.queryInvContext = [this](yonder::EntityId itemId) { requestInvMenu(itemId); };
    cb.containerCommand = [this](uint8_t op, yonder::EntityId container, yonder::EntityId item) {
        if (!net_.sendBytes(yonder::encodeContainerCommand(op,container,item)))
            pushChat(ChatKind::Fail, "Could not queue the item transfer. Please try again.");
    };
    cb.containerTransfer = [this](yonder::EntityId source, yonder::EntityId target, const std::vector<yonder::EntityId>& items) {
        if (items.size()>yonder::kMaxContainerTransferItems)
            pushChat(ChatKind::Fail, "Select at most 60 items to transfer together.");
        else if (!net_.sendBytes(yonder::encodeContainerTransfer(source,target,items)))
            pushChat(ChatKind::Fail, "Could not queue the item transfer. Please try again.");
    };
    cb.openInvContainer = [this](yonder::EntityId itemId) { sendContextAction(6, {6,0,0,0,itemId}); };
    cb.activateContainedWater = [this](yonder::EntityId itemId) { sendContextAction(920, {9,0,0,0,itemId}); };
    cb.queryContainedContext = [this](yonder::EntityId itemId) { requestContainedMenu(itemId); };
    cb.queryWoundContext = [this](uint8_t part, uint32_t woundIndex) { requestWoundMenu(part, woundIndex); };
    cb.runMenu = [this](uint16_t act) { runMenu(act); };
    cb.closeMenu = [this]() { closeMenu(); };
    cb.combatCommand = [this](uint8_t op, yonder::EntityId id) {
        net_.sendBytes(yonder::encodeCombat(op, ++combatSequence_, id));
    };
    cb.animalCommand = [this](uint8_t op, yonder::EntityId id, yonder::EntityId mate, const std::string &name) {
        net_.sendBytes(yonder::encodeAnimalCommand(op, id, mate, name));
    };
    cb.vesselPlacement = [this](bool confirm) {
        if(confirm) net_.sendBytes(yonder::encodeContextAct(hud_.vesselPlacementAction,{6,0,0,0,hud_.vesselPlacementTarget}));
        hud_.vesselPlacementAction=0;
        world_.removeItem(0);
    };
    cb.inspectAnimal = [this](yonder::EntityId id) { sendContextAction(1, {11, 0, 0, 0, id}); };
    hud_.draw(cb);
    if (hud_.quitConfirmationOpen) {
        stopMovementInput();
        looking_ = false;
    }
    invVisible_ = hud_.invVisible;
    skillsVisible_ = hud_.skillsVisible;
    const bool cancelledInlineOpen = containerOpenPending_ && hud_.inlineContainerId == requestedContainerId_ &&
        hud_.inlineContainerId && !hud_.inlineContainerExpanded;
    if ((containerOpen_ && !hud_.containerOpen) || cancelledInlineOpen) {
        net_.sendBytes(yonder::encodeContainerCommand(0,cancelledInlineOpen ? requestedContainerId_ : containerId_));
        containerOpenPending_ = false;
    }
    containerOpen_ = hud_.containerOpen;
    if (hud_.chatFocus && !chatFocus_)
        stopMovementInput();
    chatFocus_ = hud_.chatFocus;
    loginVisible_ = hud_.loginVisible;
    // Resolve after drawing so UI items and text focus reflect this frame's input.
    if (repeatRequested_) {
        repeatRequested_ = false;
        repeatLastAction();
    }
}

void ClientApp::drawLoadingScreen() {
    const auto* viewport = ImGui::GetMainViewport();
    const auto origin = viewport->Pos, size = viewport->Size;
    auto* draw = ImGui::GetBackgroundDrawList();
    draw->AddRectFilled(origin, ImVec2(origin.x + size.x, origin.y + size.y), IM_COL32(19, 25, 24, 255));
    if (!loading_) return;
    const float scale = ImGui::GetFontSize() / 13.f;
    const float centreX = origin.x + size.x * .5f, centreY = origin.y + size.y * .46f;
    auto centred = [&](const char* text, float y, ImU32 colour) {
        const auto extent = ImGui::CalcTextSize(text);
        draw->AddText(ImVec2(centreX - extent.x * .5f, y), colour, text);
    };
    centred("Y O N D E R", centreY - 44 * scale, IM_COL32(221, 211, 177, 255));
    centred("Entering the world", centreY, IM_COL32(235, 236, 224, 255));
    const char* detail = !loadingSnapshotReceived_ ? "Receiving the landscape..." :
        !world_.assetsReady() ? "Preparing trees, tools and travellers..." :
        !world_.initialViewReady(localX_, localY_) ? "Gathering the nearby world..." :
        !loadingInventoryReceived_ ? "Preparing your belongings..." : "Nearly there...";
    centred(detail, centreY + 26 * scale, IM_COL32(156, 171, 157, 255));
    for (int i = 0; i < 3; ++i) {
        const float brightness = .5f + .5f * std::sin(float(ImGui::GetTime()) * 3 - i);
        draw->AddCircleFilled(ImVec2(centreX + (i - 1) * 13 * scale, centreY + 64 * scale),
                              2.5f * scale, IM_COL32(194, 177, 128, int(80 + 175 * brightness)));
    }
}

void ClientApp::requestInvMenu(yonder::EntityId itemId) {
    if (!net_.connected())
        return;
    menuX_ = mouseX_;
    menuY_ = mouseY_;
    menuDecoration_ = {};
    menuTarget_ = {};
    menuTarget_.kind = 6;
    menuTarget_.id = itemId;
    menuItems_ = hud_.inventoryContextItems(itemId);
    menuToken_ += 1;
    if (menuToken_ == 0)
        menuToken_ = 1;
    net_.sendBytes(yonder::encodeContextQuery(menuToken_, menuTarget_));
}

void ClientApp::requestContainedMenu(yonder::EntityId itemId) {
    if (!net_.connected())
        return;
    menuX_ = mouseX_;
    menuY_ = mouseY_;
    menuDecoration_ = {};
    menuTarget_ = {};
    menuTarget_.kind = 9;
    menuTarget_.id = itemId;
    menuItems_ = hud_.containerContextItems(itemId);
    menuContainer_ = containerId_;
    menuToken_ += 1;
    if (menuToken_ == 0)
        menuToken_ = 1;
    net_.sendBytes(yonder::encodeContextQuery(menuToken_, menuTarget_));
}

void ClientApp::requestWoundMenu(uint8_t part, uint32_t woundIndex) {
    if (!net_.connected())
        return;
    menuX_ = mouseX_;
    menuY_ = mouseY_;
    menuDecoration_ = {};
    menuTarget_ = {};
    menuTarget_.kind = 8;
    menuTarget_.x = part;
    menuTarget_.id = woundIndex;
    menuToken_ += 1;
    if (menuToken_ == 0)
        menuToken_ = 1;
    net_.sendBytes(yonder::encodeContextQuery(menuToken_, menuTarget_));
}

void ClientApp::requestMenu(int x, int y) {
    if (hover_.kind == WorldPick::Kind::None || !net_.connected())
        return;
    menuX_ = x;
    menuY_ = y;
    menuTarget_ = targetFromPick(hover_);
    menuDecoration_ = hover_.decoration;
    menuToken_ += 1;
    if (menuToken_ == 0)
        menuToken_ = 1;
    net_.sendBytes(yonder::encodeContextQuery(menuToken_, menuTarget_));
}

void ClientApp::closeMenu() {
    menuToken_ = 0;
    menuAll_.clear();
    menuItems_.clear();
    menuContainer_ = 0;
    menuDecoration_ = {};
    hud_.menuOpen = false;
    hud_.openMenuPopup = false;
}

void ClientApp::runMenu(uint16_t act) {
    if (act == 65535) {
        if (menuDecoration_.valid && !world_.kickDecoration(menuDecoration_,localX_,localY_,localZ_,camYaw_))
            pushChat(ChatKind::System,"Step closer to kick that decoration.");
        closeMenu();
        return;
    }
    if ((act == 2 || act == 31) && menuTarget_.kind == 6 && menuItems_.size() > 1) {
        if (menuItems_.size() > 60)
            pushChat(ChatKind::System,"Select at most 60 items to drop together.");
        else if (!net_.sendBytes(act == 31 ? yonder::encodeDropPileItems(menuItems_) : yonder::encodeDropItems(menuItems_)))
            pushChat(ChatKind::System,"The drop could not be queued; please try again.");
        lastAction_ = act;
        lastActionLegacy_ = false;
    } else if (act == 5 && menuTarget_.kind == 9 && menuItems_.size() > 1) {
        if (menuItems_.size()>yonder::kMaxContainerTransferItems)
            pushChat(ChatKind::Fail,"Select at most 60 items to transfer together.");
        else if (menuContainer_!=containerId_ || !containerOpen_ ||
                 !net_.sendBytes(yonder::encodeContainerTransfer(menuContainer_,0,menuItems_)))
            pushChat(ChatKind::Fail,"Could not queue the item transfer. Please try again.");
        lastAction_ = act;
        lastActionLegacy_ = false;
    } else sendContextAction(act, menuTarget_);
    closeMenu();
}

void ClientApp::sendContextAction(uint16_t id, const yonder::ContextTarget &target) {
    if(id==1125) { net_.sendBytes(yonder::encodeTrade(0,target.id,0)); return; }
    if(id==0) hud_.autoPrinting=false;
    if(id==1120 || id==1126 || id==1127) {
        hud_.documentVisible=true;hud_.documentReady=false;hud_.documentPending=false;
        hud_.documentMode=id==1126?yonder::Hud::DocumentMode::Write:id==1127?yonder::Hud::DocumentMode::Contract:yonder::Hud::DocumentMode::Read;
        if(hud_.documentId!=target.id) hud_.documentDraft[0]=0;
        hud_.documentId=target.id;hud_.documentText.clear();hud_.documentClue.clear();
        hud_.documentPen=hud_.selected<inventory_.size()?inventory_[hud_.selected].id:0;
        net_.sendBytes(yonder::encodeDocument(0,target.id,1,""));return;
    }
    if(id==1130 || id==1124) {
        const auto* selected=hud_.selected<inventory_.size()?&inventory_[hud_.selected]:nullptr;
        if(id==1124 && selected && uint16_t(selected->type)==313) {
            hud_.autoPrinting=true;hud_.documentPress=target.id;
            net_.sendBytes(yonder::encodeDocument(13,selected->id,target.id,""));return;
        }
        hud_.copySource=id==1130?target.id:selected?selected->id:0;hud_.copyPress=id==1124?target.id:0;
        hud_.copyPage=1;hud_.documentDropMode=id==1130?17:10;
        hud_.documentDropPosition=ImVec2(float(menuX_),float(menuY_));return;
    }
    if(id==1145) {
        hud_.documentPress=target.id;hud_.autoPrinting=true;
        net_.sendBytes(yonder::encodeDocument(15,target.id,1,""));return;
    }
    if (id == 6 || (id >= 820 && id <= 825) || id == 832 || id == 840) {
        containerOpenPending_ = true;
        // Attached targets name their parent table or ship on the wire.
        // Open the exact child identified by the clicked render part.
        requestedContainerId_ = id == 6 && (target.kind == 12 || target.kind == 13) ? target.expectedChild :
            id == 6 && target.kind == 14 ? (yonder::EntityId(1)<<63)|target.id :
            id == 6 || id == 840 ? target.id : 0;
        hud_.inlineContainerId = 0;
        hud_.inlineContainerExpanded = false;
    }
    if (id == 6) {
        hud_.inlineContainerId = target.kind == 6 ? target.id : 0;
        hud_.inlineContainerExpanded = target.kind == 6;
    }
    if(id>=800 && id<=804) {
        world_.removeItem(0);hud_.vesselPlacementAction=0;
        net_.sendBytes(yonder::encodeContextAct(id+50,target));
        return;
    }
    if (id == 762 && target.kind == 4) {
        net_.sendBytes(yonder::encodeCivicContext(2234,target));
        return;
    }
    if ((id>=2200 && id<=2240) || id==761) {
        const uint16_t action=id==761?2200:id==2239?2220:id==2240?2229:id;
        const auto* activated=activeItem();
        const bool writtenProclamation=action==2227 && activated && uint16_t(activated->type)!=312;
        if(!writtenProclamation && hud_.openCivic(action,target)) return;
        if(!net_.sendBytes(yonder::encodeCivicContext(action,target,
            id==2220 || id==2229?1:0))) {
            pushChat(ChatKind::Fail,"The action could not be queued; please try again.");
        }
        return;
    }
    if (id != 0 && id != 1) {
        // Remember attempts, including requests rejected by the server or local queue.
        // Examining a target leaves the previous repeatable action intact.
        lastAction_ = id;
        lastActionLegacy_ = false;
    }
    if (id == 743) {
        // Target selection is transient combat intent. Incoming hits change the
        // durable revision, but must never prevent attacking back or retargeting.
        if (target.kind == 4 || target.kind == 5 || target.kind == 11)
            net_.sendBytes(yonder::encodeCombat(1, ++combatSequence_, target.id));
        return;
    }
    net_.sendBytes(yonder::encodeContextAct(id, target));
}

void ClientApp::repeatLastAction() {
    if (!lastAction_ || !loggedIn_ || !net_.connected() || gameplayKeysBlocked() || hud_.menuOpen)
        return;
    auto target = hud_.hoverTarget;
    if (!target.kind) {
        if (looking_ || yonder::Hud::wantCaptureMouse())
            return;
        updateHover();
        target = targetFromPick(hover_);
    }
    if (!target.kind)
        return;
    if (lastActionLegacy_)
        sendAction(lastAction_);
    else
        sendContextAction(lastAction_, target);
}

yonder::ContextTarget ClientApp::targetFromPick(const WorldPick &p) const {
    yonder::ContextTarget t;
    switch (p.kind) {
    case WorldPick::Kind::Mine:
        t.kind = 10;
        t.id = p.id;
        t.edge = p.mineFace;
        break;
    case WorldPick::Kind::Tile:
        t.kind = 1;
        t.x = p.x;
        t.y = p.y;
        break;
    case WorldPick::Kind::Edge:
        t.kind = 2;
        t.x = p.x;
        t.y = p.y;
        t.edge = uint8_t(p.edge);
        break;
    case WorldPick::Kind::Wall:
        t.kind = 3;
        t.x = p.x;
        t.y = p.y;
        t.edge = uint8_t(p.edge);
        break;
    case WorldPick::Kind::Item:
        t.kind = (p.id >> 56) == 5 ? 11 : 4;
        t.id = p.id;
        break;
    case WorldPick::Kind::Pile:
        t.kind = 14;
        t.id = p.id;
        break;
    case WorldPick::Kind::DeckItem:
    case WorldPick::Kind::SurfaceItem:
        t.kind = p.kind == WorldPick::Kind::DeckItem ? 13 : 12;
        t.id = p.id;
        t.x = p.x;
        t.expectedChild = p.expectedChild;
        break;
    case WorldPick::Kind::Player:
        t.kind = 5;
        t.id = p.id;
        break;
    case WorldPick::Kind::Tree:
        t.kind = 7;
        t.x = p.x;
        t.y = p.y;
        t.id = p.id;
        break;
    case WorldPick::Kind::None:
        break;
    }
    return t;
}

const yonder::InvItem *ClientApp::activeItem() const {
    if (inventory_.empty() || selected_ == 255 || selected_ >= inventory_.size())
        return nullptr;
    return &inventory_[selected_];
}

bool ClientApp::handActive() const { return activeItem() == nullptr; }

void ClientApp::pushChat(ChatKind kind, const std::string &text) {
    if (text.empty())
        return;
    chatLines_.push_back({kind, text});
    while (chatLines_.size() > 40)
        chatLines_.pop_front();
    logLine_ = text;
    refreshTitle();
}

void ClientApp::setChatFocus(bool on) {
    if (chatFocus_ == on)
        return;
    chatFocus_ = hud_.chatFocus = on;
    if (on) {
        stopMovementInput();
        looking_ = false;
        hud_.requestChatFocus = true;
        hud_.unfocusChat = false;
    } else {
        hud_.unfocusChat = true;
        hud_.requestChatFocus = false;
    }
}

void ClientApp::sendChat() {
    std::string t;
    for (char c : chatDraft_) {
        if (c >= 32 && c <= 126)
            t.push_back(c);
    }
    chatDraft_.clear();
    hud_.unfocusChat = true;
    hud_.requestChatFocus = false;
    chatFocus_ = hud_.chatFocus = false;
    if (t.empty())
        return;
    if (t.size() > 180)
        t.resize(180);
    net_.sendBytes(yonder::encodeChat(t));
}

void ClientApp::handleIncoming(const Incoming &msg) {
    using K = Incoming::Kind;
    switch (msg.kind) {
    case K::HandshakeOk:
        if (msg.proto != yonder::kProtocolVersion) {
            loginStatus_ = "Client/server protocol mismatch";
            showLogin();
            net_.close();
            break;
        }
        net_.sendBytes(yonder::encodeLogin(user_, pass_));
        break;
    case K::LockEdges:
        world_.applyLockEdges(msg.lockEdges,msg.lockEdgesReset);
        break;
    case K::LoginFail:
        if (loginVisible_)
            loginStatus_ = "Login failed: " + msg.text;
        else
            pushChat(ChatKind::Fail, "Login failed: " + msg.text);
        break;
    case K::LoginOk:
        audio_.stopEmotes();
        // Each joined character starts a new baseline, including reconnects.
        skillsReceived_ = false;
        loading_ = true;
        loadingSnapshotReceived_ = loadingInventoryReceived_ = false;
        loadingReadyFrames_ = 0;
        containerOpen_ = containerOpenPending_ = false;
        containerId_ = requestedContainerId_ = hud_.inlineContainerId = 0;
        hud_.inlineContainerExpanded = false;
        containerItems_.clear();
        localId_ = msg.playerId;
        hud_.trade={};hud_.tradeVisible=false;hud_.documentVisible=false;hud_.autoPrinting=false;hud_.documentDropMode=-1;
        hud_.documentText.clear();hud_.documentClue.clear();
        hud_.equipment={};hud_.burden={};
        stopMovementInput();
        locomotion_ = {}; hud_.locomotionMode = 0;
        localMovement_.reset(msg.x, msg.y, yonder::movementNow(), msg.z);
        setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        localX_ = msg.x;
        localY_ = msg.y;
        localZ_ = msg.z;
        localYaw_ = msg.yaw;
        camYaw_ = msg.yaw;
        loggedIn_ = true;
        if (loginVisible_)
            hideLogin();
        saveSettings();
        pushChat(ChatKind::System, "You enter the world.");
        civicArrivalChecks_=10; civicArrivalDelay_=0;
        break;
    case K::Snapshot:
        localShip_=0;hud_.vessel.reset();
        world_.applySnapshot(msg.snapshot);
        loadingSnapshotReceived_ = true;
        world_.addPlayer({localId_, localX_, localY_, localZ_, localYaw_, user_}, true);
        updateCamera();
        break;
    case K::ChunkBegin:
        world_.beginChunk(msg);
        break;
    case K::ObjectPage:
        world_.applyObjectPage(msg);
        break;
    case K::Chunk:
        world_.applyChunk(msg.chunk);
        break;
    case K::DistantPage:
        world_.applyDistantPage(msg);
        break;
    case K::Distant:
        world_.applyDistant(msg.distant);
        break;
    case K::Climate:
        world_.applyClimate(msg.climate);
        break;
    case K::ChunkUnload:
        world_.unloadChunk(msg.unloadX, msg.unloadY);
        break;
    case K::Joined:
        if (msg.player.id != localId_)
            world_.addPlayer(msg.player, false);
        break;
    case K::Left:
        world_.removePlayer(msg.playerId);
        break;
    case K::Locomotion:
        if (locomotion_.mode != msg.locomotion.mode)
            localMovement_.reset(authX_, authY_, yonder::movementNow(), authZ_);
        locomotion_ = msg.locomotion;
        hud_.locomotionMode = locomotion_.mode;
        break;
    case K::Environment:
        if(world_.applyEnvironment(msg)) {
            const uint8_t tile[]={uint8_t(msg.chunk.x),uint8_t(msg.chunk.x>>8),uint8_t(msg.chunk.y),uint8_t(msg.chunk.y>>8)};
            net_.sendBytes(yonder::frame(25,tile,4));
        }
        break;
    case K::Ecology:
        if(world_.applyEcology(msg)) net_.sendBytes(yonder::encodeEcologyRecovery(msg.chunk.x,msg.chunk.y));
        break;
    case K::InputAck:
        if (localMovement_.acknowledge(msg.sequence, msg.x, msg.y,
                                       net_.moveSentAt(msg.sequence).value_or(yonder::movementNow()), msg.z))
            setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        break;
    case K::Poses:
        for (const auto &pose : msg.poses) {
            world_.movePlayer(pose.id, pose.x, pose.y, pose.z, pose.yaw);
            if (pose.id == localId_)
                setAuthPos(pose.x, pose.y, pose.z, pose.yaw);
        }
        break;
    case K::Moved:
        world_.movePlayer(msg.playerId, msg.x, msg.y, msg.z, msg.yaw);
        if (msg.playerId == localId_)
            setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        break;
    case K::RestState:
        if (world_.setRestState(msg.rest) && msg.rest.actor==localId_) {
            localMovement_.reset(authX_,authY_,yonder::movementNow(),authZ_);
            if (msg.rest.mode) {
                stopMovementInput();
                localX_=authX_;localY_=authY_;localZ_=authZ_;
                camYaw_=msg.rest.yaw;
            }
        }
        break;
    case K::Equipment:
        world_.setEquipment(msg.equipment);
        if(msg.equipment.actor==localId_ && (hud_.equipment.actor!=localId_ || msg.equipment.life>hud_.equipment.life || (msg.equipment.life==hud_.equipment.life && msg.equipment.revision>hud_.equipment.revision))) {
            const bool mountChanged = hud_.equipment.mount != msg.equipment.mount;
            hud_.equipment = msg.equipment;
            if (mountChanged) {
                localYaw_ = msg.equipment.mount ? authYaw_ : camYaw_;
                localMovement_.reset(authX_, authY_, yonder::movementNow(), authZ_);
                syncMovementInput();
            }
        }
        break;
    case K::Burden: hud_.burden=msg.burden; break;
    case K::Corners:
        for (const auto &c : msg.corners) {
            uint16_t cx, cy;
            int32_t h;
            yonder::Material mat;
            std::tie(cx, cy, h, mat) = c;
            world_.setCorner(cx, cy, h, mat);
        }
        break;
    case K::VesselConstruction:
        // Reserved legacy construction packet; Examine reports requirements.
        break;
    case K::VesselPreview: {
        hud_.vesselPlacementAction=msg.actionId;hud_.vesselPlacementTarget=msg.itemId;
        yonder::GroundItem ghost;ghost.id=0;ghost.type=yonder::ItemType(msg.vessel.type+5);
        ghost.tileX=uint16_t(msg.x/4);ghost.tileY=uint16_t(msg.y/4);
        ghost.ox=msg.x/4-ghost.tileX;ghost.oy=msg.y/4-ghost.tileY;ghost.floorZ=std::max(world_.waterMetres(),world_.terrainY(msg.x/4,msg.y/4));
        yonder::RenderPart part;part.type=msg.vessel.type+5;part.yaw=msg.yaw;part.r=.5f;part.g=.9f;part.b=1.f;
        ghost.renderParts.push_back(part);world_.spawnItem(ghost);
        break;
    }
    case K::Vessel: {
        const auto& v=msg.vessel;
        world_.vesselState(v);
        bool aboard=false;
        for(const auto& a:v.passengers) {
            const float x=(v.x+a.x*std::cos(v.yaw)+a.y*std::sin(v.yaw))/4.f;
            const float y=(v.y-a.x*std::sin(v.yaw)+a.y*std::cos(v.yaw))/4.f;
            const float z=world_.vesselBaseHeight(v.id)+a.z;

            if(a.id==localId_) {if(localShip_!=v.id && v.helm==localId_) camYaw_=v.yaw;aboard=true;localShip_=v.id;localVessel_=v;hud_.vessel=v;setAuthPos(x,y,z,camYaw_);}
        }
        if(localShip_==v.id && !aboard) {localShip_=0;hud_.vessel.reset();}
        break;
    }
    case K::ItemSpawn:
        world_.spawnItem(msg.item);
        break;
    case K::ItemRemove:
        world_.removeItem(msg.itemId);
        break;
    case K::WallRemoved:
        world_.removeWall(msg.wall);
        break;
    case K::Wall:
        world_.addWall(msg.wall);
        break;
    case K::TreeSpawn:
    case K::TreeUpdate:
        world_.spawnTree(msg.tree);
        break;
    case K::TreeRemove:
        world_.removeTree(msg.itemId);
        break;
    case K::Inventory:
        loadingInventoryReceived_ = true;
        inventory_ = msg.inventory;
        carriedLightSeconds_ = msg.carriedLightSeconds;
        selected_ = msg.selected;
        hud_.activeWaterContainer = msg.activeWaterContainer;
        hud_.activeWaterItem = msg.activeWaterItem;
        if (hud_.activeWaterItem)
            world_.setActiveItem(yonder::ItemType::Water, true);
        else if (const auto *active = activeItem())
            world_.setActiveItem(active->type, true);
        else
            world_.setActiveItem(yonder::ItemType::Stick, false);
        refreshTitle();
        refreshHeldEquipment();
        break;
    case K::TradeState: hud_.trade=msg.trade; hud_.tradeVisible=true; break;
    case K::TradeClosed: hud_.tradeVisible=false; hud_.trade={}; pushChat(ChatKind::System,msg.text); break;
    case K::DocumentView:
        if(msg.documentMode==2) {
            hud_.documentVisible=true;hud_.documentMode=yonder::Hud::DocumentMode::Read;
            hud_.documentId=msg.itemId;hud_.documentPending=false;hud_.documentFocus=true;
        }
        if(!hud_.documentVisible || hud_.documentId!=msg.itemId) break;
        if(msg.documentMode==1) break; // Contract terms are validated when Finish is submitted.
        hud_.documentReady=true;hud_.documentPage=msg.documentPage;hud_.documentPages=msg.documentPages;
        hud_.documentCharacters=msg.documentCharacters;hud_.documentQuality=msg.documentQuality;
        hud_.documentText=msg.text;hud_.documentClue=msg.documentClue;break;
    case K::PrintProgress:
        if(hud_.autoPrinting && hud_.documentPress==msg.itemId) {
            hud_.printDone=msg.documentPage;hud_.printPages=msg.documentPages;
            if(hud_.printDone<hud_.printPages) net_.sendBytes(yonder::encodeDocument(14,msg.itemId,hud_.printDone+1,""));
            else hud_.autoPrinting=false;
        }
        break;
    case K::DocumentSaved:
        if(msg.itemId && msg.itemId==hud_.submittedWritingTarget) {
            if(hud_.submittedWriting==hud_.documentDraft) hud_.documentDraft[0]=0;
            hud_.submittedWriting.clear();hud_.submittedWritingTarget=0;hud_.documentPending=false;
            if(hud_.documentId==msg.itemId) hud_.documentVisible=false;
        }
        if(msg.itemId && hud_.autoPrinting) {hud_.autoPrinting=false;hud_.printDone=hud_.printPages;}
        break;
    case K::CommandResult:
        hud_.receiveCivic(msg);
        break;
    case K::CivicState:
        hud_.receiveCivic(msg);
        if(civicArrivalChecks_>0) for(const auto& r:msg.civicRecords) {
            if(r.kind==10 && std::abs(localX_-r.x)<=r.radius && std::abs(localY_-r.y)<=r.radius) {
                pushChat(ChatKind::System, "You arrive at "+r.label+". "+r.detail.substr(0,r.detail.find('\n'))+". Protection follows its current ruler.");
                civicArrivalChecks_=0; break;
            }
        }
        break;
    case K::Skills: {
        if (skillsReceived_) {
            const auto milestones = skillMilestones(skills_, msg.skills);
            for (const auto& text : milestones) pushChat(ChatKind::System, text);
            if (!milestones.empty()) audio_.playSkillLevelUp();
        }
        skillsReceived_ = true;
        skills_ = msg.skills;
        refreshTitle();
        break;
    }
    case K::Log:
        pushChat(ChatKind::System, msg.text);
        break;
    case K::Error:
        if (containerOpenPending_) {
            containerOpenPending_ = false;
            hud_.inlineContainerId = 0;
            hud_.inlineContainerExpanded = false;
        }
        hud_.documentPending=false;hud_.autoPrinting=false;
        hud_.civicPending=false; hud_.civicPendingAction=0;
        pushChat(ChatKind::Fail, msg.text);
        break;
    case K::Chat:
        pushChat(ChatKind::Say, msg.player.name + ": " + msg.text);
        break;
    case K::Emote:
        if (loggedIn_ && !loginVisible_ && !loading_ && !preview_) {
            pushChat(ChatKind::Emote, msg.text);
            const bool focused = window_ && (SDL_GetWindowFlags(window_) & SDL_WINDOW_INPUT_FOCUS) &&
                !(SDL_GetWindowFlags(window_) & SDL_WINDOW_MINIMIZED);
            audio_.setSettings(audioSettings_, focused);
            const auto listener = world_.audioFrame(localX_, localY_, localZ_, camYaw_);
            audio_.playEmote(msg.emoteId, msg.x * 4.f, msg.z, -msg.y * 4.f, listener);
        }
        break;
    case K::ActionStarted:
        startActionTimer(msg.actionId, msg.text, msg.durationMs);
        world_.playAttack(localId_);
        break;
    case K::ActionQueue:
        hud_.queuedActions = msg.queuedActions;
        hud_.queueCapacity = msg.queueCapacity;
        break;
    case K::ActionDone:
        if(msg.actionStatus!=0) {hud_.documentPending=false;hud_.autoPrinting=false;}
        clearActionTimer();
        break;
    case K::TrapAlarm:
        audio_.playAlarm();
        break;
    case K::TrapDiscovered:
        trapHighlight_.kind=yonder::WorldPick::Kind::Item;
        trapHighlight_.id=msg.itemId;
        trapHighlightUntil_=yonder::movementNow()+8.0;
        break;
    case K::Condition:
        condition_ = msg.condition;
        trapSlowUntil_=yonder::movementNow()+msg.condition.trapSlowMs/1000.0;
        break;
    case K::Died:
        trapSlowUntil_=0;trapHighlightUntil_=0;
        hud_.documentVisible=false;hud_.documentDropMode=-1;hud_.autoPrinting=false;
        hud_.deathVisible = true;
        hud_.respawnPending = false;
        hud_.respawnAtBody = false;
        hud_.death = msg.death;
        stopMovementInput();
        localMovement_.reset(localX_, localY_, yonder::movementNow(), localZ_);
        looking_ = false;
        repeatRequested_ = false;
        setChatFocus(false);
        closeMenu();
        clearActionTimer();
        hud_.queuedActions = 0;
        hud_.combat = {};
        hud_.combatRemaining = 0;
        world_.setCombatView(hud_.combat);
        break;
    case K::Respawned:
        localShip_=0;hud_.vessel.reset();
        hud_.deathVisible = hud_.respawnPending = false;
        hud_.civicVisible=false; hud_.civicPending=false; hud_.civicPendingAction=0;
        civicArrivalChecks_=10; civicArrivalDelay_=0;
        stopMovementInput();
        locomotion_ = {}; hud_.locomotionMode = 0;
        localMovement_.reset(msg.x, msg.y, yonder::movementNow(), msg.z);
        hud_.combat = {};
        hud_.combatRemaining = 0;
        hud_.combatFeedback.clear();
        world_.setCombatView(hud_.combat);
        setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        localX_ = msg.x;
        localY_ = msg.y;
        localZ_ = msg.z;
        localYaw_ = msg.yaw;
        camYaw_ = msg.yaw;
        updateCamera();
        break;
    case K::Container:
        if (containerOpenPending_) {
            if (requestedContainerId_ && msg.containerId != requestedContainerId_) break;
            containerOpenPending_ = false;
        } else if (!containerOpen_ || msg.containerId != containerId_) break;
        containerOpen_ = true;
        containerId_ = msg.containerId;
        containerTitle_ = msg.containerLabel.empty() ? "Container" : msg.containerLabel;
        containerItems_ = msg.containerItems;
        break;
    case K::ContainerClosed:
        if (msg.containerId == hud_.inlineContainerId) {
            hud_.inlineContainerId = 0;
            hud_.inlineContainerExpanded = false;
        }
        if (msg.containerId == containerId_ || containerId_ == 0) {
            containerOpen_ = false;
            containerItems_.clear();
            containerId_ = 0;
        }
        break;
    case K::CombatState:
        if (msg.combat.actorKind == 0 && msg.combat.actor == localId_) {
            hud_.combat = msg.combat;
            hud_.combatTargetName = world_.combatTargetName(msg.combat.target);
            hud_.combatDuration = hud_.combatRemaining = float(msg.combat.remainingMs) / 1000.f;
        }
        if (msg.combat.actorKind == 0 && msg.combat.actor == localId_) {
            refreshHeldEquipment();
            world_.setCombatView(msg.combat);
        }
        world_.combatPhase(msg.combat);
        break;
    case K::CombatOutcome:
        if (msg.combat.target == localId_ || msg.combat.actor == localId_) {
            hud_.combatFeedback = msg.combatDamage > 0 ? (msg.combat.target == localId_ ? "Received " : "Dealt ") +
                                                             std::to_string(int(msg.combatDamage)) + " damage"
                                                       : "Miss";
            if (msg.guardBroken)
                hud_.guardBreakSeconds = 1.f;
        }
        break;
    case K::AnimalInfo:
        if (hud_.animalId != msg.itemId) {
            hud_.animalName[0] = 0;
            hud_.animalMate = 0;
        }
        hud_.animalVisible = true;
        hud_.animalId = msg.itemId;
        hud_.animalOwner = msg.animalOwner;
        hud_.animalDescription = msg.text;
        hud_.animalMates = msg.animalMates;
        break;
    case K::ContextMenu:
        if (msg.token == 0 || msg.token != menuToken_)
            break;
        menuAll_ = msg.actions;
        if (menuDecoration_.valid && menuTarget_.kind == 1) menuAll_.insert(menuAll_.begin(),{65535,0,"Kick"});
        if (menuTarget_.kind == 6 && menuItems_.size() > 1)
            for (auto& action : menuAll_) if (action.id == 2 || action.id == 31)
                action.label = "Drop " + std::to_string(menuItems_.size()) + " selected items" + (action.id == 31 ? " as pile" : "");
        if (menuTarget_.kind == 9 && menuItems_.size() > 1)
            for (auto& action : menuAll_) if (action.id == 5)
                action.label = "Take " + std::to_string(menuItems_.size()) + " selected items";
        if (menuAll_.empty())
            closeMenu();
        else
            hud_.openMenuPopup = true;
        break;
    default:
        break;
    }
}

void ClientApp::sendAction(uint16_t id) {
    if (id == 6) {
        const auto items = hud_.inventorySelection();
        if (items.size() > 1) {
            for (auto item : items) sendContextAction(2,{6,0,0,0,item});
            return;
        }
    }
    // Legacy shortcuts use different wire IDs from context actions. Wall crafting
    // has no target; drop and dig repeat as their targetable context equivalents.
    lastAction_ = id == 6 ? 2 : id == 8 ? 9 : id;
    lastActionLegacy_ = id == 5;
    net_.sendBytes(yonder::encodeEmpty(id));
    if (id == 5)
        world_.playAttack(localId_);
}

void ClientApp::sendForage() {
    yonder::ContextTarget t;
    if (hover_.kind == WorldPick::Kind::Tile || hover_.kind == WorldPick::Kind::Edge)
        t = targetFromPick(hover_);
    else {
        t.kind = 1;
        t.x = uint16_t(std::max(0.f, std::floor(localX_)));
        t.y = uint16_t(std::max(0.f, std::floor(localY_)));
    }
    sendContextAction(4, t);
}

void ClientApp::confirmRespawn(bool atBody) {
    if (!hud_.deathVisible || hud_.respawnPending || !loggedIn_ || !net_.connected()) return;
    if (atBody && (!hud_.death.protectionSeconds || !hud_.death.canReviveAtBody)) return;
    if (!net_.sendBytes(yonder::encodeRespawn(atBody))) return;
    hud_.respawnPending = true;
    hud_.respawnAtBody = atBody;
}

bool ClientApp::gameplayKeysBlocked() const {
    return hud_.deathVisible || loginVisible_ || loading_ || hud_.quitConfirmationOpen || chatFocus_ ||
        (ImGui::GetCurrentContext() && ImGui::GetIO().WantTextInput);
}

bool ClientApp::keyPressed(const SDL_KeyboardEvent &evt) {
    if (hud_.deathVisible) return true;
    if (loginVisible_ || loading_ || hud_.quitConfirmationOpen) return true;
    if (chatFocus_) {
        switch (evt.keysym.sym) {
        case ::SDLK_ESCAPE:
            setChatFocus(false);
            return true;
        default:
            return true;
        }
    }
    switch (evt.keysym.sym) {
    case ::SDLK_ESCAPE:
        if (actionActive_ || hud_.queuedActions > 0 || hud_.combat.target) {
            sendStopAction();
            return true;
        }
        if (hud_.menuOpen) {
            closeMenu();
            return true;
        }
        return true;
    case ::SDLK_RETURN:
        // SDL has already forwarded this key to ImGui. Let editors own Enter;
        // opening chat here would steal focus before the UI processes it.
        if (hud_.documentVisible || gameplayKeysBlocked() ||
            (ImGui::GetCurrentContext() && ImGui::GetIO().WantCaptureKeyboard))
            return true;
        setChatFocus(true);
        return true;
    default:
        break;
    }
    if (gameplayKeysBlocked())
        return true;
    if (climbingRope()) {
        switch (evt.keysym.sym) {
        case 'w': case 'W': case 'a': case 'A': case 's': case 'S': case 'd': case 'D':
        case 'x': case 'X': case SDLK_SPACE: case SDLK_LCTRL: case SDLK_RCTRL:
            return true;
        default:
            break;
        }
    }
    switch (evt.keysym.sym) {
    case 'w':
    case 'W':
        autoWalk_ = false;
        keyW_ = true;
        break;
    case 'a':
    case 'A':
        if (!hud_.equipment.mount) autoWalk_ = false;
        keyA_ = true;
        break;
    case 's':
    case 'S':
        autoWalk_ = false;
        keyS_ = true;
        break;
    case 'd':
    case 'D':
        if (!hud_.equipment.mount) autoWalk_ = false;
        keyD_ = true;
        break;
    case SDLK_SPACE:
        swimUp_ = true;
        break;
    case SDLK_LCTRL:
    case SDLK_RCTRL:
        swimDown_ = true;
        break;
    case 'x':
    case 'X':
        if (!evt.repeat)
            autoWalk_ = !autoWalk_;
        break;
    case 'f':
    case 'F':
        sendForage();
        break;
    case 'c':
    case 'C':
        sendAction(5);
        break;
    case 'g':
    case 'G':
        sendAction(6);
        break;
    case 'q':
    case 'Q':
        sendAction(8);
        break;
    case 'r':
    case 'R':
        if (!evt.repeat)
            repeatRequested_ = true;
        break;
    case '0':
        net_.sendBytes(yonder::encodeSelect(255));
        break;
    case 'i':
    case 'I':
        setInvVisible(!invVisible_);
        break;
    case 'k':
    case 'K':
        setSkillsVisible(!skillsVisible_);
        break;
    case '[':
    case '{': {
        static const float kScaleSteps[] = {0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f};
        constexpr int kNumSteps = int(sizeof(kScaleSteps) / sizeof(kScaleSteps[0]));
        int cur = 0;
        for (int i = 0; i < kNumSteps; ++i)
            if (uiScale_ >= kScaleSteps[i] - 0.01f)
                cur = i;
        if (cur > 0) {
            uiScale_ = kScaleSteps[cur - 1];
            applyUiScale();
            saveSettings();
            pushChat(ChatKind::System,
                     "UI scale set to " + std::to_string(int(std::round(uiScale_ * 100))) + "%  ([ / ] to adjust)");
        }
        break;
    }
    case ']':
    case '}': {
        static const float kScaleSteps[] = {0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f};
        constexpr int kNumSteps = int(sizeof(kScaleSteps) / sizeof(kScaleSteps[0]));
        int cur = kNumSteps - 1;
        for (int i = 0; i < kNumSteps; ++i)
            if (uiScale_ <= kScaleSteps[i] + 0.01f) {
                cur = i;
                break;
            }
        if (cur < kNumSteps - 1) {
            uiScale_ = kScaleSteps[cur + 1];
            applyUiScale();
            saveSettings();
            pushChat(ChatKind::System,
                     "UI scale set to " + std::to_string(int(std::round(uiScale_ * 100))) + "%  ([ / ] to adjust)");
        }
        break;
    }
    default:
        if (evt.keysym.sym >= '1' && evt.keysym.sym <= '9')
            net_.sendBytes(yonder::encodeSelect(uint8_t(evt.keysym.sym - '1')));
        break;
    }
    syncMovementInput();
    return true;
}

bool ClientApp::keyReleased(const SDL_KeyboardEvent &evt) {
    switch (evt.keysym.sym) {
    case 'w':
    case 'W':
        keyW_ = false;
        break;
    case 'a':
    case 'A':
        keyA_ = false;
        break;
    case 's':
    case 'S':
        keyS_ = false;
        break;
    case 'd':
    case 'D':
        keyD_ = false;
        break;
    case SDLK_SPACE:
        swimUp_ = false;
        break;
    case SDLK_LCTRL:
    case SDLK_RCTRL:
        swimDown_ = false;
        break;
    default:
        break;
    }
    syncMovementInput();
    return true;
}

bool ClientApp::mouseMoved(const SDL_MouseMotionEvent &evt) {
    mouseX_ = evt.x;
    mouseY_ = evt.y;
    if (looking_) {
        camYaw_ += evt.xrel * 0.005f;
        camPitch_ -= evt.yrel * 0.005f;
        camPitch_ = std::max(-1.5f, std::min(1.5f, camPitch_));
    }
    syncMovementInput();
    return true;
}

bool ClientApp::mousePressed(const SDL_MouseButtonEvent &evt) {
    if (loginVisible_ || loading_ || hud_.quitConfirmationOpen || hud_.deathVisible) {
        looking_ = false;
        return true;
    }
    if (evt.button == SDL_BUTTON_LEFT) {
        if (yonder::Hud::wantCaptureMouse()) {
            looking_ = false;
            return true;
        }
        looking_ = true;
        return true;
    }
    if (evt.button == SDL_BUTTON_RIGHT) {
        if (hud_.menuOpen)
            closeMenu();
        if (yonder::Hud::wantCaptureMouse())
            return true;
        mouseX_ = evt.x;
        mouseY_ = evt.y;
        updateHover();
        if (hover_.kind != WorldPick::Kind::None)
            requestMenu(evt.x, evt.y);
        return true;
    }
    return true;
}

bool ClientApp::mouseReleased(const SDL_MouseButtonEvent &evt) {
    if (evt.button == SDL_BUTTON_LEFT)
        looking_ = false;
    return true;
}

void ClientApp::setAuthPos(float x, float y, float z, float yaw) {
    authX_ = x;
    authY_ = y;
    authZ_ = z;
    authYaw_ = yaw;
    localMovement_.observe(x, y, yonder::movementNow(), z);
}

void ClientApp::releaseMovementKeys() {
    // Key-up events may arrive in another window. X is a deliberate toggle.
    keyW_ = keyA_ = keyS_ = keyD_ = swimUp_ = swimDown_ = false;
    if (!autoWalk_) stopMovementInput();
}

void ClientApp::stopMovementInput() {
    autoWalk_ = false;
    keyW_ = keyA_ = keyS_ = keyD_ = swimUp_ = swimDown_ = false;
    net_.clearMoveIntent();
    if (loggedIn_)
        localMovement_.input(yonder::movementNow(), hud_.equipment.mount ? localYaw_ : camYaw_, 0, 0, (condition_.stamina>0 ? locomotion_.walkSpeed : locomotion_.exhaustedSpeed) * (yonder::movementNow()<trapSlowUntil_ ? .6f : 1.f) / 4.f);
}

void ClientApp::syncMovementInput(float dt) {
    if (!loggedIn_)
        return;
    if (SDL_GetKeyboardFocus() != window_)
        releaseMovementKeys();
    const bool blocked = gameplayKeysBlocked() || climbingRope();
    const int8_t forward = blocked ? 0 : int8_t(int(keyW_ || autoWalk_) - int(keyS_));
    const int8_t sideways = blocked ? 0 : int8_t(int(keyD_) - int(keyA_));
    const bool mounted = hud_.equipment.mount != 0;
    if (mounted) {
        // Steering owns the horse's heading; looking around only changes the camera.
        constexpr float turnSpeed = 1.5f; // Radians per second.
        localYaw_ = std::remainder(localYaw_ + sideways * turnSpeed * std::clamp(dt, 0.f, .1f), 6.28318531f);
    } else {
        localYaw_ = camYaw_;
    }
    const int8_t strafe = mounted ? 0 : sideways;
    const bool swimming = !localShip_ && !hud_.equipment.mount && !world_.undergroundAt(localX_,localY_,authZ_) && world_.inWater(localX_,localY_);
    const int8_t vertical = swimming && !blocked && condition_.stamina>0 ?
        yonder::swimVerticalIntent(camPitch_, forward, swimUp_, swimDown_) : 0;
    net_.setMoveIntent(localYaw_, forward, strafe, vertical);
    localMovement_.input(yonder::movementNow(), localYaw_, forward, strafe, (condition_.stamina>0 ? locomotion_.walkSpeed : locomotion_.exhaustedSpeed) * (yonder::movementNow()<trapSlowUntil_ ? .6f : 1.f) / 4.f, vertical);
}

bool ClientApp::climbingRope() const {
    return actionActive_ && (actionId_ == 1984 || actionId_ == 1985);
}

void ClientApp::tickLocalMove(float dt) {
    if (hud_.deathVisible) return;
    carriedLightSeconds_ = std::max(0.f, carriedLightSeconds_ - dt);
    syncMovementInput(dt);
    if (climbingRope()) {
        // Follow all three authoritative coordinates while suspended on a rope;
        // ground prediction would otherwise pull the player onto the cliff face.
        const float blend = 1.f - std::exp(-12.f * std::max(0.f, dt));
        localX_ += (authX_ - localX_) * blend;
        localY_ += (authY_ - localY_) * blend;
        localZ_ += (authZ_ - localZ_) * blend;
        localMovement_.reset(authX_, authY_, yonder::movementNow(), authZ_);
        updateCamera(dt);
        world_.updateLighting(localX_,localY_,localZ_,carriedLightSeconds_,dt);
        return;
    }
    if (const auto rest=world_.restState(localId_); rest && rest->mode) {
        localX_=authX_;localY_=authY_;localZ_=authZ_;
        localMovement_.reset(authX_,authY_,yonder::movementNow(),authZ_);
        updateCamera(dt);
        world_.updateLighting(localX_,localY_,localZ_,carriedLightSeconds_,dt);
        return;
    }
    if(localShip_) {
        if(const auto pose=world_.vesselPassengerPose(localId_)) {localX_=pose->x;localY_=pose->y;localZ_=pose->z;}
        updateCamera(dt);
        world_.updateLighting(localX_,localY_,localZ_,carriedLightSeconds_,dt);
        return;
    }
    const auto position =
        localMovement_.sample(yonder::movementNow(), dt, [&](yonder::MovePosition old, yonder::MovePosition next) {
            auto prediction=locomotion_;
            if(condition_.stamina<=0) prediction.walkSpeed=prediction.exhaustedSpeed;
            if(yonder::movementNow()<trapSlowUntil_) prediction.walkSpeed*=.6f;
            return world_.predictMove(old, next, authZ_, prediction, hud_.equipment.cart!=0, localYaw_, true, hud_.equipment.mount!=0);
        }, [&](yonder::MovePosition old, yonder::MovePosition next) {
            return world_.predictMove(old, next, authZ_, locomotion_, hud_.equipment.cart!=0, localYaw_, false, hud_.equipment.mount!=0);
        });
    const float blend = 1.f - std::exp(-12.f * std::max(0.f, dt));
    if (locomotion_.mode == 2 || world_.undergroundAt(localX_, localY_, authZ_)) {
        localX_ += (authX_ - localX_) * blend;
        localY_ += (authY_ - localY_) * blend;
    } else {
        localX_ = position.x;
        localY_ = position.y;
    }
    if (condition_.stamina>0 && world_.inWater(localX_,localY_) && !world_.undergroundAt(localX_,localY_,authZ_) && locomotion_.mode!=2)
        localZ_ = position.z;
    else
        localZ_ += ((locomotion_.mode == 2 || localShip_ || locomotion_.mode==3 ? authZ_ : world_.groundedPlayerZ(localX_, localY_, authZ_)) - localZ_) * blend;
    updateCamera(dt);
    world_.updateLighting(localX_, localY_, localZ_, carriedLightSeconds_, dt);
}

void ClientApp::refreshHeldEquipment() {
    world_.setHeldItem(yonder::ItemType::Stick, false);
    world_.setOffHandDetails({});
    for (const auto& item : inventory_) {
        if (item.id == hud_.combat.mainHand) {
            world_.setHeldItem(item.type, true, item.material);
            world_.setHeldDetails(item);
        }
        if (item.id == hud_.combat.offHand)
            world_.setOffHandDetails(item);
    }
}

void ClientApp::refreshTitle() {
    std::ostringstream os;
    os << std::fixed << std::setprecision(1);
    os << "Yonder  |  ";
    if (!world_.climateCaption().empty())
        os << world_.climateCaption() << "  |  ";
    if (hud_.activeWaterItem) {
        os << "[water]  ";
    } else if (!handActive()) {
        const auto &it = *activeItem();
        os << "[" << yonder::itemDisplayName(it) << " QL " << it.quality << " dmg " << int(it.damage)
           << "]  ";
    } else {
        os << "[hand]  ";
    }
    os << inventory_.size() << " items  |  " << logLine_
       << "  |  WASD move  drag look  right-click  Enter chat  I inventory  K skills  0 hand  1-9 select  [ ] UI scale";
    if (window_)
        SDL_SetWindowTitle(window_, os.str().c_str());
}
