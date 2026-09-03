#include "ClientApp.h"
#include "Protocol.h"

#include <OgreRTShaderSystem.h>
#include <OgreInput.h>
#include <SDL.h>
#include <sstream>
#include <iomanip>
#include <cmath>
#include <iostream>

using yonder::Incoming;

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
    cam_->setNearClipDistance(0.1f);
    cam_->setFarClipDistance(250.f);
    cam_->setFOVy(Ogre::Degree(50.f));
    cam_->setAutoAspectRatio(true);
    camArm_ = world_.cameraPivot()->createChildSceneNode("camArm");
    camArm_->setPosition(0, 0.35f, 2.0f);
    camArm_->attachObject(cam_);
    auto* vp = getRenderWindow()->addViewport(cam_);
    vp->setBackgroundColour(Ogre::ColourValue(0.52f, 0.68f, 0.88f));

    setWindowGrab(true);

    if (!net_.connectTo(host_, port_)) {
        logLine_ = "Failed to connect to " + host_;
        refreshTitle();
        return;
    }
    net_.sendBytes(yonder::encodeHandshake(1));
    logLine_ = "Connected, logging in as " + user_;
    refreshTitle();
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
    }
    return true;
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
    camYaw_ += evt.xrel * 0.005f;
    camPitch_ -= evt.yrel * 0.005f;
    camPitch_ = std::max(-1.2f, std::min(0.15f, camPitch_));
    return true;
}

void ClientApp::updateCamera() {
    auto* pivot = world_.cameraPivot();
    if (!pivot) return;
    pivot->setPosition(world_.playerOgrePos(localX_, localY_, localZ_ + 1.35f));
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
       << "  |  WASD move  F forage  C craft  G drop  R place  Q dig  1-9 select";
    if (SDL_Window* sw = SDL_GL_GetCurrentWindow())
        SDL_SetWindowTitle(sw, os.str().c_str());
}
