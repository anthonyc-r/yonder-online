#pragma once
#include "WorldAudio.h"
#include "Hud.h"
#include "AssetPreview.h"
#include "AvatarCapture.h"
#include "NetClient.h"
#include "WorldView.h"
#include <SDL.h>
#include <memory>
#include <deque>
#include <string>
#include <vector>
class ClientApp {
  public:
    ClientApp(std::string host, uint16_t port, std::string user, std::string pass, bool autoConnect = false);
    ~ClientApp();
    void init(bool validation = false, const std::string &vulkanLibrary = {}, int captureWidth = 0, int captureHeight = 0);
    void renderTrailer(const std::string& shot, const std::string& directory, unsigned fps, unsigned frames);
    void run(uint32_t frames = 0, const std::string &screenshot = {}, bool resizeTest = false);
    void shutdown();
    void setRenderScale(float scale);
    void demo(bool civic = false);
    void assetPreview(int scene = 0, const std::string &focus = {}, const std::string &clip = {},float clipTime=-1,const std::string &outfit = {});
    void avatarCaptures(const std::string& manifest);
    bool keyPressed(const SDL_KeyboardEvent &);
    bool keyReleased(const SDL_KeyboardEvent &);
    bool mouseMoved(const SDL_MouseMotionEvent &);
    bool mousePressed(const SDL_MouseButtonEvent &);
    bool mouseReleased(const SDL_MouseButtonEvent &);
    void tick(float dt, double elapsedSeconds = -1);
    unsigned validationErrors() const;

  private:
    friend struct ClientRecoveryCheck;
    friend struct ClientActionCheck;
    friend struct ClientAudioCheck;
    friend struct ClientGraphicsCheck;
    friend struct ClientSkillProgressCheck;
    friend struct ClientMountedControlsCheck;
    void confirmRespawn(bool atBody);
    void handleIncoming(const yonder::Incoming &msg);
    void sendAction(uint16_t id);
    void sendContextAction(uint16_t id, const yonder::ContextTarget &target);
    void repeatLastAction();
    void sendForage();
    void refreshTitle();
    void refreshHeldEquipment();
    void updateCamera();
    void updateCamera(float dt);
    void tickLocalMove(float dt);
    void tickAudio(float dt, bool focused);
    void syncMovementInput(float dt = 0);
    bool climbingRope() const;
    void stopMovementInput();
    void releaseMovementKeys();
    yonder::LocalMovement localMovement_;
    float carriedLightSeconds_ = 0;
    void setAuthPos(float x, float y, float z, float yaw);
    void setupHud();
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
    void startActionTimer(uint16_t id, const std::string &label, uint32_t durationMs);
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
    void drawLoadingScreen();
    yonder::ContextTarget targetFromPick(const yonder::WorldPick &p) const;
    bool handActive() const;
    const yonder::InvItem *activeItem() const;
    void pushChat(yonder::ChatKind kind, const std::string &text);
    void setChatFocus(bool on);
    void sendChat();
    bool gameplayKeysBlocked() const;

    std::string host_;
    uint16_t port_;
    std::string user_;
    std::string pass_;
    yonder::NetClient net_;
    yonder::WorldView world_;
    std::unique_ptr<AssetPreview> preview_;
    std::deque<AvatarCapture> avatarCaptures_;
    int previewScene_=-1;
    yonder::Hud hud_;
    SDL_Window *window_ = nullptr;
    std::unique_ptr<yonder::graphics::Renderer> renderer_;
    yonder::graphics::Camera camera_;
    bool running_ = true, initialized_ = false, offline_ = false;
    unsigned lastFbW_ = 0;
    unsigned lastFbH_ = 0;
    float displayScale_ = 1.f;
    float savedDisplayScale_ = 1.f;
    float fontRasterScale_ = 1.f;
    float fps_ = 0.f;
    float clockAcc_ = 0.f;

    yonder::EntityId localId_ = 0;
    uint32_t combatSequence_ = 0;
    yonder::EntityId localShip_ = 0;
    yonder::VesselState localVessel_{};
    float localX_ = 16, localY_ = 16, localZ_ = 1, localYaw_ = 0;
    float authX_ = 16, authY_ = 16, authZ_ = 1, authYaw_ = 0;
    float camYaw_ = 0, camPitch_ = 0;
    bool autoWalk_ = false;
    bool keyW_ = false, keyA_ = false, keyS_ = false, keyD_ = false;
    bool swimUp_ = false, swimDown_ = false;
    bool loggedIn_ = false;
    bool loading_ = false, loadingSnapshotReceived_ = false, loadingInventoryReceived_ = false;
    unsigned loadingReadyFrames_ = 0;
    int civicArrivalChecks_ = 0;
    float civicArrivalDelay_ = 0;
    bool looking_ = false;
    int mouseX_ = 0, mouseY_ = 0;
    int menuX_ = 0, menuY_ = 0;
    uint32_t menuToken_ = 0;
    yonder::ContextTarget menuTarget_{};
    std::vector<yonder::EntityId> menuItems_;
    yonder::EntityId menuContainer_ = 0;
    yonder::GroundDecoration menuDecoration_;
    yonder::WorldAudio audio_;
    yonder::AudioSettings audioSettings_;
    yonder::GraphicsSettings graphicsSettings_;
    yonder::WorldPick hover_{};
    yonder::WorldPick trapHighlight_{};
    double trapHighlightUntil_ = 0, trapSlowUntil_ = 0;
    uint16_t lastAction_ = 0;
    bool lastActionLegacy_ = false;
    bool repeatRequested_ = false;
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
    bool skillsReceived_ = false;
    yonder::Skills skills_{};
    std::vector<yonder::InvItem> inventory_;
    uint8_t selected_ = 255;
    bool containerOpen_ = false;
    bool containerOpenPending_ = false;
    yonder::EntityId requestedContainerId_ = 0;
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
    yonder::LocomotionState locomotion_{};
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
