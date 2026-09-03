#include "ClientApp.h"
#include "Protocol.h"

#include <OgreRTShaderSystem.h>
#include <OgreInput.h>
#include <OgreOverlayManager.h>
#include <OgrePanelOverlayElement.h>
#include <OgreFontManager.h>
#include <OgreFont.h>
#include <SDL.h>
#include <sstream>
#include <iomanip>
#include <cmath>
#include <fstream>
#include <iostream>

using yonder::Incoming;
using yonder::WorldPick;

namespace {

bool fileOk(const char* path) {
    std::ifstream f(path);
    return static_cast<bool>(f);
}

Ogre::TextAreaOverlayElement* makeCaption(const std::string& name, float x, float y, float h) {
    auto* ta = static_cast<Ogre::TextAreaOverlayElement*>(
        Ogre::OverlayManager::getSingleton().createOverlayElement("TextArea", name));
    ta->setMetricsMode(Ogre::GMM_PIXELS);
    ta->setPosition(x, y);
    ta->setDimensions(240, h);
    ta->setCharHeight(h);
    ta->setFontName("YonderUi");
    ta->setColour(Ogre::ColourValue(0.95f, 0.95f, 0.9f));
    ta->setAlignment(Ogre::TextAreaOverlayElement::Left);
    return ta;
}

} // namespace

ClientApp::ClientApp(std::string host, uint16_t port, std::string user, std::string pass)
    : OgreBites::ApplicationContext("YonderOnline"),
      host_(std::move(host)), port_(port), user_(std::move(user)), pass_(std::move(pass)) {}

void ClientApp::setup() {
    OgreBites::ApplicationContext::setup();
    addInputListener(this);

    scn_ = getRoot()->createSceneManager();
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
        logLine_ = "Failed to connect to " + host_;
        refreshTitle();
        return;
    }
    net_.sendBytes(yonder::encodeHandshake(1));
    logLine_ = "Connected, logging in as " + user_;
    refreshTitle();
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

    auto& mm = Ogre::MaterialManager::getSingleton();
    auto bg = mm.create("YonderMenuBg", Ogre::RGN_DEFAULT);
    auto* pass = bg->getTechnique(0)->getPass(0);
    pass->setLightingEnabled(false);
    pass->setDepthCheckEnabled(false);
    pass->setSceneBlending(Ogre::SBT_TRANSPARENT_ALPHA);
    pass->setDiffuse(0.07f, 0.08f, 0.1f, 0.92f);
    pass->setAmbient(0.07f, 0.08f, 0.1f);

    auto& om = Ogre::OverlayManager::getSingleton();
    menuOverlay_ = om.create("YonderHud");
    auto* hudRoot = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderHudRoot"));
    hudRoot->setMetricsMode(Ogre::GMM_PIXELS);
    hudRoot->setPosition(0, 0);
    hudRoot->setDimensions(8192, 8192);
    menuOverlay_->add2D(hudRoot);

    menuPanel_ = static_cast<Ogre::OverlayContainer*>(om.createOverlayElement("Panel", "YonderMenuPanel"));
    menuPanel_->setMetricsMode(Ogre::GMM_PIXELS);
    menuPanel_->setMaterialName("YonderMenuBg");
    menuPanel_->hide();
    hudRoot->addChild(menuPanel_);

    if (fontOk) {
        hoverCaption_ = makeCaption("YonderHover", 16, 16, 18);
        hudRoot->addChild(hoverCaption_);
        hoverCaption_->hide();
        for (int i = 0; i < 8; ++i) {
            auto* ta = makeCaption("YonderMenuRow" + std::to_string(i), 10, 8.f + float(i) * 26.f, 18);
            menuPanel_->addChild(ta);
            menuCaptions_.push_back(ta);
        }
    }
    menuOverlay_->show();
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
        logLine_ = "Disconnected";
        refreshTitle();
        return true;
    }
    for (const auto& m : msgs) handleIncoming(m);

    if (loggedIn_) {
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
    world_.setHighlight(hover_);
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
    switch (hover_.kind) {
    case K::Tile:
        menuRows_.push_back({"Forage", MenuAct::Forage});
        menuRows_.push_back({"Dig", MenuAct::Dig});
        menuRows_.push_back({"Place wall", MenuAct::Place});
        menuRows_.push_back({"Craft wooden wall", MenuAct::Craft});
        if (selected_ != 255) menuRows_.push_back({"Drop selected", MenuAct::Drop});
        break;
    case K::Corner:
        menuRows_.push_back({"Dig", MenuAct::Dig});
        break;
    case K::Edge:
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
    if (menuRows_.empty()) return;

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
    case MenuAct::Examine: {
        std::ostringstream os;
        os << std::fixed << std::setprecision(1);
        if (hover_.kind == WorldPick::Kind::Item)
            os << hover_.label << ", QL " << hover_.quality;
        else if (hover_.kind == WorldPick::Kind::Wall)
            os << hover_.label << ", QL " << hover_.quality;
        else if (hover_.kind == WorldPick::Kind::Player)
            os << hover_.label;
        else
            os << hover_.label;
        logLine_ = os.str();
        refreshTitle();
        break;
    }
    }
}

void ClientApp::handleIncoming(const Incoming& msg) {
    using K = Incoming::Kind;
    switch (msg.kind) {
    case K::HandshakeOk:
        net_.sendBytes(yonder::encodeLogin(user_, pass_));
        break;
    case K::LoginFail:
        logLine_ = "Login failed: " + msg.text;
        refreshTitle();
        break;
    case K::LoginOk:
        localId_ = msg.playerId;
        localX_ = msg.x;
        localY_ = msg.y;
        localZ_ = msg.z;
        localYaw_ = msg.yaw;
        camYaw_ = msg.yaw;
        loggedIn_ = true;
        logLine_ = "In world";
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
        logLine_ = msg.text;
        refreshTitle();
        break;
    case K::Error:
        logLine_ = msg.text;
        refreshTitle();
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
    switch (evt.keysym.sym) {
    case ::SDLK_ESCAPE:
        if (menuOpen_) {
            closeMenu();
            return true;
        }
        getRoot()->queueEndRendering();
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
    default:
        if (evt.keysym.sym >= '1' && evt.keysym.sym <= '9')
            net_.sendBytes(yonder::encodeSelect(uint8_t(evt.keysym.sym - '1')));
        break;
    }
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
    if (selected_ != 255 && selected_ < inventory_.size()) {
        const auto& it = inventory_[selected_];
        os << "[" << yonder::itemName(it.type) << " QL " << it.quality << "]  ";
    } else {
        os << "[no item]  ";
    }
    os << inventory_.size() << " items  |  " << logLine_
       << "  |  WASD move  drag look  hover highlight  right-click menu  1-9 select";
    if (SDL_Window* sw = SDL_GL_GetCurrentWindow())
        SDL_SetWindowTitle(sw, os.str().c_str());
}
