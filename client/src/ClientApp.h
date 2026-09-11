#pragma once

#include "Hud.h"
#include "NetClient.h"
#include "WorldView.h"

#include <OgreApplicationContext.h>
#include <OgreInput.h>
#include <Ogre.h>
#include <deque>
#include <string>
#include <vector>

class ClientApp : public OgreBites::ApplicationContext, public OgreBites::InputListener {
    friend struct ClientRecoveryCheck;
    friend struct ClientDisplayCheck;
public:
    ClientApp(std::string host, uint16_t port, std::string user, std::string pass,
              bool autoConnect = false);

    void setup() override;
    bool oneTimeConfig() override;
    void createRoot() override;
    void shutdown() override;
    bool frameStarted(const Ogre::FrameEvent& evt) override;
    bool keyPressed(const OgreBites::KeyboardEvent& evt) override;
    bool keyReleased(const OgreBites::KeyboardEvent& evt) override;
    bool textInput(const OgreBites::TextInputEvent& evt) override;
    bool mouseMoved(const OgreBites::MouseMotionEvent& evt) override;
    bool mousePressed(const OgreBites::MouseButtonEvent& evt) override;
    bool mouseReleased(const OgreBites::MouseButtonEvent& evt) override;
    void windowResized(Ogre::RenderWindow* rw) override;

private:
    void handleIncoming(const yonder::Incoming& msg);
    void sendAction(uint16_t id);
    void sendForage();
    void refreshTitle();
    void updateCamera();
    void updateCamera(float dt);
    void tickLocalMove(float dt);
    float carriedLightSeconds_=0;
    void setAuthPos(float x, float y, float z, float yaw);
    void setupHud();
    void setupPost();
    void tickPost();
    void syncFramebuffer();
    void applyUiScale();
    void loadSettings();
    void saveSettings();
    void tryConnect();
    void showLogin();
    void hideLogin();
    void tickVitals(float dt);
    void setInvVisible(bool on);
    void setSkillsVisible(bool on);
    void startActionTimer(uint16_t id, const std::string& label, uint32_t durationMs);
    void clearActionTimer();
    void tickActionTimer(float dt);
    void sendStopAction();
    void updateHover();
    void requestMenu(int x, int y);
    void requestInvMenu(yonder::EntityId itemId);
    void requestContainedMenu(yonder::EntityId itemId);
    void requestWoundMenu(uint8_t part, uint32_t woundIndex);
    void closeMenu();
    void runMenu(uint16_t act);
    void syncHud();
    void drawHud();
    yonder::ContextTarget targetFromPick(const yonder::WorldPick& p) const;
    bool handActive() const;
    const yonder::InvItem* activeItem() const;
    void pushChat(yonder::ChatKind kind, const std::string& text);
    void setChatFocus(bool on);
    void sendChat();
    bool gameplayKeysBlocked() const;

    std::string host_;
    uint16_t port_;
    std::string user_;
    std::string pass_;
    yonder::NetClient net_;
    yonder::WorldView world_;
    yonder::Hud hud_;
    Ogre::SceneManager* scn_ = nullptr;
    Ogre::SceneNode* camArm_ = nullptr;
    Ogre::Camera* cam_ = nullptr;
    Ogre::Viewport* vp_ = nullptr;
    unsigned lastFbW_ = 0;
    unsigned lastFbH_ = 0;
    float displayScale_ = 1.f;
    float savedDisplayScale_ = 1.f;
    float fontRasterScale_ = 1.f;
    float fps_ = 0.f;
    float clockAcc_ = 0.f;

    yonder::EntityId localId_ = 0;
    uint32_t combatSequence_ = 0;
    float localX_ = 16, localY_ = 16, localZ_ = 1, localYaw_ = 0;
    float authX_ = 16, authY_ = 16, authZ_ = 1, authYaw_ = 0;
    float camYaw_ = 0, camPitch_ = 0;
    float lastSentYaw_ = 0.f;
    float moveSendAcc_ = 0;
    uint32_t moveSequence_ = 0;
    uint32_t acknowledgedMove_ = 0;
    bool wasMoving_ = false;
    int8_t lastSentFwd_ = 0;
    int8_t lastSentStr_ = 0;
    bool keyW_ = false, keyA_ = false, keyS_ = false, keyD_ = false;
    bool loggedIn_ = false;
    bool looking_ = false;
    int mouseX_ = 0, mouseY_ = 0;
    int menuX_ = 0, menuY_ = 0;
    uint32_t menuToken_ = 0;
    yonder::ContextTarget menuTarget_{};
    yonder::WorldPick hover_{};
    std::string hoverLabel_;
    std::vector<yonder::ContextAction> menuAll_;
    bool invVisible_ = true;
    bool skillsVisible_ = false;
    float uiScale_ = 1.0f;
    std::deque<yonder::ChatLine> chatLines_;
    std::string chatDraft_;
    bool chatFocus_ = false;
    bool autoConnect_ = false;
    bool loginVisible_ = false;
    std::string loginStatus_;
    std::string logLine_ = "Connecting...";
    yonder::Skills skills_{};
    std::vector<yonder::InvItem> inventory_;
    uint8_t selected_ = 255;
    bool containerOpen_ = false;
    yonder::EntityId containerId_ = 0;
    std::string containerTitle_;
    std::vector<yonder::InvItem> containerItems_;
    bool actionActive_ = false;
    uint16_t actionId_ = 0;
    bool actionStopsOnMove_ = false;
    std::string actionLabel_;
    float actionDuration_ = 0.f;
    float actionElapsed_ = 0.f;
    yonder::PlayerCondition condition_{};
    float visDamage_ = 0.f;
    float visStamina_ = 100.f;
    float visHunger_ = 0.f;
    float visThirst_ = 0.f;
    float visMalnutrition_ = 0.f;
    float visTemperature_ = 50.f;
    float visEyeHeight_ = 1.52f;
    float lastLocalZ_ = 1.f;
    bool wasSwimming_ = false;
};
