#include "ClientApp.h"
#include "Protocol.h"
#include "MoveInput.h"
#include "Paths.h"
#include "MacIcon.h"

#include <OgreCompositorManager.h>
#include <OgreCompositorInstance.h>
#include <OgreInput.h>
#include <OgreOverlaySystem.h>
#include <OgreImGuiOverlay.h>
#include <OgreOverlayManager.h>
#include <OgreImage.h>
#include <OgreDataStream.h>
#include <OgrePixelFormat.h>
#include <OgreResourceGroupManager.h>
#include <OgreFileSystemLayer.h>
#include <OgreLogManager.h>
#include <SDL.h>
#include <sstream>
#include <iomanip>
#include <cmath>
#include <algorithm>
#include <fstream>
#include <cstdlib>
#include <sys/stat.h>
#ifdef _WIN32
#include <direct.h>
#endif

using yonder::Incoming;
using yonder::WorldPick;
using yonder::ChatKind;

#ifndef YONDER_DEFAULT_HOST
#define YONDER_DEFAULT_HOST "127.0.0.1"
#endif
#ifndef YONDER_DEFAULT_PORT
#define YONDER_DEFAULT_PORT 4000
#endif

namespace {

constexpr float kEyeHeight = 1.52f;
constexpr float kSwimEyeHeight = 0.25f;

void applyWindowIcon(SDL_Window* win) {
#ifdef __APPLE__
    (void)win;
    yonder::applyAppIcon();
    return;
#endif
    const std::string path = yonder::iconFile();
    if (path.empty())
        return;
    std::ifstream in(path, std::ios::binary);
    if (!in)
        return;
    in.seekg(0, std::ios::end);
    const std::streamoff n = in.tellg();
    if (n <= 0)
        return;
    in.seekg(0);
    std::vector<uint8_t> file(static_cast<size_t>(n));
    in.read(reinterpret_cast<char*>(file.data()), n);
    Ogre::Image img;
    try {
        Ogre::DataStreamPtr stream(OGRE_NEW Ogre::MemoryDataStream(
            file.data(), file.size(), false, true));
        img.load(stream, "png");
    } catch (...) {
        return;
    }
    const uint32_t w = img.getWidth();
    const uint32_t h = img.getHeight();
    if (w == 0 || h == 0)
        return;
    std::vector<uint8_t> rgba(size_t(w) * size_t(h) * 4);
    Ogre::PixelBox dst(w, h, 1, Ogre::PF_BYTE_RGBA, rgba.data());
    Ogre::PixelUtil::bulkPixelConversion(img.getPixelBox(), dst);
    if (!win)
        win = SDL_GL_GetCurrentWindow();
    if (!win)
        return;
    SDL_Surface* src = SDL_CreateRGBSurfaceWithFormatFrom(
        rgba.data(), int(w), int(h), 32, int(w * 4), SDL_PIXELFORMAT_RGBA32);
    if (!src)
        return;
    SDL_Surface* icon = SDL_ConvertSurfaceFormat(src, SDL_PIXELFORMAT_RGBA32, 0);
    SDL_FreeSurface(src);
    if (!icon)
        return;
    SDL_SetWindowIcon(win, icon);
    SDL_FreeSurface(icon);
}

std::string settingsDir() {
#ifdef YONDER_TEST_SETTINGS_DIR
    return YONDER_TEST_SETTINGS_DIR;
#elif defined(_WIN32)
    const char* base = std::getenv("APPDATA");
    if (!base || !base[0]) base = std::getenv("USERPROFILE");
    if (!base || !base[0]) base = ".";
    return std::string(base) + "\\Yonder";
#else
    const char* home = std::getenv("HOME");
    if (!home || !home[0]) home = ".";
    return std::string(home) + "/.yonder";
#endif
}

std::string settingsPath() {
#ifdef _WIN32
    return settingsDir() + "\\settings.cfg";
#else
    return settingsDir() + "/settings.cfg";
#endif
}

std::string imguiIniPath() {
#ifdef _WIN32
    return settingsDir() + "\\imgui.ini";
#else
    return settingsDir() + "/imgui.ini";
#endif
}

} // namespace

ClientApp::ClientApp(std::string host, uint16_t port, std::string user, std::string pass,
                     bool autoConnect)
    : OgreBites::ApplicationContext("YonderOnline"),
      host_(std::move(host)), port_(port), user_(std::move(user)), pass_(std::move(pass)),
      autoConnect_(autoConnect) {
    if (host_.empty() || port_ == 0) {
        std::string bundledHost;
        uint16_t bundledPort = 0;
        if (yonder::bundledServer(bundledHost, bundledPort)) {
            if (host_.empty())
                host_ = bundledHost;
            if (port_ == 0)
                port_ = bundledPort;
        }
    }
    if (host_.empty()) {
        if (!yonder::bundleResourceDir().empty())
            host_ = YONDER_DEFAULT_HOST;
        else
            host_ = "127.0.0.1";
    }
    if (port_ == 0)
        port_ = YONDER_DEFAULT_PORT;
}

bool ClientApp::oneTimeConfig() {
    auto* root = getRoot();
    if (!root)
        return false;
#ifdef _WIN32
    Ogre::RenderSystem* rs = root->getRenderSystemByName("Direct3D11 Rendering Subsystem");
    if (!rs)
        rs = root->getRenderSystemByName("OpenGL 3+ Rendering Subsystem");
#else
    Ogre::RenderSystem* rs = root->getRenderSystemByName("OpenGL 3+ Rendering Subsystem");
#endif
    if (!rs && !root->getAvailableRenderers().empty())
        rs = root->getAvailableRenderers().front();
    if (!rs)
        return false;
    root->setRenderSystem(rs);
    auto trySet = [rs](const char* key, const char* val) {
        try {
            rs->setConfigOption(key, val);
        } catch (...) {
        }
    };
    trySet("Full Screen", "No");
    trySet("Video Mode", "1280 x 720 @ 32-bit colour");
    // Keep the native backing resolution for crisp UI. setupPost scales only
    // the 3D pass by the inverse backing scale on Retina displays.
    trySet("VSync", "Yes");
    trySet("sRGB Gamma Conversion", "Yes");
    trySet("FSAA", "4");
    return true;
}

void ClientApp::createRoot() {
    Ogre::String pluginsPath;
    const std::string bundled = yonder::bundleResourceDir();
    if (!bundled.empty() && Ogre::FileSystemLayer::fileExists(bundled + "/plugins.cfg"))
        pluginsPath = bundled + "/plugins.cfg";
    else
        pluginsPath = mFSLayer->getConfigFilePath("plugins.cfg");

    Ogre::String cfgPath;
    Ogre::String logPath;
#ifdef __linux__
    if (!bundled.empty())
        mFSLayer->setConfigPaths({bundled + "/"});
    // Keep a downloaded (possibly read-only) package free of user state.
    ::mkdir(settingsDir().c_str(), 0755);
    cfgPath = settingsDir() + "/ogre.cfg";
    logPath = settingsDir() + "/ogre.log";
#else
    if (bundled.empty()) {
        cfgPath = mFSLayer->getWritablePath("ogre.cfg");
        logPath = mFSLayer->getWritablePath("ogre.log");
    } else {
        cfgPath = bundled + "/ogre.cfg";
        logPath = bundled + "/ogre.log";
    }
#endif
    mRoot = OGRE_NEW Ogre::Root(pluginsPath, cfgPath, logPath);
    mOverlaySystem = OGRE_NEW Ogre::OverlaySystem();
}

void ClientApp::setup() {
    loadSettings();
    OgreBites::ApplicationContext::setup();
    if (auto* rs = getRoot()->getRenderSystem())
        Ogre::LogManager::getSingleton().logMessage("Render system: " + rs->getName());
    applyWindowIcon(mWindows.empty() ? nullptr : mWindows[0].native);

    scn_ = getRoot()->createSceneManager();
    if (auto* overlaySys = getOverlaySystem())
        scn_->addRenderQueueListener(overlaySys);
    auto* shadergen = Ogre::RTShader::ShaderGenerator::getSingletonPtr();
    shadergen->addSceneManager(scn_);

    world_.init(scn_);

    cam_ = scn_->createCamera("cam");
    cam_->setNearClipDistance(0.08f);
    cam_->setFarClipDistance(12000.f);
    cam_->setFOVy(Ogre::Degree(75.f));
    cam_->setAutoAspectRatio(true);
    camArm_ = world_.cameraPivot()->createChildSceneNode("camArm");
    camArm_->setPosition(0, 0, 0);
    camArm_->attachObject(cam_);
    world_.bindView(camArm_);
    auto* vp = getRenderWindow()->addViewport(cam_);
    vp->setBackgroundColour(Ogre::ColourValue(0.52f, 0.68f, 0.88f));
    vp_ = vp;
    setupPost();

    mouseX_ = int(getRenderWindow()->getWidth() / 2);
    mouseY_ = int(getRenderWindow()->getHeight() / 2);
    setupHud();
    setWindowGrab(false);
    SDL_StartTextInput();

    if (autoConnect_) {
        if (!net_.connectTo(host_, port_)) {
            pushChat(ChatKind::Fail, "Could not reach the server.");
            refreshTitle();
            return;
        }
        net_.sendBytes(yonder::encodeHandshake(yonder::kProtocolVersion));
        pushChat(ChatKind::System, "Connected, logging in as " + user_);
        refreshTitle();
    } else {
        showLogin();
    }
}

void ClientApp::shutdown() {
    stopMovementInput();
    net_.close();
    setChatFocus(false);
    saveSettings();
    hud_.shutdown();
    if (vp_) {
        try {
            auto& cm = Ogre::CompositorManager::getSingleton();
            if (cm.hasCompositorChain(vp_))
                cm.removeCompositorChain(vp_);
        } catch (...) {
        }
    }
    if (auto* om = Ogre::OverlayManager::getSingletonPtr()) {
        if (auto* overlay = om->getByName("ImGuiOverlay"))
            om->destroy(overlay);
    }
    if (scn_ && getOverlaySystem())
        scn_->removeRenderQueueListener(getOverlaySystem());
    world_.shutdown();
    OgreBites::ApplicationContext::shutdown();
}

void ClientApp::loadSettings() {
    std::ifstream f(settingsPath());
    if (!f) return;
    std::string key;
    while (f >> key) {
        if (key == "ui_scale") {
            float v = 1.0f;
            if (f >> v)
                uiScale_ = std::max(0.5f, std::min(3.0f, v));
        } else if (key == "ui_display_scale") {
            float value = 1.f;
            if (f >> value) savedDisplayScale_ = std::clamp(value, 1.f, 4.f);
        } else if (key == "user") {
            std::string v;
            if (f >> v && user_.empty())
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
    if (!f) return;
    f << "ui_scale " << uiScale_ << "\n";
    f << "ui_display_scale " << displayScale_ << "\n";
    if (!user_.empty())
        f << "user " << user_ << "\n";
}

void ClientApp::setupPost() {
    auto* win = getRenderWindow();
    if (!win) return;
    lastFbW_ = std::max(1u, win->getWidth());
    lastFbH_ = std::max(1u, win->getHeight());
    displayScale_ = std::max(1.f, win->getViewPointToPixelScale());
    if (!world_.setupSceneScaling(vp_, 1.f / displayScale_))
        Ogre::LogManager::getSingleton().logWarning("Scene scaling unavailable; using native scene resolution");
    Ogre::LogManager::getSingleton().logMessage(
        "Yonder scene " + std::to_string(unsigned(lastFbW_ * world_.sceneScale())) + "x" +
        std::to_string(unsigned(lastFbH_ * world_.sceneScale())) + " / UI " +
        std::to_string(lastFbW_) + "x" + std::to_string(lastFbH_));
}

void ClientApp::tickPost() {
    auto* win = getRenderWindow();
    if (!win) return;
    unsigned pw = win->getWidth();
    unsigned ph = win->getHeight();
    if (vp_) {
        pw = std::max(1, vp_->getActualWidth());
        ph = std::max(1, vp_->getActualHeight());
    }
    const float w = std::max(1.f, pw * world_.sceneScale());
    const float h = std::max(1.f, ph * world_.sceneScale());
    auto setVec = [](const char* matName, const char* param, const Ogre::Vector4& v) {
        auto& mm = Ogre::MaterialManager::getSingleton();
        if (!mm.resourceExists(matName, Ogre::RGN_DEFAULT)) return;
        auto mat = mm.getByName(matName, Ogre::RGN_DEFAULT);
        auto* pass = mat->getTechnique(0)->getPass(0);
        if (!pass->hasFragmentProgram()) return;
        auto p = pass->getFragmentProgramParameters();
        if (p->_findNamedConstantDefinition(param, false))
            p->setNamedConstant(param, v);
    };
    setVec("Yonder/SSAO", "pixelSize", Ogre::Vector4(2.f / w, 2.f / h, w, h));
    setVec("Yonder/BlurH", "blurDir", Ogre::Vector4(1.f / std::max(1.f, w * 0.25f), 0.f, 0.f, 0.f));
    setVec("Yonder/BlurV", "blurDir", Ogre::Vector4(0.f, 1.f / std::max(1.f, h * 0.25f), 0.f, 0.f));
    setVec("Yonder/Tonemap", "pixelSize", Ogre::Vector4(1.f / w, 1.f / h, w, h));
    if (cam_)
        world_.updatePostParams(cam_);
}

void ClientApp::syncFramebuffer() {
    auto* win = getRenderWindow();
    if (!win) return;
    const unsigned nw = std::max(1u, win->getWidth());
    const unsigned nh = std::max(1u, win->getHeight());
    const float scale = std::max(1.f, win->getViewPointToPixelScale());
    if (nw == lastFbW_ && nh == lastFbH_ && scale == displayScale_) return;
    if (nw < 16 || nh < 16) return;
    lastFbW_ = nw;
    lastFbH_ = nh;
    if (scale != displayScale_) {
        hud_.rescaleLayout(displayScale_, scale);
        displayScale_ = scale;
        world_.setupSceneScaling(vp_, 1.f / displayScale_);
        applyUiScale();
        saveSettings();
    }
    // The compositor resizes its scene texture with the window. Reflections
    // follow the world resolution, not the native UI framebuffer.
    world_.resizeReflection(std::max(256u, unsigned(nw * world_.sceneScale()) / 2),
                            std::max(256u, unsigned(nh * world_.sceneScale()) / 2));
}

void ClientApp::setupHud() {
    const std::string dir = settingsDir();
#if defined(_WIN32)
    _mkdir(dir.c_str());
#else
    ::mkdir(dir.c_str(), 0755);
#endif

    // Use ImGui's built-in font. Ogre ImGuiOverlay::addFont hands the TTF
    // buffer to ImGui, which frees it on DestroyContext while Ogre's Font
    // still owns it — that double-free crashed on quit.
    auto* overlay = initialiseImGui();
    overlay->setZOrder(500);
    // Rasterize the font at native density before Ogre uploads the atlas.
    // ImGui owns its built-in font data, avoiding Ogre font ownership issues.
    fontRasterScale_ = displayScale_;
#ifdef __APPLE__
    // Also stay sharp if a window opened on a 1x display moves to Retina.
    fontRasterScale_ = std::max(2.f, fontRasterScale_);
#endif
    ImFontConfig fontConfig;
    fontConfig.SizePixels = 13.f * fontRasterScale_;
    ImGui::GetIO().Fonts->AddFontDefault(&fontConfig);
    overlay->show();
    hud_.setIniPath(imguiIniPath());
    ImGui::LoadIniSettingsFromDisk(imguiIniPath().c_str());
    hud_.rescaleLayout(savedDisplayScale_, displayScale_);
    hud_.setup();
    applyUiScale();
    saveSettings();

    if (auto* imgui = getImGuiInputListener())
        addInputListener(imgui);
    addInputListener(this);
}

void ClientApp::applyUiScale() {
    hud_.applyScale(uiScale_, displayScale_, fontRasterScale_);
}

void ClientApp::showLogin() {
    loginVisible_ = true;
    looking_ = false;
    setChatFocus(false);
}

void ClientApp::hideLogin() {
    loginVisible_ = false;
}

void ClientApp::tryConnect() {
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

void ClientApp::startActionTimer(uint16_t id, const std::string& label, uint32_t durationMs) {
    actionActive_ = true;
    actionId_ = id;
    actionStopsOnMove_ = (id == 10 || id == 11);
    actionLabel_ = label.empty() ? "Action" : label;
    actionDuration_ = std::max(0.001f, durationMs / 1000.f);
    actionElapsed_ = 0.f;
}

void ClientApp::clearActionTimer() {
    actionActive_ = false;
    actionStopsOnMove_ = false;
    actionElapsed_ = 0.f;
}

void ClientApp::sendStopAction() {
    if (!actionActive_ && hud_.queuedActions == 0 && !hud_.combat.target) return;
    clearActionTimer();
    if (net_.connected()) {
        yonder::ContextTarget t;
        net_.sendBytes(yonder::encodeContextAct(0, t));
    }
}

void ClientApp::tickActionTimer(float dt) {
    if (!actionActive_) return;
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

void ClientApp::setInvVisible(bool on) {
    invVisible_ = on;
}

void ClientApp::setSkillsVisible(bool on) {
    skillsVisible_ = on;
}

void ClientApp::syncHud() {
    hud_.loginVisible = loginVisible_;
    hud_.user = &user_;
    hud_.pass = &pass_;
    hud_.loginStatus = loginStatus_;
    hud_.invVisible = invVisible_;
    hud_.skillsVisible = skillsVisible_;
    hud_.chatFocus = chatFocus_;
    hud_.chatDraft = &chatDraft_;
    hud_.chatLines = &chatLines_;
    hud_.inventory = &inventory_;
    hud_.selected = selected_;
    hud_.containerOpen = containerOpen_;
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
    hoverLabel_ = hover_.label;
    if (const auto* tool = activeItem())
        hoverLabel_ += world_.terrainInspectionLabel(hover_, localX_, localY_, skills_.digging, tool->type);
    hud_.hoverLabel = (hover_.kind != WorldPick::Kind::None) ? hoverLabel_.c_str() : nullptr;
    hud_.uiScale = uiScale_;
    hud_.fps = fps_;
}

void ClientApp::drawHud() {
    syncHud();
    yonder::HudCallbacks cb;
    cb.tryConnect = [this]() { tryConnect(); };
    cb.sendChat = [this]() { sendChat(); };
    cb.selectSlot = [this](uint8_t slot) {
        if (net_.connected())
            net_.sendBytes(yonder::encodeSelect(slot));
    };
    cb.queryInvContext = [this](yonder::EntityId itemId) { requestInvMenu(itemId); };
    cb.queryContainedContext = [this](yonder::EntityId itemId) { requestContainedMenu(itemId); };
    cb.queryWoundContext = [this](uint8_t part, uint32_t woundIndex) {
        requestWoundMenu(part, woundIndex);
    };
    cb.runMenu = [this](uint16_t act) { runMenu(act); };
    cb.closeMenu = [this]() { closeMenu(); };
    cb.combatCommand = [this](uint8_t op, yonder::EntityId id) { net_.sendBytes(yonder::encodeCombat(op,++combatSequence_,id)); };
    cb.animalCommand = [this](uint8_t op, yonder::EntityId id, yonder::EntityId mate, const std::string& name) {
        net_.sendBytes(yonder::encodeAnimalCommand(op,id,mate,name));
    };
    cb.inspectAnimal = [this](yonder::EntityId id) {
        net_.sendBytes(yonder::encodeContextAct(1,{11,0,0,0,id}));
    };
    hud_.draw(cb);
    invVisible_ = hud_.invVisible;
    skillsVisible_ = hud_.skillsVisible;
    containerOpen_ = hud_.containerOpen;
    if (hud_.chatFocus && !chatFocus_) stopMovementInput();
    chatFocus_ = hud_.chatFocus;
    loginVisible_ = hud_.loginVisible;
}

bool ClientApp::frameStarted(const Ogre::FrameEvent& evt) {
    OgreBites::ApplicationContext::frameStarted(evt);
    static bool iconApplied = false;
    if (!iconApplied) {
        yonder::applyAppIcon();
        iconApplied = true;
    }
    syncFramebuffer();
    const float dt = std::max(0.f, evt.timeSinceLastFrame);
    if (dt > 1e-5f) {
        const float inst = 1.f / dt;
        fps_ = (fps_ <= 1.f) ? inst : fps_ * 0.9f + inst * 0.1f;
    }
    if (!net_.connected()) {
        clearActionTimer();
        refreshTitle();
        Ogre::ImGuiOverlay::NewFrame();
        drawHud();
        return true;
    }
    std::vector<Incoming> msgs;
    if (!net_.poll(msgs)) {
        clearActionTimer();
        pushChat(ChatKind::Fail, "Disconnected");
        refreshTitle();
        Ogre::ImGuiOverlay::NewFrame();
        drawHud();
        return true;
    }
    for (const auto& m : msgs) handleIncoming(m);

    if (loggedIn_) {
        tickLocalMove(dt);
        tickVitals(dt);
        tickActionTimer(dt);
        if (!chatFocus_ && !looking_ && menuToken_ == 0 && !yonder::Hud::wantCaptureMouse())
            updateHover();
        else if (yonder::Hud::wantCaptureMouse()) {
            hover_ = {};
            world_.setHighlight(hover_, cam_);
        }
    }
    world_.tick(dt);
    tickPost();
    if (vp_) vp_->setBackgroundColour(world_.horizonColour());
    clockAcc_ += dt;
    if (loggedIn_ && clockAcc_ > 1.f) {
        clockAcc_ = 0.f;
        refreshTitle();
    }
    Ogre::ImGuiOverlay::NewFrame();
    drawHud();
    return true;
}

void ClientApp::updateHover() {
    if (!cam_ || !loggedIn_) return;
    const float w = float(getRenderWindow()->getWidth());
    const float h = float(getRenderWindow()->getHeight());
    if (w < 1 || h < 1) return;
    Ogre::Ray ray = cam_->getCameraToViewportRay(mouseX_ / w, mouseY_ / h);
    hover_ = world_.pick(ray, localX_, localY_);
    world_.setHighlight(hover_, cam_);
}

void ClientApp::requestInvMenu(yonder::EntityId itemId) {
    if (!net_.connected()) return;
    menuX_ = mouseX_;
    menuY_ = mouseY_;
    menuTarget_ = {};
    menuTarget_.kind = 6;
    menuTarget_.id = itemId;
    menuToken_ += 1;
    if (menuToken_ == 0) menuToken_ = 1;
    net_.sendBytes(yonder::encodeContextQuery(menuToken_, menuTarget_));
}

void ClientApp::requestContainedMenu(yonder::EntityId itemId) {
    if (!net_.connected()) return;
    menuX_ = mouseX_;
    menuY_ = mouseY_;
    menuTarget_ = {};
    menuTarget_.kind = 9;
    menuTarget_.id = itemId;
    menuToken_ += 1;
    if (menuToken_ == 0) menuToken_ = 1;
    net_.sendBytes(yonder::encodeContextQuery(menuToken_, menuTarget_));
}

void ClientApp::requestWoundMenu(uint8_t part, uint32_t woundIndex) {
    if (!net_.connected()) return;
    menuX_ = mouseX_;
    menuY_ = mouseY_;
    menuTarget_ = {};
    menuTarget_.kind = 8;
    menuTarget_.x = part;
    menuTarget_.id = woundIndex;
    menuToken_ += 1;
    if (menuToken_ == 0) menuToken_ = 1;
    net_.sendBytes(yonder::encodeContextQuery(menuToken_, menuTarget_));
}

void ClientApp::requestMenu(int x, int y) {
    if (hover_.kind == WorldPick::Kind::None || !net_.connected()) return;
    menuX_ = x;
    menuY_ = y;
    menuTarget_ = targetFromPick(hover_);
    menuToken_ += 1;
    if (menuToken_ == 0) menuToken_ = 1;
    net_.sendBytes(yonder::encodeContextQuery(menuToken_, menuTarget_));
}

void ClientApp::closeMenu() {
    menuToken_ = 0;
    menuAll_.clear();
    hud_.menuOpen = false;
    hud_.openMenuPopup = false;
}

void ClientApp::runMenu(uint16_t act) {
    net_.sendBytes(yonder::encodeContextAct(act, menuTarget_));
    closeMenu();
}

yonder::ContextTarget ClientApp::targetFromPick(const WorldPick& p) const {
    yonder::ContextTarget t;
    switch (p.kind) {
    case WorldPick::Kind::Mine:t.kind=10;t.id=p.id;t.edge=p.mineFace;break;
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

const yonder::InvItem* ClientApp::activeItem() const {
    if (inventory_.empty() || selected_ == 255 || selected_ >= inventory_.size())
        return nullptr;
    return &inventory_[selected_];
}

bool ClientApp::handActive() const {
    return activeItem() == nullptr;
}

void ClientApp::pushChat(ChatKind kind, const std::string& text) {
    if (text.empty()) return;
    chatLines_.push_back({kind, text});
    while (chatLines_.size() > 40) chatLines_.pop_front();
    logLine_ = text;
    refreshTitle();
}

void ClientApp::setChatFocus(bool on) {
    if (chatFocus_ == on)
        return;
    chatFocus_ = on;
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
        if (c >= 32 && c <= 126) t.push_back(c);
    }
    chatDraft_.clear();
    hud_.unfocusChat = true;
    chatFocus_ = false;
    if (t.empty())
        return;
    if (t.size() > 180) t.resize(180);
    net_.sendBytes(yonder::encodeChat(t));
}

void ClientApp::handleIncoming(const Incoming& msg) {
    using K = Incoming::Kind;
    switch (msg.kind) {
    case K::HandshakeOk:
        net_.sendBytes(yonder::encodeLogin(user_, pass_));
        break;
    case K::LoginFail:
        if (loginVisible_)
            loginStatus_ = "Login failed: " + msg.text;
        else
            pushChat(ChatKind::Fail, "Login failed: " + msg.text);
        break;
    case K::LoginOk:
        localId_ = msg.playerId;
        stopMovementInput();
        localMovement_.reset(msg.x,msg.y,yonder::movementNow());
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
        break;
    case K::Snapshot:
        world_.applySnapshot(msg.snapshot);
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
    case K::InputAck:
        if(localMovement_.acknowledge(msg.sequence,msg.x,msg.y,net_.moveSentAt(msg.sequence).value_or(yonder::movementNow())))
            setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        break;
    case K::Poses:
        for (const auto& pose : msg.poses) {
            world_.movePlayer(pose.id, pose.x, pose.y, pose.z, pose.yaw);
            if (pose.id == localId_) setAuthPos(pose.x, pose.y, pose.z, pose.yaw);
        }
        break;
    case K::Moved:
        world_.movePlayer(msg.playerId, msg.x, msg.y, msg.z, msg.yaw);
        if (msg.playerId == localId_)
            setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        break;
    case K::Corners:
        for (const auto& c : msg.corners) {
            uint16_t cx, cy;
            int32_t h;
            yonder::Material mat;
            std::tie(cx, cy, h, mat) = c;
            world_.setCorner(cx, cy, h, mat);
        }
        break;
    case K::ItemSpawn:
        world_.spawnItem(msg.item);
        break;
    case K::ItemRemove:
        world_.removeItem(msg.itemId);
        break;
    case K::WallRemoved:
        world_.removeWall(msg.wall); break;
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
        inventory_ = msg.inventory;
        carriedLightSeconds_=msg.carriedLightSeconds;
        selected_ = msg.selected;
        refreshTitle();
        {
            const yonder::InvItem* held=nullptr;
            for(const auto& item:inventory_) if(item.id==hud_.combat.mainHand) held=&item;
            if(held) world_.setHeldItem(held->type,true,held->material);
            else world_.setHeldItem(yonder::ItemType::Stick,false);
        }
        break;
    case K::Skills:
        skills_ = msg.skills;
        refreshTitle();
        break;
    case K::Log:
        pushChat(ChatKind::System, msg.text);
        break;
    case K::Error:
        pushChat(ChatKind::Fail, msg.text);
        break;
    case K::Chat:
        pushChat(ChatKind::Say, msg.player.name + ": " + msg.text);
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
        clearActionTimer();
        break;
    case K::Condition:
        condition_ = msg.condition;
        break;
    case K::Respawned:
        stopMovementInput();
        localMovement_.reset(msg.x,msg.y,yonder::movementNow());
        hud_.combat={};hud_.combatRemaining=0;hud_.combatFeedback.clear();world_.setCombatView(hud_.combat);
        setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        localX_ = msg.x;
        localY_ = msg.y;
        localZ_ = msg.z;
        localYaw_ = msg.yaw;
        camYaw_ = msg.yaw;
        updateCamera();
        break;
    case K::Container:
        containerOpen_ = true;
        containerId_ = msg.containerId;
        containerTitle_ = msg.containerLabel.empty() ? "Container" : msg.containerLabel;
        containerItems_ = msg.containerItems;
        break;
    case K::ContainerClosed:
        if (msg.containerId == containerId_ || containerId_ == 0) {
            containerOpen_ = false;
            containerItems_.clear();
            containerId_ = 0;
        }
        break;
    case K::CombatState:
        if(msg.combat.actorKind==0 && msg.combat.actor==localId_) {
            hud_.combat=msg.combat;
            hud_.combatTargetName=world_.combatTargetName(msg.combat.target);
            hud_.combatDuration=hud_.combatRemaining=float(msg.combat.remainingMs)/1000.f;
        }
        if(msg.combat.actorKind==0 && msg.combat.actor==localId_) {
            world_.setHeldItem(yonder::ItemType::Stick,false);
            for(const auto& item:inventory_) if(item.id==msg.combat.mainHand) world_.setHeldItem(item.type,true,item.material);
            world_.setCombatView(msg.combat);
        }
        world_.combatPhase(msg.combat);
        break;
    case K::CombatOutcome:
        if(msg.combat.target==localId_ || msg.combat.actor==localId_) {
            hud_.combatFeedback=msg.combatDamage>0 ? (msg.combat.target==localId_?"Received ":"Dealt ")+std::to_string(int(msg.combatDamage))+" damage" : "Miss";
            if(msg.guardBroken) hud_.guardBreakSeconds=1.f;
        }
        break;
    case K::AnimalInfo:
        if (hud_.animalId != msg.itemId) { hud_.animalName[0]=0; hud_.animalMate=0; }
        hud_.animalVisible=true; hud_.animalId=msg.itemId; hud_.animalOwner=msg.animalOwner;
        hud_.animalDescription=msg.text; hud_.animalMates=msg.animalMates;
        break;
    case K::ContextMenu:
        if (msg.token == 0 || msg.token != menuToken_) break;
        menuAll_ = msg.actions;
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
    net_.sendBytes(yonder::encodeContextAct(4, t));
}

bool ClientApp::gameplayKeysBlocked() const {
    return loginVisible_ || chatFocus_;
}

bool ClientApp::keyPressed(const OgreBites::KeyboardEvent& evt) {
    using namespace OgreBites;
    if (loginVisible_) {
        switch (evt.keysym.sym) {
        case ::SDLK_ESCAPE:
            getRoot()->queueEndRendering();
            return true;
        default:
            return true;
        }
    }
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
        getRoot()->queueEndRendering();
        return true;
    case ::SDLK_RETURN:
        setChatFocus(true);
        return true;
    default:
        break;
    }
    if (gameplayKeysBlocked())
        return true;
    switch (evt.keysym.sym) {
    case 'w': case 'W': keyW_ = true; break;
    case 'a': case 'A': keyA_ = true; break;
    case 's': case 'S': keyS_ = true; break;
    case 'd': case 'D': keyD_ = true; break;
    case 'f': case 'F': sendForage(); break;
    case 'c': case 'C': sendAction(5); break;
    case 'g': case 'G': sendAction(6); break;
    case 'q': case 'Q': sendAction(8); break;
    case 'r': case 'R': {
        auto e = world_.aimedEdge(localX_, localY_, camYaw_);
        net_.sendBytes(yonder::encodePlaceWall(e.kind, e.x, e.y));
        break;
    }
    case '0':
        net_.sendBytes(yonder::encodeSelect(255));
        break;
    case 'i': case 'I':
        setInvVisible(!invVisible_);
        break;
    case 'k': case 'K':
        setSkillsVisible(!skillsVisible_);
        break;
    case '[': case '{': {
        static const float kScaleSteps[] = {0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f};
        constexpr int kNumSteps = int(sizeof(kScaleSteps) / sizeof(kScaleSteps[0]));
        int cur = 0;
        for (int i = 0; i < kNumSteps; ++i)
            if (uiScale_ >= kScaleSteps[i] - 0.01f) cur = i;
        if (cur > 0) {
            uiScale_ = kScaleSteps[cur - 1];
            applyUiScale();
            saveSettings();
            pushChat(ChatKind::System,
                     "UI scale set to " + std::to_string(int(std::round(uiScale_ * 100))) +
                         "%  ([ / ] to adjust)");
        }
        break;
    }
    case ']': case '}': {
        static const float kScaleSteps[] = {0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f};
        constexpr int kNumSteps = int(sizeof(kScaleSteps) / sizeof(kScaleSteps[0]));
        int cur = kNumSteps - 1;
        for (int i = 0; i < kNumSteps; ++i)
            if (uiScale_ <= kScaleSteps[i] + 0.01f) { cur = i; break; }
        if (cur < kNumSteps - 1) {
            uiScale_ = kScaleSteps[cur + 1];
            applyUiScale();
            saveSettings();
            pushChat(ChatKind::System,
                     "UI scale set to " + std::to_string(int(std::round(uiScale_ * 100))) +
                         "%  ([ / ] to adjust)");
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

bool ClientApp::textInput(const OgreBites::TextInputEvent& evt) {
    (void)evt;
    return true;
}

bool ClientApp::keyReleased(const OgreBites::KeyboardEvent& evt) {
    switch (evt.keysym.sym) {
    case 'w': case 'W': keyW_ = false; break;
    case 'a': case 'A': keyA_ = false; break;
    case 's': case 'S': keyS_ = false; break;
    case 'd': case 'D': keyD_ = false; break;
    default: break;
    }
    syncMovementInput();
    return true;
}

bool ClientApp::mouseMoved(const OgreBites::MouseMotionEvent& evt) {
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

bool ClientApp::mousePressed(const OgreBites::MouseButtonEvent& evt) {
    if (loginVisible_) {
        looking_ = false;
        return true;
    }
    if (evt.button == OgreBites::BUTTON_LEFT) {
        if (yonder::Hud::wantCaptureMouse()) {
            looking_ = false;
            return true;
        }
        looking_ = true;
        return true;
    }
    if (evt.button == OgreBites::BUTTON_RIGHT) {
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

bool ClientApp::mouseReleased(const OgreBites::MouseButtonEvent& evt) {
    if (evt.button == OgreBites::BUTTON_LEFT)
        looking_ = false;
    return true;
}

void ClientApp::windowResized(Ogre::RenderWindow* rw) {
    (void)rw;
    syncFramebuffer();
    tickPost();
}

void ClientApp::setAuthPos(float x, float y, float z, float yaw) {
    authX_ = x;
    authY_ = y;
    authZ_ = z;
    authYaw_ = yaw;
    localMovement_.observe(x,y,yonder::movementNow());
}

void ClientApp::stopMovementInput() {
    keyW_=keyA_=keyS_=keyD_=false;
    net_.clearMoveIntent();
    if(loggedIn_) localMovement_.input(yonder::movementNow(),camYaw_,0,0,condition_.stamina>0 ? .5f : .25f);
}

void ClientApp::syncMovementInput() {
    if(!loggedIn_) return;
    if(!SDL_GetKeyboardFocus()) stopMovementInput();
    const int8_t forward=gameplayKeysBlocked() ? 0 : int8_t(int(keyW_)-int(keyS_));
    const int8_t strafe=gameplayKeysBlocked() ? 0 : int8_t(int(keyD_)-int(keyA_));
    net_.setMoveIntent(camYaw_,forward,strafe);
    localMovement_.input(yonder::movementNow(),camYaw_,forward,strafe,condition_.stamina>0 ? .5f : .25f);
}

void ClientApp::tickLocalMove(float dt) {
    carriedLightSeconds_=std::max(0.f,carriedLightSeconds_-dt);
    syncMovementInput();
    localYaw_=camYaw_;
    const auto position=localMovement_.sample(yonder::movementNow(),dt,[&](yonder::MovePosition old,yonder::MovePosition next) {
        return world_.predictMove(old,next,authZ_);
    });
    const float blend=1.f-std::exp(-12.f*std::max(0.f,dt));
    if(world_.undergroundAt(localX_,localY_,authZ_)) {
        localX_+=(authX_-localX_)*blend; localY_+=(authY_-localY_)*blend;
    } else { localX_=position.x; localY_=position.y; }
    localZ_+=(world_.groundedPlayerZ(localX_,localY_,authZ_)-localZ_)*blend;
    updateCamera(dt);
    world_.updateLighting(localX_,localY_,localZ_,carriedLightSeconds_,dt);
}

void ClientApp::updateCamera() {
    updateCamera(100.f);
}

void ClientApp::updateCamera(float dt) {
    auto* pivot = world_.cameraPivot();
    if (!pivot) return;
    const bool swimming = !world_.undergroundAt(localX_,localY_,localZ_) && world_.inWater(localX_, localY_);
    // Wade ↔ float snaps Z by about a metre. Fold that into the eye offset so
    // the view stays put, then ease toward standing or swim eye height.
    if (swimming != wasSwimming_ && dt < 1.f)
        visEyeHeight_ -= (localZ_ - lastLocalZ_);
    wasSwimming_ = swimming;
    lastLocalZ_ = localZ_;
    const float target = swimming ? kSwimEyeHeight : kEyeHeight;
    const float tau = swimming ? 0.55f : 0.35f;
    const float k = 1.f - std::exp(-std::max(0.f, dt) / tau);
    visEyeHeight_ += (target - visEyeHeight_) * k;
    pivot->setPosition(world_.playerOgrePos(localX_, localY_, localZ_ + visEyeHeight_));
    pivot->setOrientation(
        Ogre::Quaternion(Ogre::Radian(-camYaw_), Ogre::Vector3::UNIT_Y) *
        Ogre::Quaternion(Ogre::Radian(camPitch_), Ogre::Vector3::UNIT_X));
}

void ClientApp::refreshTitle() {
    std::ostringstream os;
    os << std::fixed << std::setprecision(1);
    os << "Yonder  |  ";
    if (!world_.climateCaption().empty())
        os << world_.climateCaption() << "  |  ";
    if (!handActive()) {
        const auto& it = *activeItem();
        os << "[" << yonder::itemDisplayName(it.type, it.material) << " QL " << it.quality
           << " dmg " << int(it.damage) << "]  ";
    } else {
        os << "[hand]  ";
    }
    os << inventory_.size() << " items  |  " << logLine_
       << "  |  WASD move  drag look  right-click  Enter chat  I inventory  K skills  0 hand  1-9 select  [ ] UI scale";
    if (SDL_Window* sw = SDL_GL_GetCurrentWindow())
        SDL_SetWindowTitle(sw, os.str().c_str());
}
