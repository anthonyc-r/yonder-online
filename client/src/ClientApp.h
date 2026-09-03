#pragma once

#include "NetClient.h"
#include "WorldView.h"

#include <OgreApplicationContext.h>
#include <OgreInput.h>
#include <Ogre.h>
#include <string>

class ClientApp : public OgreBites::ApplicationContext, public OgreBites::InputListener {
public:
    ClientApp(std::string host, uint16_t port, std::string user, std::string pass);

    void setup() override;
    bool frameStarted(const Ogre::FrameEvent& evt) override;
    bool keyPressed(const OgreBites::KeyboardEvent& evt) override;
    bool keyReleased(const OgreBites::KeyboardEvent& evt) override;
    bool mouseMoved(const OgreBites::MouseMotionEvent& evt) override;

private:
    void handleIncoming(const yonder::Incoming& msg);
    void sendAction(uint16_t id);
    void refreshTitle();
    void updateCamera();

    std::string host_;
    uint16_t port_;
    std::string user_;
    std::string pass_;
    yonder::NetClient net_;
    yonder::WorldView world_;
    Ogre::SceneManager* scn_ = nullptr;
    Ogre::SceneNode* camArm_ = nullptr;
    Ogre::Camera* cam_ = nullptr;

    uint32_t localId_ = 0;
    float localX_ = 16, localY_ = 16, localZ_ = 1, localYaw_ = 0;
    float camYaw_ = 0, camPitch_ = -0.42f;
    bool keyW_ = false, keyA_ = false, keyS_ = false, keyD_ = false;
    bool loggedIn_ = false;
    std::string logLine_ = "Connecting...";
    yonder::Skills skills_{};
    std::vector<yonder::InvItem> inventory_;
    uint8_t selected_ = 255;
};
