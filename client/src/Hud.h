#pragma once

#include "Protocol.h"

#include "render/Renderer.h"
#include <imgui.h>
#include <cstdint>
#include <deque>
#include <functional>
#include <string>
#include <vector>

namespace yonder {

enum class ChatKind { System, Say, Fail };

struct ChatLine {
    ChatKind kind = ChatKind::System;
    std::string text;
};

struct HudCallbacks {
    std::function<void(bool)> vesselPlacement;
    std::function<void(uint8_t,EntityId,uint64_t,const std::string&)> civicCommand;
    std::function<void(uint8_t,EntityId,EntityId,const std::string&)> documentCommand;
    std::function<void(uint8_t,EntityId,uint32_t,EntityId,uint32_t)> tradeCommand;
    std::function<void()> tryConnect;
    std::function<void()> respawn;
    std::function<void()> sendChat;
    std::function<void(uint8_t slot)> selectSlot;
    std::function<void(EntityId itemId)> queryInvContext;
    std::function<void(EntityId itemId)> openInvContainer;
    std::function<void(uint8_t op, EntityId container, EntityId item)> containerCommand;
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
    void shutdown();
    void applyScale(float uiScale, float displayScale = 1.f, float fontRasterScale = 1.f);
    void setIniPath(const std::string& path);
    void rescaleLayout(float previousScale, float displayScale);

    bool tradeVisible=false;
    TradeState trade;
    void drawTrade(const HudCallbacks& cb);
    bool documentVisible=false;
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
    bool deathVisible = false;
    bool respawnPending = false;
    bool loginVisible = false;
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
    bool foundingSettlement = false;
    bool settlementPending = false;
    EntityId settlementWrit = 0;
    EntityId managedSettlement = 0;
    int claimSide = 10;
    char settlementName[49] = "New settlement";
    std::string civicSummary;
    std::string civicPreviewTab; // Offline fixture selection; empty during live play.
    std::vector<CivicRecord> civicRecords;
    float civicX=0, civicY=0;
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
    float fps = 0.f;
    double cpuUpdatesMs = 0, cpuExtractionMs = 0;

    void draw(const HudCallbacks& cb);

    static bool wantCaptureMouse();
    static bool wantCaptureKeyboard();

private:
    void applyStyle();
    void loadItemIcons();
    void drawCivic(const HudCallbacks& cb);
    void drawAnimal(const HudCallbacks& cb);
    void drawDeath(const HudCallbacks& cb);
    void drawLogin(const HudCallbacks& cb);
    void drawBar();
    void drawVitals();
    void drawSkills();
    void drawInventory(const HudCallbacks& cb);
    void drawContainer(const HudCallbacks& cb);
    void drawContainerItems(const HudCallbacks& cb);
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
};

} // namespace yonder
