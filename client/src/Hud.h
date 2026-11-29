#pragma once

#include "Protocol.h"
#include "WorldAudioSettings.h"
#include "GraphicsSettings.h"

#include "render/Renderer.h"
#include <imgui.h>
#include <cstdint>
#include <deque>
#include <functional>
#include <string>
#include <vector>

namespace yonder {

enum class ChatKind { System, Say, Fail, Emote };

struct ChatLine {
    ChatKind kind = ChatKind::System;
    std::string text;
};

struct HudCallbacks {
    std::function<void(const AudioSettings&)> audioChanged;
    std::function<void(const GraphicsSettings&)> graphicsChanged;
    std::function<void(bool)> vesselPlacement;
    std::function<bool(uint16_t,const ContextTarget&,uint64_t,uint64_t,const std::string&)> civicContext;
    std::function<void(uint8_t,EntityId,EntityId,const std::string&)> documentCommand;
    std::function<bool(uint8_t,EntityId,const std::string&)> identityCommand;
    std::function<void(uint8_t,EntityId,uint32_t,EntityId,uint32_t)> tradeCommand;
    std::function<void()> tryConnect;
    std::function<void(bool)> respawn;
    std::function<void()> sendChat;
    std::function<void()> quit;
    std::function<void(uint8_t slot)> selectSlot;
    std::function<void(EntityId itemId)> queryInvContext;
    std::function<void(EntityId itemId)> openInvContainer;
    std::function<void(uint8_t op, EntityId container, EntityId item)> containerCommand;
    std::function<void(EntityId source, EntityId target, const std::vector<EntityId>& items)> containerTransfer;
    std::function<void(EntityId itemId)> activateContainedWater;
    std::function<void(EntityId source, EntityId target, ItemType fluid)> pourFluid;
    std::function<void(EntityId itemId)> queryContainedContext;
    std::function<void(uint8_t part, uint32_t woundIndex)> queryWoundContext;
    std::function<void(uint16_t act)> runMenu;
    std::function<void()> closeMenu;
    std::function<void(uint8_t,EntityId,EntityId,const std::string&)> animalCommand;
    std::function<void(EntityId)> inspectAnimal;
    std::function<void(uint8_t,EntityId)> combatCommand;
};

class Hud {
public:
    void setup(graphics::Renderer* renderer = nullptr);
    std::vector<EntityId> inventoryContextItems(EntityId clicked) const;
    std::vector<EntityId> containerContextItems(EntityId clicked) const;
    std::vector<EntityId> containerSelection() const;
    std::vector<EntityId> inventorySelection() const {
        return selectedItems_.empty() ? std::vector<EntityId>{} : inventoryContextItems(selectedItems_.front());
    }
    void shutdown();
    void applyScale(float uiScale, float displayScale = 1.f, float fontRasterScale = 1.f);
    void setIniPath(const std::string& path);
    void rescaleLayout(float previousScale, float displayScale);

    bool tradeVisible=false;
    TradeState trade;
    void drawTrade(const HudCallbacks& cb);
    bool documentVisible=false, documentFocus=false;
    enum class DocumentMode { Read, Write, Contract };
    DocumentMode documentMode=DocumentMode::Read;
    EntityId documentId=0, documentPen=0, documentPress=0, documentSample=0;
    EntityId contextDocumentId=0, copySource=0, copyPress=0;
    int documentDropMode=-1, copyPage=1;
    ImVec2 documentDropPosition;
    void drawDocumentDrop(const HudCallbacks& cb);
    uint16_t documentPage=1, documentPages=1, printDone=0, printPages=0;
    bool autoPrinting=false, documentReady=false, documentPending=false;
    uint32_t documentCharacters=0;
    float documentQuality=1;
    std::string documentText, documentClue, submittedWriting;
    EntityId submittedWritingTarget=0;
    int contractKind=0, contractCopper=0, contractSilver=1, contractGold=0;
    float contractMinimumQuality=10, contractWeight=20;
    char documentDraft[8193]={};
    void drawDocuments(const HudCallbacks& cb);
    bool drawDocumentContext(uint16_t action,const HudCallbacks& cb);
    bool drawCivicContext(const ContextAction& action,const HudCallbacks& cb);
    bool drawIdentityContext(uint16_t action);
    char identityDraft[641]={};
    EntityId identityDraftTarget=0;
    uint16_t identityDraftAction=0;
    void drawIdentityEditor(const HudCallbacks& cb);
    bool identityVisible=false, identityFocus=false;
    bool deathVisible = false;
    bool respawnPending = false;
    bool respawnAtBody = false;
    DeathInfo death;
    bool loginVisible = false;
    bool loading = false;
    bool quitConfirmationOpen = false;
    std::string* user = nullptr;
    std::string* pass = nullptr;
    std::string loginStatus;

    CombatState combat;
    float combatRemaining=0, combatDuration=0, guardBreakSeconds=0;
    std::string combatFeedback, combatTargetName;
    bool animalVisible = false, animalOwner = false;
    EntityId animalId = 0;
    std::string animalDescription;
    std::vector<std::pair<EntityId,std::string>> animalMates;
    char animalName[49] = {};
    int animalMate = 0;
    bool civicVisible = false;
    bool civicReady = false, civicPending = false, civicFocus = false, civicRefresh = false;
    uint16_t civicAction = 2200, civicPendingAction = 0;
    ContextTarget civicTarget{};
    ContextTarget contextTarget{};
    uint16_t civicInlineAction=0;
    int civicInlineAmount=1;
    EntityId civicChoice = 0, civicSuccessor = 0;
    int civicAmount = 1, civicDays = 1, civicCase = 0;
    int claimSide = 10;
    char settlementName[49] = "New settlement";
    char civicDraft[513] = {};
    std::string civicSummary;
    std::vector<CivicRecord> civicRecords;
    float civicX=0, civicY=0;
    bool openCivic(uint16_t action, const ContextTarget& target);
    uint16_t civicReadRequest() const;
    void receiveCivic(const Incoming& message);
    bool invVisible = true;
    bool skillsVisible = false;
    bool chatFocus = false;
    bool requestChatFocus = false;
    bool unfocusChat = false;
    std::string* chatDraft = nullptr;
    const std::deque<ChatLine>* chatLines = nullptr;

    const std::vector<InvItem>* inventory = nullptr;
    EquipmentState equipment;
    BurdenState burden;
    float currentSpeedKms = 0;
    uint8_t selected = 255;
    uint8_t highlighted = 255;
    bool containerOpen = false;
    EntityId containerId = 0;
    EntityId inlineContainerId = 0;
    bool inlineContainerExpanded = false;
    EntityId activeWaterContainer = 0, activeWaterItem = 0;
    std::string containerTitle;
    const std::vector<InvItem>* containerItems = nullptr;
    Skills skills;
    PlayerCondition condition{};
    std::optional<VesselState> vessel;
    uint16_t vesselPlacementAction=0;
    EntityId vesselPlacementTarget=0;
    uint8_t locomotionMode=0;
    float visDamage = 0.f;
    float visStamina = 100.f;
    bool swimming = false;
    float diveDepth = 0.f;
    float visHunger = 0.f;
    float visThirst = 0.f;
    float visMalnutrition = 0.f;
    float visTemperature = 50.f;

    int queuedActions = 0, queueCapacity = 1;
    bool actionActive = false;
    std::string actionLabel;
    float actionDuration = 1.f;
    float actionElapsed = 0.f;

    bool menuOpen = false;
    bool openMenuPopup = false;
    int menuX = 0;
    int menuY = 0;
    const std::vector<ContextAction>* menuAll = nullptr;

    const char* hoverLabel = nullptr;
    ContextTarget hoverTarget{};
    float uiScale = 1.f;
    AudioSettings audioSettings;
    GraphicsSettings graphicsSettings;
    bool fsr2Supported = false;
    float fps = 0.f;
    double cpuUpdatesMs = 0, cpuExtractionMs = 0;

    void draw(const HudCallbacks& cb);

    static bool wantCaptureMouse();
    static bool wantCaptureKeyboard();

private:
    float renderScalePercent_ = 100.f;
    void applyStyle();
    void loadItemIcons();
    void drawCivic(const HudCallbacks& cb);
    void drawAnimal(const HudCallbacks& cb);
    void drawDeath(const HudCallbacks& cb);
    void drawLogin(const HudCallbacks& cb);
    void drawBar(const HudCallbacks& cb);
    void drawVitals();
    void drawSkills();
    void drawInventory(const HudCallbacks& cb);
    void clearInventorySelection();
    void drawContainer(const HudCallbacks& cb);
    void drawContainerItems(const HudCallbacks& cb,bool parentTable=false);
    bool drawItemIcon(ItemType type, float size);
    void drawChat(const HudCallbacks& cb);
    void drawAction();
    void drawContextMenu(const HudCallbacks& cb);
    void drawHover();
    void drawFps();
    ImTextureID itemIcon(ItemType t) const;

    float displayScale_ = 1.f;
    float fontRasterScale_ = 1.f;
    std::string iniPath_;
    ImTextureID itemIcons_[kItemTypeCount]{};
    graphics::Renderer* renderer_ = nullptr;
    bool detailedPerformance_ = false;
    // Presentation order only; server inventory indexes still own activation.
    std::vector<EntityId> inventoryOrder_;
    bool inventorySortReset_ = false;
    std::vector<EntityId> selectedItems_;
    EntityId selectionAnchor_ = 0;
    std::vector<EntityId> selectedContainerItems_;
    EntityId containerSelectionAnchor_ = 0, selectionContainer_ = 0, selectionSource_ = 0;
};

} // namespace yonder
