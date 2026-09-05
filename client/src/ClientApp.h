#pragma once

#include "NetClient.h"
#include "WorldView.h"

#include <OgreApplicationContext.h>
#include <OgreInput.h>
#include <Ogre.h>
#include <OgreOverlay.h>
#include <OgreOverlayContainer.h>
#include <OgreTextAreaOverlayElement.h>
#include <deque>
#include <string>
#include <vector>

class ClientApp : public OgreBites::ApplicationContext, public OgreBites::InputListener {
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
    enum class ChatKind { System, Say, Fail };
    struct MenuRow {
        std::string label;
        uint8_t act = 0;
        enum class Kind { Action, OpenCraft, OpenCreate } kind = Kind::Action;
    };
    struct ChatLine {
        ChatKind kind = ChatKind::System;
        std::string text;
    };

    void handleIncoming(const yonder::Incoming& msg);
    void sendAction(uint16_t id);
    void refreshTitle();
    void updateCamera();
    void tickLocalMove(float dt);
    void clampLocalPos();
    void setAuthPos(float x, float y, float z, float yaw);
    void setupUi();
    void teardownUi();
    void rebuildUi();
    void loadSettings();
    void saveSettings();
    void tryConnect();
    void showLogin();
    void hideLogin();
    void layoutLogin();
    void refreshLogin();
    bool loginHitField(int x, int y, int& field) const;
    void layoutChat();
    void layoutBar();
    void layoutInv();
    void layoutSkills();
    void layoutAction();
    void layoutVitals();
    void refreshVitals();
    void tickVitals(float dt);
    void refreshInv();
    void refreshSkills();
    void refreshBarButtons();
    void setInvVisible(bool on);
    void setSkillsVisible(bool on);
    void startActionTimer(uint8_t id, const std::string& label, uint32_t durationMs);
    void clearActionTimer();
    void tickActionTimer(float dt);
    void sendStopAction();
    bool hudContains(int x, int y) const;
    bool barContains(int x, int y) const;
    bool barHit(int x, int y, int& button) const;
    bool invContains(int x, int y) const;
    bool invHit(int x, int y, int& row) const;
    bool skillsContains(int x, int y) const;
    void updateHover();
    void requestMenu(int x, int y);
    void requestInvMenu(int x, int y, int row);
    void showMenu(int x, int y);
    void closeMenu();
    void rebuildMenuRows();
    void showFlyout(MenuRow::Kind kind);
    void hideCraftFlyout();
    void runMenu(uint8_t act);
    bool menuHit(int x, int y, int& row) const;
    bool flyoutHit(int x, int y, int& row) const;
    int parentRow(MenuRow::Kind kind) const;
    const std::vector<MenuRow>& flyoutRows() const;
    yonder::ContextTarget targetFromPick(const yonder::WorldPick& p) const;
    bool handActive() const;
    const yonder::InvItem* activeItem() const;
    void pushChat(ChatKind kind, const std::string& text);
    void refreshChat();
    void setChatFocus(bool on);
    void sendChat();

    std::string host_;
    uint16_t port_;
    std::string user_;
    std::string pass_;
    yonder::NetClient net_;
    yonder::WorldView world_;
    Ogre::SceneManager* scn_ = nullptr;
    Ogre::SceneNode* camArm_ = nullptr;
    Ogre::Camera* cam_ = nullptr;
    Ogre::Viewport* vp_ = nullptr;
    float clockAcc_ = 0.f;

    uint32_t localId_ = 0;
    float localX_ = 16, localY_ = 16, localZ_ = 1, localYaw_ = 0;
    float authX_ = 16, authY_ = 16, authZ_ = 1, authYaw_ = 0;
    float camYaw_ = 0, camPitch_ = 0;
    float moveSendAcc_ = 0;
    bool wasMoving_ = false;
    bool keyW_ = false, keyA_ = false, keyS_ = false, keyD_ = false;
    bool loggedIn_ = false;
    bool looking_ = false;
    bool menuOpen_ = false;
    int mouseX_ = 0, mouseY_ = 0;
    int menuX_ = 0, menuY_ = 0;
    uint32_t menuToken_ = 0;
    yonder::ContextTarget menuTarget_{};
    yonder::WorldPick hover_{};
    std::vector<MenuRow> menuRows_;
    std::vector<MenuRow> craftRows_;
    std::vector<MenuRow> createRows_;
    MenuRow::Kind flyoutKind_ = MenuRow::Kind::OpenCraft;
    std::vector<yonder::ContextAction> menuAll_;
    struct InvRowUi {
        Ogre::OverlayContainer* row = nullptr;
        Ogre::OverlayContainer* icon = nullptr;
        Ogre::TextAreaOverlayElement* name = nullptr;
        Ogre::TextAreaOverlayElement* stats = nullptr;
    };
    struct BarBtnUi {
        Ogre::OverlayContainer* btn = nullptr;
        Ogre::TextAreaOverlayElement* caption = nullptr;
    };
    struct SkillRowUi {
        Ogre::OverlayContainer* row = nullptr;
        Ogre::TextAreaOverlayElement* name = nullptr;
        Ogre::TextAreaOverlayElement* value = nullptr;
    };

    Ogre::Overlay* menuOverlay_ = nullptr;
    Ogre::Overlay* popupOverlay_ = nullptr;
    Ogre::OverlayContainer* hudRoot_ = nullptr;
    Ogre::OverlayContainer* popupRoot_ = nullptr;
    Ogre::OverlayContainer* menuPanel_ = nullptr;
    Ogre::OverlayContainer* craftPanel_ = nullptr;
    Ogre::OverlayContainer* chatPanel_ = nullptr;
    Ogre::OverlayContainer* barPanel_ = nullptr;
    Ogre::OverlayContainer* invPanel_ = nullptr;
    Ogre::OverlayContainer* skillsPanel_ = nullptr;
    Ogre::OverlayContainer* actionPanel_ = nullptr;
    Ogre::OverlayContainer* actionFill_ = nullptr;
    Ogre::OverlayContainer* vitalsPanel_ = nullptr;
    Ogre::OverlayContainer* vitalsTracks_[6] = {};
    Ogre::OverlayContainer* vitalsFills_[6] = {};
    Ogre::TextAreaOverlayElement* vitalsLabels_[6] = {};
    Ogre::TextAreaOverlayElement* vitalsDisabled_ = nullptr;
    Ogre::OverlayContainer* loginPanel_ = nullptr;
    Ogre::TextAreaOverlayElement* hoverCaption_ = nullptr;
    Ogre::TextAreaOverlayElement* actionCaption_ = nullptr;
    Ogre::TextAreaOverlayElement* chatInput_ = nullptr;
    Ogre::TextAreaOverlayElement* invTitle_ = nullptr;
    Ogre::TextAreaOverlayElement* invEmpty_ = nullptr;
    Ogre::TextAreaOverlayElement* skillsTitle_ = nullptr;
    Ogre::TextAreaOverlayElement* loginTitle_ = nullptr;
    Ogre::TextAreaOverlayElement* loginUserCaption_ = nullptr;
    Ogre::TextAreaOverlayElement* loginPassCaption_ = nullptr;
    Ogre::TextAreaOverlayElement* loginHint_ = nullptr;
    Ogre::TextAreaOverlayElement* loginStatusCaption_ = nullptr;
    std::vector<Ogre::TextAreaOverlayElement*> menuCaptions_;
    std::vector<Ogre::TextAreaOverlayElement*> craftCaptions_;
    std::vector<Ogre::TextAreaOverlayElement*> chatCaptions_;
    std::vector<InvRowUi> invRows_;
    std::vector<BarBtnUi> barBtns_;
    std::vector<SkillRowUi> skillRows_;
    bool craftFlyoutOpen_ = false;
    int craftPanelX_ = 0;
    int craftPanelY_ = 0;
    bool invVisible_ = true;
    bool skillsVisible_ = false;
    float uiScale_ = 1.0f;
    std::deque<ChatLine> chatLines_;
    std::string chatDraft_;
    bool chatFocus_ = false;
    bool autoConnect_ = false;
    bool loginVisible_ = false;
    int loginField_ = 0;
    std::string loginStatus_;
    std::string logLine_ = "Connecting...";
    yonder::Skills skills_{};
    std::vector<yonder::InvItem> inventory_;
    uint8_t selected_ = 255;
    bool actionActive_ = false;
    uint8_t actionId_ = 0;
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
};
