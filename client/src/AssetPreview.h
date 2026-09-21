#pragma once
#include "WorldView.h"
#include <SDL.h>

// Authored inspection fixtures: deliberately no gameplay or world editing.
class AssetPreview {
public:
    void load(yonder::WorldView &, yonder::graphics::Camera &, int scene = 0);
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
    float avatarTime_=-1;
    uint64_t outfitRevision_=1;
    void dressAvatars(yonder::WorldView&);
    bool flying_ = false, looking_ = false, lamp_ = true, roofs_ = true;
    bool heldPreview_ = false, burningPreview_ = true;
    bool crewPreview_=false,crewSpawned_=false;
    float sailSetting_=1;
    std::vector<yonder::graphics::Draw> roofDraws_;
    float roofPitch_ = 32, roofOverhang_ = .35f;
    int roofMaterial_ = 0;
    void rebuildRoofs();
    float hour_ = 12, speed_ = 6;
    char filter_[96]{};
    void focus(yonder::graphics::Camera &, const Exhibit &);
};
