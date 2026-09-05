#include "ClientApp.h"
#include "Protocol.h"
#include "Paths.h"
#include "MacIcon.h"

#include <OgreRTShaderSystem.h>
#include <OgreInput.h>
#include <OgreOverlayManager.h>
#include <OgreOverlaySystem.h>
#include <OgrePanelOverlayElement.h>
#include <OgreFontManager.h>
#include <OgreFont.h>
#include <OgreImage.h>
#include <OgreDataStream.h>
#include <OgrePixelFormat.h>
#include <OgreResourceGroupManager.h>
#include <OgreTextureManager.h>
#include <OgreMaterialManager.h>
#include <OgreFileSystemLayer.h>
#include <OgreLogManager.h>
#include <SDL.h>
#include <sstream>
#include <iomanip>
#include <cmath>
#include <algorithm>
#include <fstream>
#include <iostream>
#include <cstdlib>
#include <sys/stat.h>
#ifdef _WIN32
#include <direct.h>
#endif

using yonder::Incoming;
using yonder::WorldPick;

namespace {

constexpr int kChatRows = 8;
constexpr float kChatRowH = 16.f;
constexpr float kChatWidth = 460.f;
constexpr int kInvMaxRows = 12;
constexpr int kMenuMaxRows = 12;
constexpr float kMenuRowH = 26.f;
constexpr float kMenuPad = 8.f;
constexpr float kMenuWidth = 240.f;
constexpr float kCraftWidth = 260.f;
constexpr float kInvWidth = 380.f;
constexpr float kInvRowH = 28.f;
constexpr float kInvIcon = 20.f;
constexpr float kInvHeader = 26.f;
constexpr float kInvPad = 8.f;
constexpr float kBarH = 28.f;
constexpr float kBarBtnW = 100.f;
constexpr float kBarBtnH = 22.f;
constexpr float kBarPad = 4.f;
constexpr float kBarBtnGap = 4.f;
constexpr int kBarBtnCount = 2;
constexpr int kSkillCount = 3;
constexpr float kSkillsWidth = 240.f;
constexpr const char* kBarBtnLabels[] = {"Inventory", "Skills"};
constexpr const char* kSkillNames[] = {"Foraging", "Carpentry", "Digging"};
constexpr float kActionW = 280.f;
constexpr float kActionH = 38.f;
constexpr float kVitalsW = 228.f;
constexpr float kVitalsRowH = 18.f;
constexpr float kExhaustedMoveSpeed = 0.5f;
constexpr int kVitalCount = 6;
constexpr const char* kVitalNames[] = {
    "Damage", "Stamina", "Hunger", "Thirst", "Malnutr.", "Temp."};
constexpr const char* kBodyPartNames[] = {
    "head", "torso", "left arm", "right arm", "left hand", "right hand",
    "left leg", "right leg", "left foot", "right foot"
};
constexpr float kLoginW = 440.f;
constexpr float kLoginH = 280.f;
constexpr float kMoveSpeed = 1.f;
constexpr float kMoveDtCap = 0.1f;
constexpr float kMoveSendHz = 20.f;
// Only hard-snap if totally desynced. Mid-move soft correction fights prediction
// and was snapping at 1 tile (~2 m) whenever auth lagged.
constexpr float kReconcileSnap = 4.f;
constexpr float kSettleRate = 10.f;
constexpr float kEyeHeight = 1.52f;
constexpr float kBodyOffset = 0.05f;

bool fileOk(const char* path) {
    std::ifstream f(path);
    return static_cast<bool>(f);
}

Ogre::TextAreaOverlayElement* makeCaption(const std::string& name, float x, float y, float h, float w = 240.f) {
    auto* ta = static_cast<Ogre::TextAreaOverlayElement*>(
        Ogre::OverlayManager::getSingleton().createOverlayElement("TextArea", name));
    ta->setMetricsMode(Ogre::GMM_PIXELS);
    ta->setPosition(x, y);
    ta->setDimensions(w, h);
    ta->setCharHeight(h);
    ta->setFontName("YonderUi");
    ta->setColour(Ogre::ColourValue(1.f, 1.f, 1.f, 1.f));
    ta->setAlignment(Ogre::TextAreaOverlayElement::Left);
    return ta;
}

void makeWhiteTex() {
    Ogre::Image img;
    img.create(Ogre::PF_BYTE_RGBA, 4, 4);
    img.setTo(Ogre::ColourValue::White);
    Ogre::TextureManager::getSingleton().loadImage("YonderWhite", Ogre::RGN_DEFAULT, img);
}

Ogre::MaterialPtr makeUiMat(const std::string& name, float r, float g, float b, float a) {
    auto mat = Ogre::MaterialManager::getSingleton().create(name, Ogre::RGN_DEFAULT);
    auto* pass = mat->getTechnique(0)->getPass(0);
    pass->setLightingEnabled(false);
    pass->setDepthCheckEnabled(false);
    pass->setDepthWriteEnabled(false);
    pass->setSceneBlending(Ogre::SBT_TRANSPARENT_ALPHA);
    auto* tu = pass->createTextureUnitState("YonderWhite");
    tu->setColourOperationEx(Ogre::LBX_SOURCE1, Ogre::LBS_MANUAL, Ogre::LBS_CURRENT,
                             Ogre::ColourValue(r, g, b, 1.f));
    tu->setAlphaOperation(Ogre::LBX_SOURCE1, Ogre::LBS_MANUAL, Ogre::LBS_CURRENT, a);
    return mat;
}

std::string itemIconMatName(yonder::ItemType t) {
    return "YonderItemIcon_" + std::to_string(int(t));
}

std::string itemDisplayName(yonder::ItemType type, yonder::ItemMaterial mat) {
    const char* matName = yonder::itemMaterialName(mat);
    if (!matName || matName[0] == '\0')
        return yonder::itemName(type);
    return std::string(matName) + " " + yonder::itemName(type);
}

void paintIcon(Ogre::Image& img, const Ogre::ColourValue& col) {
    const uint32_t w = uint32_t(img.getWidth());
    const uint32_t h = uint32_t(img.getHeight());
    const Ogre::ColourValue border(col.r * 0.35f, col.g * 0.35f, col.b * 0.35f, 1.f);
    const Ogre::ColourValue hi(
        std::min(1.f, col.r * 1.35f + 0.08f),
        std::min(1.f, col.g * 1.35f + 0.08f),
        std::min(1.f, col.b * 1.35f + 0.08f),
        1.f);
    for (uint32_t y = 0; y < h; ++y) {
        for (uint32_t x = 0; x < w; ++x) {
            Ogre::ColourValue c = col;
            if (x == 0 || y == 0 || x + 1 == w || y + 1 == h)
                c = border;
            else if (x == 1 || y == 1)
                c = hi;
            img.setColourAt(c, x, y, 0);
        }
    }
}

void makeItemIconMats() {
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    if (!rgm.resourceLocationExists(yonder::assetDir(), Ogre::RGN_DEFAULT))
        rgm.addResourceLocation(yonder::assetDir(), "FileSystem", Ogre::RGN_DEFAULT);
    for (int i = 0; i <= int(yonder::ItemType::Water); ++i) {
        auto t = yonder::ItemType(i);
        const std::string texName = itemIconMatName(t) + "Tex";
        const std::string matName = itemIconMatName(t);
        const char* sprite = nullptr;
        if (t == yonder::ItemType::Stick || t == yonder::ItemType::Shaft ||
            t == yonder::ItemType::Handle)
            sprite = "stick.png";
        else if (t == yonder::ItemType::Rock || t == yonder::ItemType::ShovelHead)
            sprite = "rock.png";
        if (sprite && rgm.resourceExistsInAnyGroup(sprite)) {
            Ogre::Image img;
            img.load(sprite, Ogre::RGN_DEFAULT);
            Ogre::TextureManager::getSingleton().loadImage(texName, Ogre::RGN_DEFAULT, img);
        } else {
            float r, g, b;
            yonder::itemRgb(t, r, g, b);
            Ogre::Image img;
            img.create(Ogre::PF_BYTE_RGBA, 24, 24);
            paintIcon(img, Ogre::ColourValue(r, g, b));
            Ogre::TextureManager::getSingleton().loadImage(texName, Ogre::RGN_DEFAULT, img);
        }
        auto mat = Ogre::MaterialManager::getSingleton().create(matName, Ogre::RGN_DEFAULT);
        auto* pass = mat->getTechnique(0)->getPass(0);
        pass->setLightingEnabled(false);
        pass->setDepthCheckEnabled(false);
        pass->setDepthWriteEnabled(false);
        pass->setSceneBlending(Ogre::SBT_TRANSPARENT_ALPHA);
        pass->createTextureUnitState(texName);
    }
}

void applyWindowIcon(SDL_Window* win) {
#ifdef __APPLE__
    (void)win;
    // Dock uses NSApplication's icon. SDL_SetWindowIcon can replace a valid
    // bundle icns with a broken bitmap, so load the icns/png through AppKit.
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
    if (host_.empty())
        host_ = "127.0.0.1";
    if (port_ == 0)
        port_ = 4000;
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
    trySet("VSync", "Yes");
    trySet("sRGB Gamma Conversion", "Yes");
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
    if (bundled.empty()) {
        cfgPath = mFSLayer->getWritablePath("ogre.cfg");
        logPath = mFSLayer->getWritablePath("ogre.log");
    } else {
        cfgPath = bundled + "/ogre.cfg";
        logPath = bundled + "/ogre.log";
    }
    mRoot = OGRE_NEW Ogre::Root(pluginsPath, cfgPath, logPath);
    mOverlaySystem = OGRE_NEW Ogre::OverlaySystem();
}

void ClientApp::setup() {
    loadSettings();
    OgreBites::ApplicationContext::setup();
    if (auto* rs = getRoot()->getRenderSystem())
        Ogre::LogManager::getSingleton().logMessage("Render system: " + rs->getName());
    applyWindowIcon(mWindows.empty() ? nullptr : mWindows[0].native);
    addInputListener(this);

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

    mouseX_ = int(getRenderWindow()->getWidth() / 2);
    mouseY_ = int(getRenderWindow()->getHeight() / 2);
    setupUi();
    setWindowGrab(false);

    if (autoConnect_) {
        if (!net_.connectTo(host_, port_)) {
            pushChat(ChatKind::Fail, "Failed to connect to " + host_);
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
    setChatFocus(false);
    saveSettings();
    if (scn_ && getOverlaySystem())
        scn_->removeRenderQueueListener(getOverlaySystem());
    OgreBites::ApplicationContext::shutdown();
}

static std::string settingsDir() {
#ifdef _WIN32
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

static std::string settingsPath() {
#ifdef _WIN32
    return settingsDir() + "\\settings.cfg";
#else
    return settingsDir() + "/settings.cfg";
#endif
}

void ClientApp::loadSettings() {
    std::ifstream f(settingsPath());
    if (!f) return;
    std::string key;
    while (f >> key) {
        if (key == "ui_scale") {
            float v = 1.0f;
            if (f >> v) {
                // clamp to reasonable range: 0.5 – 3.0
                uiScale_ = std::max(0.5f, std::min(3.0f, v));
            }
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
    if (!user_.empty())
        f << "user " << user_ << "\n";
}

void ClientApp::teardownUi() {
    // Destroy all overlay elements and the overlay itself so setupUi can recreate them cleanly.
    auto& om = Ogre::OverlayManager::getSingleton();
    // Helper to destroy an element by name (ignores if not found)
    auto destroyEl = [&](const std::string& name) {
        try { om.destroyOverlayElement(name); } catch (...) {}
    };
    destroyEl("YonderHover");
    destroyEl("YonderActionCaption");
    destroyEl("YonderActionFill");
    destroyEl("YonderActionPanel");
    destroyEl("YonderVitalsDisabled");
    for (int i = 0; i < kVitalCount; ++i) {
        destroyEl("YonderVitalFill" + std::to_string(i));
        destroyEl("YonderVitalTrack" + std::to_string(i));
        destroyEl("YonderVitalLabel" + std::to_string(i));
    }
    destroyEl("YonderVitalsPanel");
    for (int i = 0; i < kMenuMaxRows; ++i)
        destroyEl("YonderMenuRow" + std::to_string(i));
    for (int i = 0; i < kMenuMaxRows; ++i)
        destroyEl("YonderCraftRow" + std::to_string(i));
    for (int i = 0; i < kChatRows; ++i)
        destroyEl("YonderChatRow" + std::to_string(i));
    destroyEl("YonderChatInput");
    destroyEl("YonderInvTitle");
    destroyEl("YonderInvEmpty");
    for (int i = 0; i < kInvMaxRows; ++i) {
        destroyEl("YonderInvName" + std::to_string(i));
        destroyEl("YonderInvStats" + std::to_string(i));
        destroyEl("YonderInvIcon" + std::to_string(i));
        destroyEl("YonderInvRow" + std::to_string(i));
    }
    for (int i = 0; i < kBarBtnCount; ++i) {
        destroyEl("YonderBarBtnCap" + std::to_string(i));
        destroyEl("YonderBarBtn" + std::to_string(i));
    }
    destroyEl("YonderSkillsTitle");
    for (int i = 0; i < kSkillCount; ++i) {
        destroyEl("YonderSkillName" + std::to_string(i));
        destroyEl("YonderSkillValue" + std::to_string(i));
        destroyEl("YonderSkillRow" + std::to_string(i));
    }
    destroyEl("YonderChatPanel");
    destroyEl("YonderBarPanel");
    destroyEl("YonderInvPanel");
    destroyEl("YonderSkillsPanel");
    destroyEl("YonderMenuPanel");
    destroyEl("YonderCraftPanel");
    destroyEl("YonderLoginTitle");
    destroyEl("YonderLoginUser");
    destroyEl("YonderLoginPass");
    destroyEl("YonderLoginHint");
    destroyEl("YonderLoginStatus");
    destroyEl("YonderLoginPanel");
    destroyEl("YonderHudRoot");
    destroyEl("YonderPopupRoot");
    if (popupOverlay_) {
        om.destroy(popupOverlay_);
        popupOverlay_ = nullptr;
    }
    if (menuOverlay_) {
        om.destroy(menuOverlay_);
        menuOverlay_ = nullptr;
    }
    // Reset all pointers
    hudRoot_ = nullptr;
    popupRoot_ = nullptr;
    chatPanel_ = nullptr;
    barPanel_ = nullptr;
    invPanel_ = nullptr;
    skillsPanel_ = nullptr;
    menuPanel_ = nullptr;
    craftPanel_ = nullptr;
    hoverCaption_ = nullptr;
    actionPanel_ = nullptr;
    actionFill_ = nullptr;
    actionCaption_ = nullptr;
    vitalsPanel_ = nullptr;
    vitalsDisabled_ = nullptr;
    for (int i = 0; i < kVitalCount; ++i) {
        vitalsTracks_[i] = nullptr;
        vitalsFills_[i] = nullptr;
        vitalsLabels_[i] = nullptr;
    }
    chatInput_ = nullptr;
    invTitle_ = nullptr;
    invEmpty_ = nullptr;
    skillsTitle_ = nullptr;
    loginPanel_ = nullptr;
    loginTitle_ = nullptr;
    loginUserCaption_ = nullptr;
    loginPassCaption_ = nullptr;
    loginHint_ = nullptr;
    loginStatusCaption_ = nullptr;
    menuCaptions_.clear();
    craftCaptions_.clear();
    chatCaptions_.clear();
    invRows_.clear();
    barBtns_.clear();
    skillRows_.clear();
    menuOpen_ = false;
    craftFlyoutOpen_ = false;
}

void ClientApp::rebuildUi() {
    teardownUi();
    setupUi();
    pushChat(ChatKind::System,
             "UI scale set to " + std::to_string(int(std::round(uiScale_ * 100))) + "%  ([ / ] to adjust)");
}

void ClientApp::setupUi() {
    struct FontCand { const char* dir; const char* file; };
    const FontCand fonts[] = {
        {"/System/Library/Fonts/Supplemental", "Arial.ttf"},
        {"/System/Library/Fonts", "Helvetica.ttc"},
        {"C:/Windows/Fonts", "arial.ttf"},
        {"/usr/share/fonts/truetype/dejavu", "DejaVuSans.ttf"},
        {"/usr/share/fonts/truetype/liberation", "LiberationSans-Regular.ttf"},
    };
    auto& rgm = Ogre::ResourceGroupManager::getSingleton();
    bool fontOk = false;
    for (const auto& f : fonts) {
        std::string path = std::string(f.dir) + "/" + f.file;
        if (!fileOk(path.c_str())) continue;
        try {
            if (!rgm.resourceLocationExists(f.dir, "YonderFonts"))
                rgm.addResourceLocation(f.dir, "FileSystem", "YonderFonts");
            rgm.initialiseResourceGroup("YonderFonts");
            auto font = Ogre::FontManager::getSingleton().create("YonderUi", "YonderFonts");
            font->setType(Ogre::FT_TRUETYPE);
            font->setSource(f.file);
            font->setTrueTypeSize(int(std::round(16 * uiScale_)));
            font->setTrueTypeResolution(96);
            font->addCodePointRange({32, 126});
            font->load();
            fontOk = true;
            break;
        } catch (...) {
            continue;
        }
    }

    makeWhiteTex();
    makeUiMat("YonderMenuBg", 0.07f, 0.08f, 0.1f, 0.92f);
    makeUiMat("YonderChatBg", 0.04f, 0.05f, 0.07f, 0.78f);
    makeUiMat("YonderInvBg", 0.05f, 0.06f, 0.08f, 0.86f);
    makeUiMat("YonderInvRow", 0.10f, 0.11f, 0.14f, 0.35f);
    makeUiMat("YonderInvSel", 0.18f, 0.32f, 0.16f, 0.82f);
    makeUiMat("YonderActionBg", 0.06f, 0.07f, 0.09f, 0.88f);
    makeUiMat("YonderActionFill", 0.28f, 0.52f, 0.22f, 0.92f);
    makeUiMat("YonderVitalsBg", 0.05f, 0.06f, 0.07f, 0.82f);
    makeUiMat("YonderVitalTrack", 0.12f, 0.13f, 0.14f, 0.9f);
    makeUiMat("YonderVitalFill0", 0.78f, 0.18f, 0.16f, 0.95f);
    makeUiMat("YonderVitalFill1", 0.32f, 0.62f, 0.28f, 0.95f);
    makeUiMat("YonderVitalFill2", 0.78f, 0.48f, 0.18f, 0.95f);
    makeUiMat("YonderVitalFill3", 0.28f, 0.52f, 0.78f, 0.95f);
    makeUiMat("YonderVitalFill4", 0.58f, 0.32f, 0.55f, 0.95f);
    makeUiMat("YonderVitalFill5", 0.82f, 0.32f, 0.22f, 0.95f);
    makeItemIconMats();

    auto& om = Ogre::OverlayManager::getSingleton();
    menuOverlay_ = om.create("YonderHud");
    menuOverlay_->setZOrder(400);
    hudRoot_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderHudRoot"));
    hudRoot_->setMetricsMode(Ogre::GMM_PIXELS);
    hudRoot_->setPosition(0, 0);
    hudRoot_->setDimensions(8192, 8192);
    menuOverlay_->add2D(hudRoot_);

    popupOverlay_ = om.create("YonderPopups");
    popupOverlay_->setZOrder(650);
    popupRoot_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderPopupRoot"));
    popupRoot_->setMetricsMode(Ogre::GMM_PIXELS);
    popupRoot_->setPosition(0, 0);
    popupRoot_->setDimensions(8192, 8192);
    popupOverlay_->add2D(popupRoot_);

    chatPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderChatPanel"));
    chatPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    chatPanel_->setMaterialName("YonderChatBg");
    hudRoot_->addChild(chatPanel_);

    invPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderInvPanel"));
    invPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    invPanel_->setMaterialName("YonderInvBg");
    hudRoot_->addChild(invPanel_);

    barPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderBarPanel"));
    barPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    barPanel_->setMaterialName("YonderInvBg");
    hudRoot_->addChild(barPanel_);

    skillsPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderSkillsPanel"));
    skillsPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    skillsPanel_->setMaterialName("YonderInvBg");
    hudRoot_->addChild(skillsPanel_);

    menuPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderMenuPanel"));
    menuPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    menuPanel_->setMaterialName("YonderMenuBg");
    menuPanel_->hide();
    popupRoot_->addChild(menuPanel_);

    craftPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderCraftPanel"));
    craftPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    craftPanel_->setMaterialName("YonderMenuBg");
    craftPanel_->hide();
    popupRoot_->addChild(craftPanel_);

    actionPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderActionPanel"));
    actionPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    actionPanel_->setMaterialName("YonderActionBg");
    actionPanel_->hide();
    hudRoot_->addChild(actionPanel_);
    actionFill_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderActionFill"));
    actionFill_->setMetricsMode(Ogre::GMM_PIXELS);
    actionFill_->setMaterialName("YonderActionFill");
    actionPanel_->addChild(actionFill_);

    vitalsPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderVitalsPanel"));
    vitalsPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    vitalsPanel_->setMaterialName("YonderVitalsBg");
    hudRoot_->addChild(vitalsPanel_);
    for (int i = 0; i < kVitalCount; ++i) {
        const std::string id = std::to_string(i);
        vitalsTracks_[i] = static_cast<Ogre::OverlayContainer*>(
            om.createOverlayElement("Panel", "YonderVitalTrack" + id));
        vitalsTracks_[i]->setMetricsMode(Ogre::GMM_PIXELS);
        vitalsTracks_[i]->setMaterialName("YonderVitalTrack");
        vitalsPanel_->addChild(vitalsTracks_[i]);
        vitalsFills_[i] = static_cast<Ogre::OverlayContainer*>(
            om.createOverlayElement("Panel", "YonderVitalFill" + id));
        vitalsFills_[i]->setMetricsMode(Ogre::GMM_PIXELS);
        vitalsFills_[i]->setMaterialName("YonderVitalFill" + id);
        vitalsTracks_[i]->addChild(vitalsFills_[i]);
    }

    if (fontOk) {
        const float s = uiScale_;
        hoverCaption_ = makeCaption("YonderHover", 16*s, 16*s, 18*s, 360*s);
        hudRoot_->addChild(hoverCaption_);
        hoverCaption_->hide();
        actionCaption_ = makeCaption("YonderActionCaption", 10*s, 8*s, 16*s, (kActionW - 20)*s);
        actionCaption_->setAlignment(Ogre::TextAreaOverlayElement::Center);
        actionPanel_->addChild(actionCaption_);
        for (int i = 0; i < kVitalCount; ++i) {
            vitalsLabels_[i] = makeCaption(
                "YonderVitalLabel" + std::to_string(i), 6.f, 2.f, 12.f, 70.f);
            vitalsPanel_->addChild(vitalsLabels_[i]);
        }
        vitalsDisabled_ = makeCaption("YonderVitalsDisabled", 6.f, 2.f, 12.f, kVitalsW - 12.f);
        vitalsDisabled_->setColour(Ogre::ColourValue(0.92f, 0.55f, 0.4f));
        vitalsPanel_->addChild(vitalsDisabled_);
        for (int i = 0; i < kMenuMaxRows; ++i) {
            auto* ta = makeCaption("YonderMenuRow" + std::to_string(i), 10*s, (8.f + float(i) * 26.f)*s, 18*s, 220*s);
            menuPanel_->addChild(ta);
            ta->hide();
            menuCaptions_.push_back(ta);
        }
        for (int i = 0; i < kMenuMaxRows; ++i) {
            auto* ta = makeCaption("YonderCraftRow" + std::to_string(i), 10*s, (8.f + float(i) * 26.f)*s, 18*s, (kCraftWidth - 24.f)*s);
            craftPanel_->addChild(ta);
            ta->hide();
            craftCaptions_.push_back(ta);
        }
        for (int i = 0; i < kChatRows; ++i) {
            auto* ta = makeCaption("YonderChatRow" + std::to_string(i), 8*s, (6.f + float(i) * kChatRowH)*s, 14*s, (kChatWidth - 16)*s);
            chatPanel_->addChild(ta);
            chatCaptions_.push_back(ta);
        }
        chatInput_ = makeCaption("YonderChatInput", 8*s, (6.f + float(kChatRows) * kChatRowH + 4.f)*s, 15*s, (kChatWidth - 16)*s);
        chatInput_->setColour(Ogre::ColourValue(0.85f, 0.9f, 0.75f));
        chatPanel_->addChild(chatInput_);
        invTitle_ = makeCaption("YonderInvTitle", kInvPad*s, 6.f*s, 16*s, (kInvWidth - 16)*s);
        invTitle_->setCaption("Inventory");
        invPanel_->addChild(invTitle_);
        invEmpty_ = makeCaption("YonderInvEmpty", kInvPad*s, kInvHeader*s, 14*s, (kInvWidth - 16)*s);
        invEmpty_->setColour(Ogre::ColourValue(0.62f, 0.64f, 0.68f));
        invEmpty_->setCaption("Empty");
        invPanel_->addChild(invEmpty_);
        for (int i = 0; i < kInvMaxRows; ++i) {
            InvRowUi row;
            const std::string id = std::to_string(i);
            row.row = static_cast<Ogre::OverlayContainer*>(
                om.createOverlayElement("Panel", "YonderInvRow" + id));
            row.row->setMetricsMode(Ogre::GMM_PIXELS);
            row.row->setMaterialName("YonderInvRow");
            row.row->hide();
            invPanel_->addChild(row.row);
            row.icon = static_cast<Ogre::OverlayContainer*>(
                om.createOverlayElement("Panel", "YonderInvIcon" + id));
            row.icon->setMetricsMode(Ogre::GMM_PIXELS);
            row.icon->setDimensions(kInvIcon*s, kInvIcon*s);
            // Panels only grow a TEXCOORD0 vertex element after a textured
            // material is assigned and UVs are built. D3D11 crashes if the
            // icon is first shown with a texture but position-only vertices.
            row.icon->setMaterialName("YonderInvRow");
            row.icon->hide();
            row.row->addChild(row.icon);
            row.name = makeCaption("YonderInvName" + id, 0, 0, 14*s, 128*s);
            row.row->addChild(row.name);
            row.stats = makeCaption("YonderInvStats" + id, 0, 0, 13*s, 200*s);
            row.stats->setColour(Ogre::ColourValue(0.78f, 0.8f, 0.72f));
            row.row->addChild(row.stats);
            invRows_.push_back(row);
        }
        for (int i = 0; i < kBarBtnCount; ++i) {
            BarBtnUi btn;
            const std::string id = std::to_string(i);
            btn.btn = static_cast<Ogre::OverlayContainer*>(
                om.createOverlayElement("Panel", "YonderBarBtn" + id));
            btn.btn->setMetricsMode(Ogre::GMM_PIXELS);
            btn.btn->setMaterialName("YonderInvRow");
            barPanel_->addChild(btn.btn);
            btn.caption = makeCaption("YonderBarBtnCap" + id, 8.f * s, 3.f * s, 14.f * s, (kBarBtnW - 12.f) * s);
            btn.caption->setCaption(kBarBtnLabels[i]);
            btn.btn->addChild(btn.caption);
            barBtns_.push_back(btn);
        }
        skillsTitle_ = makeCaption("YonderSkillsTitle", kInvPad * s, 6.f * s, 16 * s, (kSkillsWidth - 16) * s);
        skillsTitle_->setCaption("Skills");
        skillsPanel_->addChild(skillsTitle_);
        for (int i = 0; i < kSkillCount; ++i) {
            SkillRowUi row;
            const std::string id = std::to_string(i);
            row.row = static_cast<Ogre::OverlayContainer*>(
                om.createOverlayElement("Panel", "YonderSkillRow" + id));
            row.row->setMetricsMode(Ogre::GMM_PIXELS);
            row.row->setMaterialName("YonderInvRow");
            skillsPanel_->addChild(row.row);
            row.name = makeCaption("YonderSkillName" + id, 8.f * s, 5.f * s, 14.f * s, 140.f * s);
            row.name->setCaption(kSkillNames[i]);
            row.row->addChild(row.name);
            row.value = makeCaption("YonderSkillValue" + id, 148.f * s, 5.f * s, 14.f * s, 80.f * s);
            row.value->setColour(Ogre::ColourValue(0.78f, 0.8f, 0.72f));
            row.value->setAlignment(Ogre::TextAreaOverlayElement::Right);
            row.row->addChild(row.value);
            skillRows_.push_back(row);
        }
        loginPanel_ = static_cast<Ogre::OverlayContainer*>(
            om.createOverlayElement("Panel", "YonderLoginPanel"));
        loginPanel_->setMetricsMode(Ogre::GMM_PIXELS);
        loginPanel_->setMaterialName("YonderMenuBg");
        loginPanel_->hide();
        popupRoot_->addChild(loginPanel_);
        loginTitle_ = makeCaption("YonderLoginTitle", 20*s, 18*s, 22*s, (kLoginW - 40)*s);
        loginTitle_->setCaption("Yonder");
        loginPanel_->addChild(loginTitle_);
        loginUserCaption_ = makeCaption("YonderLoginUser", 20*s, 64*s, 18*s, (kLoginW - 40)*s);
        loginPanel_->addChild(loginUserCaption_);
        loginPassCaption_ = makeCaption("YonderLoginPass", 20*s, 100*s, 18*s, (kLoginW - 40)*s);
        loginPanel_->addChild(loginPassCaption_);
        loginHint_ = makeCaption("YonderLoginHint", 20*s, 150*s, 14*s, (kLoginW - 40)*s);
        loginHint_->setColour(Ogre::ColourValue(0.7f, 0.74f, 0.68f));
        loginHint_->setCaption("New names are registered. Tab switches fields. Enter plays.");
        loginPanel_->addChild(loginHint_);
        loginStatusCaption_ = makeCaption("YonderLoginStatus", 20*s, 186*s, 15*s, (kLoginW - 40)*s);
        loginStatusCaption_->setColour(Ogre::ColourValue(0.95f, 0.72f, 0.45f));
        loginPanel_->addChild(loginStatusCaption_);
    }
    layoutChat();
    layoutBar();
    layoutInv();
    layoutSkills();
    layoutAction();
    layoutVitals();
    layoutLogin();
    refreshChat();
    refreshInv();
    refreshSkills();
    refreshBarButtons();
    refreshVitals();
    if (actionActive_)
        tickActionTimer(0.f);
    menuOverlay_->show();
    popupOverlay_->show();
    if (loginVisible_)
        showLogin();
}

void ClientApp::layoutChat() {
    if (!chatPanel_ || !getRenderWindow()) return;
    if (loginVisible_) {
        chatPanel_->hide();
        return;
    }
    const float s = uiScale_;
    const float h = (12.f + float(kChatRows) * kChatRowH + 24.f) * s;
    const float y = float(getRenderWindow()->getHeight()) - h - 12.f * s;
    chatPanel_->setPosition(12.f * s, std::max(12.f * s, y));
    chatPanel_->setDimensions(kChatWidth * s, h);
}

void ClientApp::layoutBar() {
    if (!barPanel_ || !getRenderWindow()) return;
    if (loginVisible_) {
        barPanel_->hide();
        return;
    }
    const float s = uiScale_;
    const float w = float(getRenderWindow()->getWidth());
    barPanel_->setPosition(0.f, 0.f);
    barPanel_->setDimensions(std::max(1.f, w), kBarH * s);
    const float btnY = (kBarH - kBarBtnH) * 0.5f * s;
    for (size_t i = 0; i < barBtns_.size(); ++i) {
        auto& btn = barBtns_[i];
        if (!btn.btn) continue;
        const float x = (kBarPad + float(i) * (kBarBtnW + kBarBtnGap)) * s;
        btn.btn->setPosition(x, btnY);
        btn.btn->setDimensions(kBarBtnW * s, kBarBtnH * s);
        if (btn.caption) {
            btn.caption->setPosition(8.f * s, 4.f * s);
            btn.caption->setDimensions((kBarBtnW - 12.f) * s, 14.f * s);
            btn.caption->setCharHeight(14.f * s);
        }
    }
    barPanel_->show();
}

void ClientApp::layoutInv() {
    if (!invPanel_ || !getRenderWindow()) return;
    if (loginVisible_) {
        invPanel_->hide();
        return;
    }
    const float s = uiScale_;
    const size_t shown = std::min(inventory_.size(), size_t(kInvMaxRows));
    const float body = shown == 0 ? 22.f * s : float(shown) * kInvRowH * s;
    const float h = (kInvHeader + kInvPad) * s + body;
    const float x = float(getRenderWindow()->getWidth()) - kInvWidth * s - 12.f * s;
    const float y = kBarH * s + 12.f * s;
    invPanel_->setPosition(std::max(12.f * s, x), y);
    invPanel_->setDimensions(kInvWidth * s, h);
    if (invVisible_)
        invPanel_->show();
    else
        invPanel_->hide();
}

void ClientApp::layoutSkills() {
    if (!skillsPanel_ || !getRenderWindow()) return;
    if (loginVisible_) {
        skillsPanel_->hide();
        return;
    }
    const float s = uiScale_;
    const float h = (kInvHeader + kInvPad) * s + float(kSkillCount) * kInvRowH * s;
    const float vitalsH = (float(kVitalCount) * kVitalsRowH + 22.f) * s;
    const float y = kBarH * s + 12.f * s + vitalsH + 8.f * s;
    skillsPanel_->setPosition(12.f * s, y);
    skillsPanel_->setDimensions(kSkillsWidth * s, h);
    for (size_t i = 0; i < skillRows_.size(); ++i) {
        auto& row = skillRows_[i];
        if (!row.row) continue;
        row.row->setPosition(6.f * s, (kInvHeader + float(i) * kInvRowH) * s);
        row.row->setDimensions((kSkillsWidth - 12.f) * s, (kInvRowH - 2.f) * s);
        if (row.name) {
            row.name->setPosition(8.f * s, 5.f * s);
            row.name->setDimensions(140.f * s, 14.f * s);
            row.name->setCharHeight(14.f * s);
        }
        if (row.value) {
            row.value->setPosition((kSkillsWidth - 20.f) * s, 5.f * s);
            row.value->setDimensions(80.f * s, 14.f * s);
            row.value->setCharHeight(14.f * s);
        }
    }
    if (skillsVisible_)
        skillsPanel_->show();
    else
        skillsPanel_->hide();
}

void ClientApp::layoutAction() {
    if (!actionPanel_ || !getRenderWindow()) return;
    const float s = uiScale_;
    const float w = kActionW * s;
    const float h = kActionH * s;
    const float x = (float(getRenderWindow()->getWidth()) - w) * 0.5f;
    const float y = float(getRenderWindow()->getHeight()) - h - 96.f * s;
    actionPanel_->setPosition(std::max(8.f * s, x), std::max(8.f * s, y));
    actionPanel_->setDimensions(w, h);
    if (actionFill_) {
        const float pad = 4.f * s;
        actionFill_->setPosition(pad, pad);
        actionFill_->setDimensions(std::max(0.f, w - pad * 2.f), std::max(0.f, h - pad * 2.f));
    }
    if (actionCaption_) {
        actionCaption_->setPosition(w * 0.5f, (h - 16.f * s) * 0.5f);
        actionCaption_->setDimensions(w - 16.f * s, 16.f * s);
        actionCaption_->setCharHeight(16.f * s);
    }
}

void ClientApp::layoutVitals() {
    if (!vitalsPanel_ || !getRenderWindow()) return;
    if (loginVisible_) {
        vitalsPanel_->hide();
        return;
    }
    const float s = uiScale_;
    const float w = kVitalsW * s;
    const float h = (float(kVitalCount) * kVitalsRowH + 22.f) * s;
    const float x = 12.f * s;
    const float y = kBarH * s + 8.f * s;
    vitalsPanel_->setPosition(x, y);
    vitalsPanel_->setDimensions(w, h);
    const float barLeft = 78.f * s;
    const float barW = w - barLeft - 8.f * s;
    const float barH = 8.f * s;
    for (int i = 0; i < kVitalCount; ++i) {
        const float rowY = (4.f + float(i) * kVitalsRowH) * s;
        if (vitalsLabels_[i]) {
            vitalsLabels_[i]->setPosition(6.f * s, rowY);
            vitalsLabels_[i]->setDimensions(72.f * s, 14.f * s);
            vitalsLabels_[i]->setCharHeight(12.f * s);
            vitalsLabels_[i]->setCaption(kVitalNames[i]);
        }
        if (vitalsTracks_[i]) {
            vitalsTracks_[i]->setPosition(barLeft, rowY + 3.f * s);
            vitalsTracks_[i]->setDimensions(barW, barH);
        }
    }
    if (vitalsDisabled_) {
        vitalsDisabled_->setPosition(6.f * s, (float(kVitalCount) * kVitalsRowH + 4.f) * s);
        vitalsDisabled_->setDimensions(w - 12.f * s, 14.f * s);
        vitalsDisabled_->setCharHeight(11.f * s);
    }
    refreshVitals();
    vitalsPanel_->show();
}

void ClientApp::refreshVitals() {
    if (!vitalsPanel_) return;
    const float vals[kVitalCount] = {
        visDamage_, visStamina_, visHunger_, visThirst_, visMalnutrition_, visTemperature_};
    for (int i = 0; i < kVitalCount; ++i) {
        if (!vitalsTracks_[i] || !vitalsFills_[i]) continue;
        const float tw = vitalsTracks_[i]->getWidth();
        const float th = vitalsTracks_[i]->getHeight();
        const float t = std::clamp(vals[i] / 100.f, 0.f, 1.f);
        vitalsFills_[i]->setPosition(0.f, 0.f);
        vitalsFills_[i]->setDimensions(tw * t, th);
    }
    if (vitalsDisabled_) {
        std::string cap;
        for (int i = 0; i < yonder::kBodyPartCount; ++i) {
            if (condition_.damage[i] > 50.f) {
                if (!cap.empty()) cap += ", ";
                cap += kBodyPartNames[i];
            }
        }
        if (cap.empty()) {
            vitalsDisabled_->setCaption("");
            vitalsDisabled_->hide();
        } else {
            vitalsDisabled_->setCaption("Disabled: " + cap);
            vitalsDisabled_->show();
        }
    }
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
    refreshVitals();
}

void ClientApp::layoutLogin() {
    if (!loginPanel_ || !getRenderWindow()) return;
    const float s = uiScale_;
    const float w = kLoginW * s;
    const float h = kLoginH * s;
    const float x = (float(getRenderWindow()->getWidth()) - w) * 0.5f;
    const float y = (float(getRenderWindow()->getHeight()) - h) * 0.5f;
    loginPanel_->setPosition(std::max(8.f * s, x), std::max(8.f * s, y));
    loginPanel_->setDimensions(w, h);
}

void ClientApp::refreshLogin() {
    const float s = uiScale_;
    auto paintField = [&](Ogre::TextAreaOverlayElement* el, const char* label,
                          const std::string& value, bool active, bool secret) {
        if (!el) return;
        std::string shown = secret ? std::string(value.size(), '*') : value;
        std::string cap = std::string(label) + "  " + shown;
        if (active)
            cap += "|";
        el->setCaption(cap);
        el->setColour(active ? Ogre::ColourValue(1.f, 1.f, 0.85f)
                             : Ogre::ColourValue(0.85f, 0.87f, 0.8f));
        el->setCharHeight(18.f * s);
    };
    paintField(loginUserCaption_, "Name", user_, loginField_ == 0, false);
    paintField(loginPassCaption_, "Password", pass_, loginField_ == 1, true);
    if (loginStatusCaption_)
        loginStatusCaption_->setCaption(loginStatus_);
}

void ClientApp::showLogin() {
    loginVisible_ = true;
    looking_ = false;
    setChatFocus(false);
    if (chatPanel_)
        chatPanel_->hide();
    if (barPanel_)
        barPanel_->hide();
    if (invPanel_)
        invPanel_->hide();
    if (skillsPanel_)
        skillsPanel_->hide();
    if (actionPanel_)
        actionPanel_->hide();
    if (vitalsPanel_)
        vitalsPanel_->hide();
    layoutLogin();
    refreshLogin();
    if (loginPanel_)
        loginPanel_->show();
    SDL_StartTextInput();
}

void ClientApp::hideLogin() {
    loginVisible_ = false;
    if (loginPanel_)
        loginPanel_->hide();
    SDL_StopTextInput();
    if (chatPanel_)
        chatPanel_->show();
    layoutBar();
    layoutInv();
    layoutSkills();
    layoutVitals();
    layoutChat();
    refreshBarButtons();
}

void ClientApp::tryConnect() {
    if (user_.empty() || pass_.empty()) {
        loginStatus_ = "Enter a name and password.";
        refreshLogin();
        return;
    }
    if (user_.size() > 16 || pass_.size() > 64) {
        loginStatus_ = "Name or password is too long.";
        refreshLogin();
        return;
    }
    net_.close();
    loggedIn_ = false;
    loginStatus_ = "Connecting to " + host_ + "...";
    refreshLogin();
    if (!net_.connectTo(host_, port_)) {
        loginStatus_ = "Could not reach the server.";
        refreshLogin();
        return;
    }
    net_.sendBytes(yonder::encodeHandshake(yonder::kProtocolVersion));
}

bool ClientApp::loginHitField(int x, int y, int& field) const {
    if (!loginVisible_ || !loginPanel_)
        return false;
    const float l = loginPanel_->getLeft();
    const float t = loginPanel_->getTop();
    const float w = loginPanel_->getWidth();
    const float h = loginPanel_->getHeight();
    if (x < int(l) || y < int(t) || x > int(l + w) || y > int(t + h))
        return false;
    const float s = uiScale_;
    const int localY = y - int(t);
    if (localY >= int(56.f * s) && localY < int(96.f * s)) {
        field = 0;
        return true;
    }
    if (localY >= int(96.f * s) && localY < int(140.f * s)) {
        field = 1;
        return true;
    }
    return false;
}

void ClientApp::startActionTimer(uint8_t id, const std::string& label, uint32_t durationMs) {
    actionActive_ = true;
    actionId_ = id;
    actionStopsOnMove_ = (id == 10 || id == 11);
    actionLabel_ = label.empty() ? "Action" : label;
    actionDuration_ = std::max(0.001f, durationMs / 1000.f);
    actionElapsed_ = 0.f;
    layoutAction();
    tickActionTimer(0.f);
    if (actionPanel_)
        actionPanel_->show();
}

void ClientApp::clearActionTimer() {
    actionActive_ = false;
    actionStopsOnMove_ = false;
    actionElapsed_ = 0.f;
    if (actionPanel_)
        actionPanel_->hide();
}

void ClientApp::sendStopAction() {
    if (!actionActive_) return;
    clearActionTimer();
    if (net_.connected()) {
        yonder::ContextTarget t;
        net_.sendBytes(yonder::encodeContextAct(0, t));
    }
}

void ClientApp::tickActionTimer(float dt) {
    if (!actionActive_) return;
    actionElapsed_ = std::min(actionDuration_, actionElapsed_ + dt);
    const float t = actionDuration_ <= 0.f ? 1.f : std::min(1.f, actionElapsed_ / actionDuration_);
    const float remain = std::max(0.f, actionDuration_ - actionElapsed_);
    if (actionFill_ && actionPanel_) {
        const float s = uiScale_;
        const float pad = 4.f * s;
        const float inner = std::max(0.f, actionPanel_->getWidth() - pad * 2.f);
        actionFill_->setDimensions(inner * t, std::max(0.f, actionPanel_->getHeight() - pad * 2.f));
    }
    if (actionCaption_) {
        std::ostringstream os;
        os << actionLabel_ << "  " << std::fixed << std::setprecision(1) << remain << "s";
        actionCaption_->setCaption(os.str());
    }
}

void ClientApp::refreshInv() {
    if (!invPanel_) return;
    if (invTitle_) {
        std::ostringstream os;
        os << "Inventory";
        if (!inventory_.empty()) {
            float kg = 0.f;
            for (const auto& it : inventory_) kg += it.weight;
            os << "  (" << inventory_.size() << ")  " << std::fixed << std::setprecision(2) << kg << " kg";
        }
        invTitle_->setCaption(os.str());
    }
    const size_t shown = std::min(inventory_.size(), size_t(kInvMaxRows));
    if (invEmpty_) {
        if (shown == 0) {
            invEmpty_->setCaption("Empty");
            invEmpty_->show();
        } else {
            invEmpty_->hide();
        }
    }
    for (size_t i = 0; i < invRows_.size(); ++i) {
        auto& row = invRows_[i];
        if (i >= shown) {
            row.row->hide();
            continue;
        }
        const auto& it = inventory_[i];
        const bool sel = selected_ == uint8_t(i);
        row.row->setMaterialName(sel ? "YonderInvSel" : "YonderInvRow");
        const float s = uiScale_;
        row.row->setPosition(6.f * s, (kInvHeader + float(i) * kInvRowH) * s);
        row.row->setDimensions((kInvWidth - 12.f) * s, (kInvRowH - 2.f) * s);
        row.icon->setMaterialName(itemIconMatName(it.type));
        static_cast<Ogre::PanelOverlayElement*>(row.icon)->setUV(0.f, 0.f, 1.f, 1.f);
        row.icon->setPosition(4.f * s, (kInvRowH - 2.f - kInvIcon) * 0.5f * s);
        row.icon->setDimensions(kInvIcon * s, kInvIcon * s);
        row.icon->show();
        const float textX = (4.f + kInvIcon + 8.f) * s;
        row.name->setPosition(textX, 5.f * s);
        row.name->setCaption(itemDisplayName(it.type, it.material));
        row.name->setColour(sel
            ? Ogre::ColourValue(0.92f, 1.f, 0.78f)
            : Ogre::ColourValue(1.f, 1.f, 1.f));
        std::ostringstream stats;
        stats << std::fixed << std::setprecision(1)
              << "QL " << it.quality
              << std::setprecision(2)
              << "  dmg " << int(it.damage)
              << "  " << it.weight << "kg";
        row.stats->setPosition(textX + 110.f * s, 6.f * s);
        row.stats->setCaption(stats.str());
        row.stats->setColour(it.damage >= 80
            ? Ogre::ColourValue(1.f, 0.55f, 0.4f)
            : Ogre::ColourValue(0.78f, 0.8f, 0.72f));
        row.row->show();
    }
    layoutInv();
}

void ClientApp::refreshSkills() {
    if (!skillsPanel_) return;
    const float values[] = {skills_.foraging, skills_.carpentry, skills_.digging};
    for (size_t i = 0; i < skillRows_.size(); ++i) {
        auto& row = skillRows_[i];
        if (!row.value) continue;
        std::ostringstream os;
        os << std::fixed << std::setprecision(1) << values[i];
        row.value->setCaption(os.str());
    }
    layoutSkills();
}

void ClientApp::refreshBarButtons() {
    const bool open[] = {invVisible_, skillsVisible_};
    for (size_t i = 0; i < barBtns_.size(); ++i) {
        auto& btn = barBtns_[i];
        if (!btn.btn) continue;
        btn.btn->setMaterialName(open[i] ? "YonderInvSel" : "YonderInvRow");
        if (btn.caption) {
            btn.caption->setColour(open[i]
                ? Ogre::ColourValue(0.92f, 1.f, 0.78f)
                : Ogre::ColourValue(1.f, 1.f, 1.f));
        }
    }
}

void ClientApp::setInvVisible(bool on) {
    invVisible_ = on;
    layoutInv();
    refreshBarButtons();
}

void ClientApp::setSkillsVisible(bool on) {
    skillsVisible_ = on;
    layoutSkills();
    refreshBarButtons();
}

bool ClientApp::invContains(int x, int y) const {
    if (!invVisible_ || !invPanel_ || !invPanel_->isVisible()) return false;
    const float l = invPanel_->getLeft();
    const float t = invPanel_->getTop();
    const float w = invPanel_->getWidth();
    const float h = invPanel_->getHeight();
    return x >= int(l) && y >= int(t) && x <= int(l + w) && y <= int(t + h);
}

bool ClientApp::invHit(int x, int y, int& row) const {
    if (!invContains(x, y) || inventory_.empty()) return false;
    const int localY = y - int(invPanel_->getTop()) - int(kInvHeader * uiScale_);
    if (localY < 0) return false;
    row = localY / int(kInvRowH * uiScale_);
    if (row < 0 || row >= int(std::min(inventory_.size(), size_t(kInvMaxRows))))
        return false;
    return true;
}

bool ClientApp::skillsContains(int x, int y) const {
    if (!skillsVisible_ || !skillsPanel_ || !skillsPanel_->isVisible()) return false;
    const float l = skillsPanel_->getLeft();
    const float t = skillsPanel_->getTop();
    const float w = skillsPanel_->getWidth();
    const float h = skillsPanel_->getHeight();
    return x >= int(l) && y >= int(t) && x <= int(l + w) && y <= int(t + h);
}

bool ClientApp::barContains(int x, int y) const {
    if (!barPanel_ || !barPanel_->isVisible()) return false;
    const float l = barPanel_->getLeft();
    const float t = barPanel_->getTop();
    const float w = barPanel_->getWidth();
    const float h = barPanel_->getHeight();
    return x >= int(l) && y >= int(t) && x <= int(l + w) && y <= int(t + h);
}

bool ClientApp::barHit(int x, int y, int& button) const {
    if (!barContains(x, y) || barBtns_.empty()) return false;
    for (size_t i = 0; i < barBtns_.size(); ++i) {
        const auto& btn = barBtns_[i];
        if (!btn.btn || !btn.btn->isVisible()) continue;
        const float l = barPanel_->getLeft() + btn.btn->getLeft();
        const float t = barPanel_->getTop() + btn.btn->getTop();
        const float w = btn.btn->getWidth();
        const float h = btn.btn->getHeight();
        if (x >= int(l) && y >= int(t) && x <= int(l + w) && y <= int(t + h)) {
            button = int(i);
            return true;
        }
    }
    return false;
}

bool ClientApp::hudContains(int x, int y) const {
    if (barContains(x, y) || invContains(x, y) || skillsContains(x, y))
        return true;
    if (vitalsPanel_ && vitalsPanel_->isVisible()) {
        const float l = vitalsPanel_->getLeft();
        const float t = vitalsPanel_->getTop();
        const float w = vitalsPanel_->getWidth();
        const float h = vitalsPanel_->getHeight();
        if (x >= int(l) && y >= int(t) && x <= int(l + w) && y <= int(t + h))
            return true;
    }
    return false;
}

bool ClientApp::frameStarted(const Ogre::FrameEvent& evt) {
    OgreBites::ApplicationContext::frameStarted(evt);
    static bool iconApplied = false;
    if (!iconApplied) {
        yonder::applyAppIcon();
        iconApplied = true;
    }
    const float dt = std::max(0.f, evt.timeSinceLastFrame);
    if (!net_.connected()) {
        clearActionTimer();
        refreshTitle();
        return true;
    }
    std::vector<Incoming> msgs;
    if (!net_.poll(msgs)) {
        clearActionTimer();
        pushChat(ChatKind::Fail, "Disconnected");
        refreshTitle();
        return true;
    }
    for (const auto& m : msgs) handleIncoming(m);

    if (loggedIn_) {
        tickLocalMove(dt);
        tickVitals(dt);
        tickActionTimer(dt);
        if (!chatFocus_ && !looking_ && !menuOpen_ && menuToken_ == 0 && !hudContains(mouseX_, mouseY_))
            updateHover();
        else if (hudContains(mouseX_, mouseY_) && hoverCaption_)
            hoverCaption_->hide();
    }
    world_.tick(dt);
    if (vp_) vp_->setBackgroundColour(world_.horizonColour());
    clockAcc_ += dt;
    if (loggedIn_ && clockAcc_ > 1.f) {
        clockAcc_ = 0.f;
        refreshTitle();
    }
    return true;
}

void ClientApp::updateHover() {
    if (!cam_ || !loggedIn_) return;
    const float w = float(getRenderWindow()->getWidth());
    const float h = float(getRenderWindow()->getHeight());
    if (w < 1 || h < 1) return;
    Ogre::Ray ray = cam_->getCameraToViewportRay(mouseX_ / w, mouseY_ / h);
    hover_ = world_.pick(ray);
    world_.setHighlight(hover_, cam_);
    if (hoverCaption_) {
        if (hover_.kind == WorldPick::Kind::None) {
            hoverCaption_->hide();
        } else {
            hoverCaption_->setCaption(hover_.label);
            hoverCaption_->setPosition(float(mouseX_) + 14.f * uiScale_, float(mouseY_) + 18.f * uiScale_);
            hoverCaption_->show();
        }
    }
}

void ClientApp::requestInvMenu(int x, int y, int row) {
    if (row < 0 || row >= int(inventory_.size()) || !net_.connected()) return;
    menuX_ = x;
    menuY_ = y;
    menuTarget_ = {};
    menuTarget_.kind = 6;
    menuTarget_.id = inventory_[size_t(row)].id;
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

void ClientApp::showMenu(int x, int y) {
    if (menuRows_.empty() || !menuPanel_) return;
    hideCraftFlyout();
    menuOpen_ = true;
    menuX_ = x;
    menuY_ = y;
    const float s = uiScale_;
    const float width = kMenuWidth * s;
    const float height = (kMenuPad + kMenuRowH * float(menuRows_.size()) + kMenuPad) * s;
    float px = float(x);
    float py = float(y);
    if (getRenderWindow()) {
        px = std::min(px, float(getRenderWindow()->getWidth()) - width - 4.f);
        py = std::min(py, float(getRenderWindow()->getHeight()) - height - 4.f);
        px = std::max(4.f, px);
        py = std::max(4.f, py);
    }
    menuX_ = int(px);
    menuY_ = int(py);
    menuPanel_->setPosition(px, py);
    menuPanel_->setDimensions(width, height);
    for (size_t i = 0; i < menuCaptions_.size(); ++i) {
        if (i < menuRows_.size()) {
            menuCaptions_[i]->setCaption(menuRows_[i].label);
            menuCaptions_[i]->setPosition(12.f * s, (kMenuPad + float(i) * kMenuRowH) * s);
            menuCaptions_[i]->setColour(Ogre::ColourValue(1.f, 1.f, 1.f));
            menuCaptions_[i]->show();
        } else {
            menuCaptions_[i]->hide();
        }
    }
    menuPanel_->show();
    if (hoverCaption_) hoverCaption_->hide();
}

void ClientApp::closeMenu() {
    menuOpen_ = false;
    menuToken_ = 0;
    menuRows_.clear();
    craftRows_.clear();
    createRows_.clear();
    menuAll_.clear();
    hideCraftFlyout();
    if (menuPanel_) menuPanel_->hide();
    for (auto* ta : menuCaptions_)
        ta->hide();
}

void ClientApp::rebuildMenuRows() {
    menuRows_.clear();
    craftRows_.clear();
    createRows_.clear();
    for (const auto& a : menuAll_) {
        if (a.group == yonder::kActionGroupCraft)
            craftRows_.push_back({a.label, a.id, MenuRow::Kind::Action});
        else if (a.group == yonder::kActionGroupCreate)
            createRows_.push_back({a.label, a.id, MenuRow::Kind::Action});
        else
            menuRows_.push_back({a.label, a.id, MenuRow::Kind::Action});
    }
    if (!craftRows_.empty())
        menuRows_.push_back({"Craft >", 0, MenuRow::Kind::OpenCraft});
    if (!createRows_.empty())
        menuRows_.push_back({"Create >", 0, MenuRow::Kind::OpenCreate});
    if (menuRows_.size() > size_t(kMenuMaxRows))
        menuRows_.resize(size_t(kMenuMaxRows));
    if (craftRows_.size() > size_t(kMenuMaxRows))
        craftRows_.resize(size_t(kMenuMaxRows));
    if (createRows_.size() > size_t(kMenuMaxRows))
        createRows_.resize(size_t(kMenuMaxRows));
}

int ClientApp::parentRow(MenuRow::Kind kind) const {
    for (size_t i = 0; i < menuRows_.size(); ++i)
        if (menuRows_[i].kind == kind)
            return int(i);
    return -1;
}

const std::vector<ClientApp::MenuRow>& ClientApp::flyoutRows() const {
    return flyoutKind_ == MenuRow::Kind::OpenCreate ? createRows_ : craftRows_;
}

void ClientApp::showFlyout(MenuRow::Kind kind) {
    flyoutKind_ = kind;
    const auto& rows = flyoutRows();
    if (rows.empty() || !craftPanel_ || !menuPanel_) return;
    const int parent = parentRow(kind);
    if (parent < 0) return;
    const float s = uiScale_;
    const float width = kCraftWidth * s;
    const float height = (kMenuPad + kMenuRowH * float(rows.size()) + kMenuPad) * s;
    float px = float(menuX_) + menuPanel_->getWidth() - 2.f * s;
    float py = float(menuY_) + (kMenuPad + float(parent) * kMenuRowH) * s;
    if (getRenderWindow()) {
        const float maxX = float(getRenderWindow()->getWidth()) - width - 4.f;
        const float maxY = float(getRenderWindow()->getHeight()) - height - 4.f;
        if (px > maxX)
            px = float(menuX_) - width + 2.f * s;
        py = std::min(py, maxY);
        px = std::max(4.f, px);
        py = std::max(4.f, py);
    }
    craftPanelX_ = int(px);
    craftPanelY_ = int(py);
    craftPanel_->setPosition(px, py);
    craftPanel_->setDimensions(width, height);
    for (size_t i = 0; i < craftCaptions_.size(); ++i) {
        if (i < rows.size()) {
            craftCaptions_[i]->setCaption(rows[i].label);
            craftCaptions_[i]->setPosition(12.f * s, (kMenuPad + float(i) * kMenuRowH) * s);
            craftCaptions_[i]->show();
        } else {
            craftCaptions_[i]->hide();
        }
    }
    for (size_t i = 0; i < menuCaptions_.size() && i < menuRows_.size(); ++i) {
        if (int(i) == parent)
            menuCaptions_[i]->setColour(Ogre::ColourValue(0.92f, 1.f, 0.78f));
        else
            menuCaptions_[i]->setColour(Ogre::ColourValue(1.f, 1.f, 1.f));
    }
    craftPanel_->show();
    craftFlyoutOpen_ = true;
}

void ClientApp::hideCraftFlyout() {
    craftFlyoutOpen_ = false;
    if (craftPanel_) craftPanel_->hide();
    for (auto* ta : craftCaptions_)
        ta->hide();
    for (size_t i = 0; i < menuCaptions_.size() && i < menuRows_.size(); ++i)
        menuCaptions_[i]->setColour(Ogre::ColourValue(1.f, 1.f, 1.f));
}

bool ClientApp::menuHit(int x, int y, int& row) const {
    if (!menuOpen_ || !menuPanel_) return false;
    const float w = menuPanel_->getWidth();
    const float h = menuPanel_->getHeight();
    if (x < menuX_ || y < menuY_ || x > menuX_ + int(w) || y > menuY_ + int(h))
        return false;
    row = int((y - menuY_ - int(kMenuPad * uiScale_)) / int(kMenuRowH * uiScale_));
    if (row < 0 || row >= int(menuRows_.size())) return false;
    return true;
}

bool ClientApp::flyoutHit(int x, int y, int& row) const {
    if (!craftFlyoutOpen_ || !craftPanel_) return false;
    const auto& rows = flyoutRows();
    const float w = craftPanel_->getWidth();
    const float h = craftPanel_->getHeight();
    if (x < craftPanelX_ || y < craftPanelY_ || x > craftPanelX_ + int(w) || y > craftPanelY_ + int(h))
        return false;
    row = int((y - craftPanelY_ - int(kMenuPad * uiScale_)) / int(kMenuRowH * uiScale_));
    if (row < 0 || row >= int(rows.size())) return false;
    return true;
}

void ClientApp::runMenu(uint8_t act) {
    net_.sendBytes(yonder::encodeContextAct(act, menuTarget_));
}

yonder::ContextTarget ClientApp::targetFromPick(const WorldPick& p) const {
    yonder::ContextTarget t;
    switch (p.kind) {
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
        t.kind = 4;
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
    refreshChat();
    refreshTitle();
}

void ClientApp::refreshChat() {
    const size_t n = chatCaptions_.size();
    const size_t start = chatLines_.size() > n ? chatLines_.size() - n : 0;
    for (size_t i = 0; i < n; ++i) {
        const size_t idx = start + i;
        if (idx < chatLines_.size()) {
            const auto& line = chatLines_[idx];
            chatCaptions_[i]->setCaption(line.text);
            switch (line.kind) {
            case ChatKind::Say:
                chatCaptions_[i]->setColour(Ogre::ColourValue(0.72f, 0.86f, 1.f));
                break;
            case ChatKind::Fail:
                chatCaptions_[i]->setColour(Ogre::ColourValue(1.f, 0.48f, 0.38f));
                break;
            case ChatKind::System:
                chatCaptions_[i]->setColour(Ogre::ColourValue(0.92f, 0.9f, 0.8f));
                break;
            }
            chatCaptions_[i]->show();
        } else {
            chatCaptions_[i]->setCaption("");
            chatCaptions_[i]->hide();
        }
    }
    if (chatInput_) {
        if (chatFocus_)
            chatInput_->setCaption("> " + chatDraft_ + "_");
        else
            chatInput_->setCaption("Press Enter to chat");
        chatInput_->show();
    }
}

void ClientApp::setChatFocus(bool on) {
    if (chatFocus_ == on) {
        refreshChat();
        return;
    }
    chatFocus_ = on;
    if (on) {
        SDL_StartTextInput();
        looking_ = false;
    } else {
        SDL_StopTextInput();
    }
    refreshChat();
}

void ClientApp::sendChat() {
    std::string t;
    for (char c : chatDraft_) {
        if (c >= 32 && c <= 126) t.push_back(c);
    }
    chatDraft_.clear();
    if (t.empty()) {
        refreshChat();
        return;
    }
    if (t.size() > 180) t.resize(180);
    net_.sendBytes(yonder::encodeChat(t));
    refreshChat();
}

void ClientApp::handleIncoming(const Incoming& msg) {
    using K = Incoming::Kind;
    switch (msg.kind) {
    case K::HandshakeOk:
        net_.sendBytes(yonder::encodeLogin(user_, pass_));
        break;
    case K::LoginFail:
        if (loginVisible_) {
            loginStatus_ = "Login failed: " + msg.text;
            refreshLogin();
        } else {
            pushChat(ChatKind::Fail, "Login failed: " + msg.text);
        }
        break;
    case K::LoginOk:
        localId_ = msg.playerId;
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
    case K::Chunk:
        world_.applyChunk(msg.chunk);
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
    case K::Moved:
        world_.movePlayer(msg.playerId, msg.x, msg.y, msg.z, msg.yaw);
        if (msg.playerId == localId_)
            setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        break;
    case K::Corners:
        for (const auto& c : msg.corners) {
            uint16_t cx, cy;
            int16_t h;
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
        selected_ = msg.selected;
        refreshInv();
        refreshTitle();
        if (const auto* it = activeItem())
            world_.setHeldItem(it->type, true);
        else
            world_.setHeldItem(yonder::ItemType::Stick, false);
        break;
    case K::Skills:
        skills_ = msg.skills;
        refreshSkills();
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
    case K::ActionDone:
        clearActionTimer();
        break;
    case K::Condition:
        condition_ = msg.condition;
        refreshVitals();
        break;
    case K::Respawned:
        setAuthPos(msg.x, msg.y, msg.z, msg.yaw);
        localX_ = msg.x;
        localY_ = msg.y;
        localZ_ = msg.z;
        localYaw_ = msg.yaw;
        camYaw_ = msg.yaw;
        updateCamera();
        break;
    case K::ContextMenu:
        if (msg.token == 0 || msg.token != menuToken_) break;
        menuAll_ = msg.actions;
        rebuildMenuRows();
        if (menuRows_.empty())
            closeMenu();
        else
            showMenu(menuX_, menuY_);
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

bool ClientApp::keyPressed(const OgreBites::KeyboardEvent& evt) {
    using namespace OgreBites;
    if (loginVisible_) {
        switch (evt.keysym.sym) {
        case ::SDLK_ESCAPE:
            getRoot()->queueEndRendering();
            return true;
        case ::SDLK_RETURN:
            tryConnect();
            return true;
        case ::SDLK_TAB:
            loginField_ = 1 - loginField_;
            refreshLogin();
            return true;
        case ::SDLK_BACKSPACE: {
            std::string& t = loginField_ == 0 ? user_ : pass_;
            if (!t.empty())
                t.pop_back();
            refreshLogin();
            return true;
        }
        default:
            return true;
        }
    }
    if (chatFocus_) {
        switch (evt.keysym.sym) {
        case ::SDLK_ESCAPE:
            setChatFocus(false);
            return true;
        case ::SDLK_RETURN:
            sendChat();
            setChatFocus(false);
            return true;
        case ::SDLK_BACKSPACE:
            if (!chatDraft_.empty()) chatDraft_.pop_back();
            refreshChat();
            return true;
        default:
            return true;
        }
    }
    switch (evt.keysym.sym) {
    case ::SDLK_ESCAPE:
        if (actionActive_) {
            sendStopAction();
            return true;
        }
        if (menuOpen_) {
            if (craftFlyoutOpen_) {
                hideCraftFlyout();
                return true;
            }
            closeMenu();
            return true;
        }
        getRoot()->queueEndRendering();
        return true;
    case ::SDLK_RETURN:
        setChatFocus(true);
        return true;
    case 'w': case 'W': keyW_ = true; break;
    case 'a': case 'A': keyA_ = true; break;
    case 's': case 'S': keyS_ = true; break;
    case 'd': case 'D': keyD_ = true; break;
    case 'f': case 'F': sendAction(4); break;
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
        if (cur > 0) { uiScale_ = kScaleSteps[cur - 1]; rebuildUi(); }
        break;
    }
    case ']': case '}': {
        static const float kScaleSteps[] = {0.5f, 0.75f, 1.0f, 1.25f, 1.5f, 2.0f};
        constexpr int kNumSteps = int(sizeof(kScaleSteps) / sizeof(kScaleSteps[0]));
        int cur = kNumSteps - 1;
        for (int i = 0; i < kNumSteps; ++i)
            if (uiScale_ <= kScaleSteps[i] + 0.01f) { cur = i; break; }
        if (cur < kNumSteps - 1) { uiScale_ = kScaleSteps[cur + 1]; rebuildUi(); }
        break;
    }
    default:
        if (evt.keysym.sym >= '1' && evt.keysym.sym <= '9')
            net_.sendBytes(yonder::encodeSelect(uint8_t(evt.keysym.sym - '1')));
        break;
    }
    return true;
}

bool ClientApp::textInput(const OgreBites::TextInputEvent& evt) {
    if (loginVisible_) {
        if (!evt.chars) return true;
        std::string& t = loginField_ == 0 ? user_ : pass_;
        const size_t maxLen = loginField_ == 0 ? 16 : 64;
        for (const char* p = evt.chars; *p; ++p) {
            const char c = *p;
            if (t.size() >= maxLen)
                break;
            if (loginField_ == 0) {
                if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                    (c >= '0' && c <= '9') || c == '_')
                    t.push_back(c);
            } else if (c >= 32 && c <= 126) {
                t.push_back(c);
            }
        }
        refreshLogin();
        return true;
    }
    if (!chatFocus_ || !evt.chars) return true;
    for (const char* p = evt.chars; *p; ++p) {
        if (*p >= 32 && *p <= 126 && chatDraft_.size() < 180)
            chatDraft_.push_back(*p);
    }
    refreshChat();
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
    return true;
}

bool ClientApp::mouseMoved(const OgreBites::MouseMotionEvent& evt) {
    mouseX_ = evt.x;
    mouseY_ = evt.y;
    if (menuOpen_) {
        int row = -1;
        if (flyoutHit(evt.x, evt.y, row)) {
            // Keep the flyout while the cursor is on it.
        } else if (menuHit(evt.x, evt.y, row)) {
            const MenuRow::Kind k = menuRows_[size_t(row)].kind;
            if (k == MenuRow::Kind::OpenCraft || k == MenuRow::Kind::OpenCreate)
                showFlyout(k);
            else
                hideCraftFlyout();
        }
    }
    if (looking_) {
        camYaw_ += evt.xrel * 0.005f;
        camPitch_ -= evt.yrel * 0.005f;
        camPitch_ = std::max(-1.5f, std::min(1.5f, camPitch_));
    }
    return true;
}

bool ClientApp::mousePressed(const OgreBites::MouseButtonEvent& evt) {
    if (loginVisible_) {
        if (evt.button == OgreBites::BUTTON_LEFT) {
            int field = -1;
            if (loginHitField(evt.x, evt.y, field)) {
                loginField_ = field;
                refreshLogin();
            }
        }
        looking_ = false;
        return true;
    }
    if (evt.button == OgreBites::BUTTON_LEFT) {
        if (menuOpen_) {
            int row = -1;
            if (flyoutHit(evt.x, evt.y, row)) {
                runMenu(flyoutRows()[size_t(row)].act);
                closeMenu();
                looking_ = false;
                return true;
            }
            if (menuHit(evt.x, evt.y, row)) {
                const MenuRow& r = menuRows_[size_t(row)];
                if (r.kind == MenuRow::Kind::OpenCraft || r.kind == MenuRow::Kind::OpenCreate) {
                    showFlyout(r.kind);
                    looking_ = false;
                    return true;
                }
                runMenu(r.act);
            }
            closeMenu();
            looking_ = false;
            return true;
        }
        int barBtn = -1;
        if (barHit(evt.x, evt.y, barBtn)) {
            if (barBtn == 0)
                setInvVisible(!invVisible_);
            else if (barBtn == 1)
                setSkillsVisible(!skillsVisible_);
            looking_ = false;
            return true;
        }
        if (barContains(evt.x, evt.y) || skillsContains(evt.x, evt.y)) {
            looking_ = false;
            return true;
        }
        int invRow = -1;
        if (invHit(evt.x, evt.y, invRow)) {
            uint8_t slot = (selected_ == uint8_t(invRow)) ? uint8_t(255) : uint8_t(invRow);
            net_.sendBytes(yonder::encodeSelect(slot));
            looking_ = false;
            return true;
        }
        if (invContains(evt.x, evt.y)) {
            looking_ = false;
            return true;
        }
        looking_ = true;
        return true;
    }
    if (evt.button == OgreBites::BUTTON_RIGHT) {
        if (menuOpen_) closeMenu();
        if (barContains(evt.x, evt.y) || skillsContains(evt.x, evt.y))
            return true;
        int invRow = -1;
        if (invHit(evt.x, evt.y, invRow)) {
            requestInvMenu(evt.x, evt.y, invRow);
            return true;
        }
        if (invContains(evt.x, evt.y))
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
    layoutChat();
    layoutBar();
    layoutInv();
    layoutSkills();
    layoutAction();
    layoutVitals();
    layoutLogin();
}

void ClientApp::setAuthPos(float x, float y, float z, float yaw) {
    authX_ = x;
    authY_ = y;
    authZ_ = z;
    authYaw_ = yaw;
}

void ClientApp::clampLocalPos() {
    uint16_t w = world_.width();
    uint16_t h = world_.height();
    if (w == 0 || h == 0) {
        return;
    }
    const float maxX = float(w) - 0.05f;
    const float maxY = float(h) - 0.05f;
    localX_ = std::max(0.05f, std::min(maxX, localX_));
    localY_ = std::max(0.05f, std::min(maxY, localY_));
}

void ClientApp::tickLocalMove(float dt) {
    int8_t fwd = 0;
    int8_t str = 0;
    if (!chatFocus_) {
        fwd = int8_t((keyW_ ? 1 : 0) + (keyS_ ? -1 : 0));
        str = int8_t((keyD_ ? 1 : 0) + (keyA_ ? -1 : 0));
    }
    const bool moving = fwd != 0 || str != 0;
    localYaw_ = camYaw_;

    if (moving && actionStopsOnMove_)
        sendStopAction();

    if (moving) {
        const float step = std::min(kMoveDtCap, dt);
        const float yaw = localYaw_;
        const float fn = float(fwd);
        const float sn = float(str);
        const float speed = (condition_.stamina > 0.f) ? kMoveSpeed : kExhaustedMoveSpeed;
        localX_ += (std::sin(yaw) * fn + std::cos(yaw) * sn) * speed * step;
        localY_ += (std::cos(yaw) * fn - std::sin(yaw) * sn) * speed * step;
        clampLocalPos();
        localZ_ = world_.terrainY(localX_, localY_) + kBodyOffset;
    }

    const float errX = authX_ - localX_;
    const float errY = authY_ - localY_;
    const float dist = std::sqrt(errX * errX + errY * errY);
    if (dist > kReconcileSnap) {
        localX_ = authX_;
        localY_ = authY_;
        localZ_ = authZ_;
    } else if (!moving && dist > 1e-4f) {
        // Trust prediction while moving; ease to the server only after release.
        const float k = 1.f - std::exp(-kSettleRate * dt);
        localX_ += errX * k;
        localY_ += errY * k;
        localZ_ = world_.terrainY(localX_, localY_) + kBodyOffset;
    }

    moveSendAcc_ += dt;
    const bool sendNow = moving && (moveSendAcc_ >= 1.f / kMoveSendHz || !wasMoving_);
    const bool sendStop = !moving && wasMoving_;
    if ((sendNow || sendStop) && net_.connected()) {
        net_.sendBytes(yonder::encodeMove(localYaw_, fwd, str));
        moveSendAcc_ = 0.f;
    }
    wasMoving_ = moving;
    updateCamera();
}

void ClientApp::updateCamera() {
    auto* pivot = world_.cameraPivot();
    if (!pivot) return;
    pivot->setPosition(world_.playerOgrePos(localX_, localY_, localZ_ + kEyeHeight));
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
        os << "[" << itemDisplayName(it.type, it.material) << " QL " << it.quality
           << " dmg " << int(it.damage) << "]  ";
    } else {
        os << "[hand]  ";
    }
    os << inventory_.size() << " items  |  " << logLine_
       << "  |  WASD move  drag look  right-click  Enter chat  I inventory  K skills  0 hand  1-9 select  [ ] UI scale";
    if (SDL_Window* sw = SDL_GL_GetCurrentWindow())
        SDL_SetWindowTitle(sw, os.str().c_str());
}
