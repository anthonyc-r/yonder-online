#include "ClientApp.h"
#include "Protocol.h"

#include <OgreRTShaderSystem.h>
#include <OgreInput.h>
#include <OgreOverlayManager.h>
#include <OgreOverlaySystem.h>
#include <OgrePanelOverlayElement.h>
#include <OgreFontManager.h>
#include <OgreFont.h>
#include <OgreImage.h>
#include <SDL.h>
#include <sstream>
#include <iomanip>
#include <cmath>
#include <algorithm>
#include <fstream>
#include <iostream>

using yonder::Incoming;
using yonder::WorldPick;

namespace {

constexpr int kChatRows = 8;
constexpr float kChatRowH = 16.f;
constexpr float kChatWidth = 460.f;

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
    ta->setColour(Ogre::ColourValue(0.95f, 0.95f, 0.9f));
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

} // namespace

ClientApp::ClientApp(std::string host, uint16_t port, std::string user, std::string pass)
    : OgreBites::ApplicationContext("YonderOnline"),
      host_(std::move(host)), port_(port), user_(std::move(user)), pass_(std::move(pass)) {}

void ClientApp::setup() {
    OgreBites::ApplicationContext::setup();
    addInputListener(this);

    scn_ = getRoot()->createSceneManager();
    if (auto* overlaySys = getOverlaySystem())
        scn_->addRenderQueueListener(overlaySys);
    auto* shadergen = Ogre::RTShader::ShaderGenerator::getSingletonPtr();
    shadergen->addSceneManager(scn_);

    world_.init(scn_);

    cam_ = scn_->createCamera("cam");
    cam_->setNearClipDistance(0.08f);
    cam_->setFarClipDistance(250.f);
    cam_->setFOVy(Ogre::Degree(75.f));
    cam_->setAutoAspectRatio(true);
    camArm_ = world_.cameraPivot()->createChildSceneNode("camArm");
    camArm_->setPosition(0, 0, 0);
    camArm_->attachObject(cam_);
    auto* vp = getRenderWindow()->addViewport(cam_);
    vp->setBackgroundColour(Ogre::ColourValue(0.52f, 0.68f, 0.88f));

    mouseX_ = int(getRenderWindow()->getWidth() / 2);
    mouseY_ = int(getRenderWindow()->getHeight() / 2);
    setupUi();
    setWindowGrab(false);

    if (!net_.connectTo(host_, port_)) {
        pushChat(ChatKind::Fail, "Failed to connect to " + host_);
        refreshTitle();
        return;
    }
    net_.sendBytes(yonder::encodeHandshake(1));
    pushChat(ChatKind::System, "Connected, logging in as " + user_);
    refreshTitle();
}

void ClientApp::shutdown() {
    setChatFocus(false);
    if (scn_ && getOverlaySystem())
        scn_->removeRenderQueueListener(getOverlaySystem());
    OgreBites::ApplicationContext::shutdown();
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
            font->setTrueTypeSize(16);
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

    auto& om = Ogre::OverlayManager::getSingleton();
    menuOverlay_ = om.create("YonderHud");
    menuOverlay_->setZOrder(400);
    auto* hudRoot = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderHudRoot"));
    hudRoot->setMetricsMode(Ogre::GMM_PIXELS);
    hudRoot->setPosition(0, 0);
    hudRoot->setDimensions(8192, 8192);
    menuOverlay_->add2D(hudRoot);

    chatPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderChatPanel"));
    chatPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    chatPanel_->setMaterialName("YonderChatBg");
    hudRoot->addChild(chatPanel_);

    menuPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderMenuPanel"));
    menuPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    menuPanel_->setMaterialName("YonderMenuBg");
    menuPanel_->hide();
    hudRoot->addChild(menuPanel_);

    if (fontOk) {
        hoverCaption_ = makeCaption("YonderHover", 16, 16, 18, 360);
        hudRoot->addChild(hoverCaption_);
        hoverCaption_->hide();
        for (int i = 0; i < 8; ++i) {
            auto* ta = makeCaption("YonderMenuRow" + std::to_string(i), 10, 8.f + float(i) * 26.f, 18, 280);
            menuPanel_->addChild(ta);
            menuCaptions_.push_back(ta);
        }
        for (int i = 0; i < kChatRows; ++i) {
            auto* ta = makeCaption("YonderChatRow" + std::to_string(i), 8, 6.f + float(i) * kChatRowH, 14, kChatWidth - 16);
            chatPanel_->addChild(ta);
            chatCaptions_.push_back(ta);
        }
        chatInput_ = makeCaption("YonderChatInput", 8, 6.f + float(kChatRows) * kChatRowH + 4.f, 15, kChatWidth - 16);
        chatInput_->setColour(Ogre::ColourValue(0.85f, 0.9f, 0.75f));
        chatPanel_->addChild(chatInput_);
    }
    layoutChat();
    refreshChat();
    menuOverlay_->show();
}

void ClientApp::layoutChat() {
    if (!chatPanel_ || !getRenderWindow()) return;
    const float h = 12.f + float(kChatRows) * kChatRowH + 24.f;
    const float y = float(getRenderWindow()->getHeight()) - h - 12.f;
    chatPanel_->setPosition(12, std::max(12.f, y));
    chatPanel_->setDimensions(kChatWidth, h);
}

bool ClientApp::frameStarted(const Ogre::FrameEvent& evt) {
    OgreBites::ApplicationContext::frameStarted(evt);
    (void)evt;
    if (!net_.connected()) {
        refreshTitle();
        return true;
    }
    std::vector<Incoming> msgs;
    if (!net_.poll(msgs)) {
        pushChat(ChatKind::Fail, "Disconnected");
        refreshTitle();
        return true;
    }
    for (const auto& m : msgs) handleIncoming(m);

    if (loggedIn_ && !chatFocus_) {
        int8_t fwd = int8_t((keyW_ ? 1 : 0) + (keyS_ ? -1 : 0));
        int8_t str = int8_t((keyD_ ? 1 : 0) + (keyA_ ? -1 : 0));
        localYaw_ = camYaw_;
        if (fwd != 0 || str != 0)
            net_.sendBytes(yonder::encodeMove(localYaw_, fwd, str));
        updateCamera();
        if (!looking_ && !menuOpen_)
            updateHover();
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
            hoverCaption_->setPosition(float(mouseX_ + 14), float(mouseY_ + 18));
            hoverCaption_->show();
        }
    }
}

void ClientApp::openMenu(int x, int y) {
    menuRows_.clear();
    using K = WorldPick::Kind;
    const yonder::InvItem* tool = activeItem();
    auto inReach = [&](int tx, int ty) {
        const int dx = tx - int(std::floor(localX_));
        const int dy = ty - int(std::floor(localY_));
        return std::max(std::abs(dx), std::abs(dy)) <= 1;
    };
    auto offerForage = [&](int tx, int ty) {
        if (!handActive() || !inReach(tx, ty)) return;
        if (tx < 0 || ty < 0 || tx >= int(world_.width()) || ty >= int(world_.height()))
            return;
        if (world_.faceMaterial(uint16_t(tx), uint16_t(ty)) != yonder::Material::Grass)
            return;
        for (const auto& row : menuRows_)
            if (row.act == MenuAct::Forage) return;
        menuRows_.push_back({"Forage", MenuAct::Forage});
    };
    switch (hover_.kind) {
    case K::Tile:
        menuRows_.push_back({"Examine", MenuAct::Examine});
        offerForage(int(hover_.x), int(hover_.y));
        if (tool && tool->type == yonder::ItemType::WoodenWall)
            menuRows_.push_back({"Place wall", MenuAct::Place});
        break;
    case K::Edge:
        menuRows_.push_back({"Examine", MenuAct::Examine});
        if (hover_.edge == yonder::EdgeKind::Horizontal) {
            offerForage(int(hover_.x), int(hover_.y));
            offerForage(int(hover_.x), int(hover_.y) - 1);
        } else {
            offerForage(int(hover_.x), int(hover_.y));
            offerForage(int(hover_.x) - 1, int(hover_.y));
        }
        if (tool && tool->type == yonder::ItemType::WoodenWall)
            menuRows_.push_back({"Place wall", MenuAct::Place});
        break;
    case K::Wall:
    case K::Item:
    case K::Player:
        menuRows_.push_back({"Examine", MenuAct::Examine});
        break;
    case K::None:
        return;
    }
    if (menuRows_.empty() || !menuPanel_) return;

    menuOpen_ = true;
    menuX_ = x;
    menuY_ = y;
    const float rowH = 26.f;
    const float width = 220.f;
    const float height = 8.f + rowH * float(menuRows_.size()) + 8.f;
    menuPanel_->setPosition(float(x), float(y));
    menuPanel_->setDimensions(width, height);
    for (size_t i = 0; i < menuCaptions_.size(); ++i) {
        if (i < menuRows_.size()) {
            menuCaptions_[i]->setCaption(menuRows_[i].label);
            menuCaptions_[i]->setPosition(12, 8.f + float(i) * rowH);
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
    menuRows_.clear();
    if (menuPanel_) menuPanel_->hide();
}

bool ClientApp::menuHit(int x, int y, int& row) const {
    if (!menuOpen_ || !menuPanel_) return false;
    const float w = menuPanel_->getWidth();
    const float h = menuPanel_->getHeight();
    if (x < menuX_ || y < menuY_ || x > menuX_ + int(w) || y > menuY_ + int(h))
        return false;
    row = int((y - menuY_ - 8) / 26);
    if (row < 0 || row >= int(menuRows_.size())) return false;
    return true;
}

yonder::AimedEdge ClientApp::placeEdge() const {
    if (hover_.kind == WorldPick::Kind::Edge || hover_.kind == WorldPick::Kind::Wall)
        return {hover_.edge, hover_.x, hover_.y};
    if (hover_.kind == WorldPick::Kind::Tile) {
        struct Cand { yonder::EdgeKind k; int x, y; float mx, my; };
        Cand cs[4] = {
            {yonder::EdgeKind::Horizontal, hover_.x, hover_.y, hover_.x + 0.5f, float(hover_.y)},
            {yonder::EdgeKind::Horizontal, hover_.x, hover_.y + 1, hover_.x + 0.5f, float(hover_.y + 1)},
            {yonder::EdgeKind::Vertical, hover_.x, hover_.y, float(hover_.x), hover_.y + 0.5f},
            {yonder::EdgeKind::Vertical, hover_.x + 1, hover_.y, float(hover_.x + 1), hover_.y + 0.5f},
        };
        Cand best = cs[0];
        float bestD = 1e9f;
        for (auto& c : cs) {
            float dx = localX_ - c.mx, dy = localY_ - c.my;
            float d = dx * dx + dy * dy;
            if (d < bestD) { bestD = d; best = c; }
        }
        return {best.k, uint16_t(best.x), uint16_t(best.y)};
    }
    return world_.aimedEdge(localX_, localY_, camYaw_);
}

void ClientApp::runMenu(MenuAct act) {
    switch (act) {
    case MenuAct::Forage: sendAction(4); break;
    case MenuAct::Craft: sendAction(5); break;
    case MenuAct::Drop: sendAction(6); break;
    case MenuAct::Dig: sendAction(8); break;
    case MenuAct::Place: {
        auto e = placeEdge();
        net_.sendBytes(yonder::encodePlaceWall(e.kind, e.x, e.y));
        break;
    }
    case MenuAct::Examine:
        pushChat(ChatKind::System, examineText());
        break;
    }
}

const yonder::InvItem* ClientApp::activeItem() const {
    if (inventory_.empty() || selected_ == 255 || selected_ >= inventory_.size())
        return nullptr;
    return &inventory_[selected_];
}

bool ClientApp::handActive() const {
    return activeItem() == nullptr;
}

std::string ClientApp::examineText() const {
    using K = WorldPick::Kind;
    std::ostringstream os;
    os << std::fixed << std::setprecision(1);
    switch (hover_.kind) {
    case K::Tile:
        os << "You examine the " << yonder::materialName(hover_.material) << " tile.";
        if (hover_.material == yonder::Material::Grass)
            os << " It looks like you could forage here.";
        break;
    case K::Edge:
        os << "You examine a " << hover_.label << ".";
        break;
    case K::Wall:
        os << "You examine a wooden wall, QL " << hover_.quality << ".";
        break;
    case K::Item:
        os << "You examine a " << yonder::itemName(hover_.itemType)
           << " on the ground, QL " << hover_.quality << ".";
        break;
    case K::Player:
        os << "You see " << (hover_.playerName.empty() ? "a player" : hover_.playerName) << ".";
        break;
    case K::None:
        os << "You see nothing of interest.";
        break;
    }
    return os.str();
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
        pushChat(ChatKind::Fail, "Login failed: " + msg.text);
        break;
    case K::LoginOk:
        localId_ = msg.playerId;
        localX_ = msg.x;
        localY_ = msg.y;
        localZ_ = msg.z;
        localYaw_ = msg.yaw;
        camYaw_ = msg.yaw;
        loggedIn_ = true;
        pushChat(ChatKind::System, "You enter the world.");
        break;
    case K::Snapshot:
        world_.applySnapshot(msg.snapshot);
        world_.addPlayer({localId_, localX_, localY_, localZ_, localYaw_, user_}, true);
        updateCamera();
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
        if (msg.playerId == localId_) {
            localX_ = msg.x;
            localY_ = msg.y;
            localZ_ = msg.z;
            localYaw_ = msg.yaw;
        }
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
    case K::Inventory:
        inventory_ = msg.inventory;
        selected_ = msg.selected;
        refreshTitle();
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
    default:
        break;
    }
}

void ClientApp::sendAction(uint16_t id) {
    net_.sendBytes(yonder::encodeEmpty(id));
}

bool ClientApp::keyPressed(const OgreBites::KeyboardEvent& evt) {
    using namespace OgreBites;
    if (chatFocus_) {
        switch (evt.keysym.sym) {
        case ::SDLK_ESCAPE:
            setChatFocus(false);
            return true;
        case ::SDLK_RETURN:
            sendChat();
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
        if (menuOpen_) {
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
    default:
        if (evt.keysym.sym >= '1' && evt.keysym.sym <= '9')
            net_.sendBytes(yonder::encodeSelect(uint8_t(evt.keysym.sym - '1')));
        break;
    }
    return true;
}

bool ClientApp::textInput(const OgreBites::TextInputEvent& evt) {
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
    if (looking_) {
        camYaw_ += evt.xrel * 0.005f;
        camPitch_ -= evt.yrel * 0.005f;
        camPitch_ = std::max(-1.5f, std::min(1.5f, camPitch_));
    }
    return true;
}

bool ClientApp::mousePressed(const OgreBites::MouseButtonEvent& evt) {
    if (evt.button == OgreBites::BUTTON_LEFT) {
        if (menuOpen_) {
            int row = -1;
            if (menuHit(evt.x, evt.y, row))
                runMenu(menuRows_[size_t(row)].act);
            closeMenu();
            looking_ = false;
            return true;
        }
        looking_ = true;
        return true;
    }
    if (evt.button == OgreBites::BUTTON_RIGHT) {
        if (menuOpen_) closeMenu();
        mouseX_ = evt.x;
        mouseY_ = evt.y;
        updateHover();
        if (hover_.kind != WorldPick::Kind::None)
            openMenu(evt.x, evt.y);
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
}

void ClientApp::updateCamera() {
    auto* pivot = world_.cameraPivot();
    if (!pivot) return;
    pivot->setPosition(world_.playerOgrePos(localX_, localY_, localZ_ + 1.62f));
    pivot->setOrientation(
        Ogre::Quaternion(Ogre::Radian(-camYaw_), Ogre::Vector3::UNIT_Y) *
        Ogre::Quaternion(Ogre::Radian(camPitch_), Ogre::Vector3::UNIT_X));
}

void ClientApp::refreshTitle() {
    std::ostringstream os;
    os << std::fixed << std::setprecision(1);
    os << "Yonder  forage " << skills_.foraging
       << "  carpentry " << skills_.carpentry
       << "  digging " << skills_.digging
       << "  |  ";
    if (!handActive()) {
        const auto& it = *activeItem();
        os << "[" << yonder::itemName(it.type) << " QL " << it.quality << "]  ";
    } else {
        os << "[hand]  ";
    }
    os << inventory_.size() << " items  |  " << logLine_
       << "  |  WASD move  drag look  right-click  Enter chat  0 hand  1-9 select";
    if (SDL_Window* sw = SDL_GL_GetCurrentWindow())
        SDL_SetWindowTitle(sw, os.str().c_str());
}
