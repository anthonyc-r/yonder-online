#pragma once
#include "WorldView.h"
#include <SDL.h>

// Authored inspection fixtures: deliberately no gameplay or world editing.
class AssetPreview {
public:
    void load(yonder::WorldView &, yonder::graphics::Camera &, int scene = 0, int quarterTurns = -1);
    void reload(yonder::WorldView &, yonder::graphics::Camera &);
    bool inspect(yonder::graphics::Camera &, const std::string &name);
    void event(const SDL_Event &);
    void tick(yonder::WorldView &, yonder::graphics::Camera &, float);
    void draw(yonder::WorldView &, yonder::graphics::Camera &);
    void reviewOutfit(yonder::WorldView&,const std::string&);
    void reviewAnimation(yonder::WorldView&,const std::string&,float);
    void appendScene(yonder::graphics::Scene &) const;
private:
    friend struct AssetPreviewCheck;
    struct Exhibit { yonder::GroundItem item; std::string label; };
    std::vector<Exhibit> exhibits_;
    int scene_ = 0, selected_ = -1;
    int avatarClip_=0, outfit_=0;
    int animalView_=0;
    bool animalWalk_=false, animalRun_=false;
    float animalTime_=-1, animalClock_=0;
    int restAvatarCount_=0;
    int furnitureTurns_=0;
    std::map<yonder::EntityId,yonder::EntityId> restSupports_;
    std::map<yonder::EntityId,yonder::EntityId> focusGroups_;
    float avatarTime_=-1;
    uint64_t outfitRevision_=1;
    void dressAvatars(yonder::WorldView&);
    bool flying_ = false, looking_ = false, lamp_ = true, roofs_ = true;
    bool heldPreview_ = false, offHandPreview_ = false, burningPreview_ = true;
    bool refreshPanelCollapse_ = true;
    void updateHandPreview(yonder::WorldView &) const;
    bool crewPreview_=false,crewSpawned_=false;
    float sailSetting_=1;
    std::vector<yonder::graphics::Draw> roofDraws_;
    float roofPitch_ = 32, roofOverhang_ = .35f;
    int roofMaterial_ = 0;
    void rebuildRoofs();
    float hour_ = 12, speed_ = 6;
    uint8_t rain_ = 0;
    bool settleRain_ = false;
    char filter_[96]{};
    void focus(yonder::graphics::Camera &, const Exhibit &);
};
