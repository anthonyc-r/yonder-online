#include "AssetPreview.h"
#include "ExpansionVisuals.h"
#include "GoldsmithingVisuals.h"
#include "ImportedModels.h"
#include "Paths.h"
#include "RoofGeometry.h"
#include "VesselDeckGeometry.h"
#include <imgui.h>
#include <algorithm>
#include <cmath>
#include <cctype>
#include <filesystem>
#include <stdexcept>

using namespace yonder;
namespace {
const char* avatarClips[]={"idle","walk","run","attack","swim_idle","swim","die","craft"};
}

void AssetPreview::load(WorldView &world, graphics::Camera &camera, int scene) {
    scene_ = scene;
    selected_ = -1;
    crewSpawned_=false;
    heldPreview_ = false; burningPreview_ = true;
    world.setHeldItem(ItemType(0),false);
    exhibits_.clear();
    roofDraws_.clear();
    ZoneSnapshot snapshot;
    snapshot.width = snapshot.height = 96;
    snapshot.waterHeight = scene==5 ? 0 : -100;
    world.applySnapshot(snapshot);
    for (int cy=0; cy<3; ++cy) for (int cx=0; cx<3; ++cx) {
        ChunkData chunk;
        chunk.x=cx; chunk.y=cy; chunk.tileW=chunk.tileH=32;
        chunk.corners.assign(33*33, {scene==5 ? -100 : 0, scene==0 ? Material::Rock : Material::Grass});
        world.applyChunk(chunk);
    }
    auto add = [&](int type, float x, float y, float height=0, bool part=false, float yaw=0, float reveal=1, float depth=1, float width=1) {
        GroundItem item;
        item.id=10000+exhibits_.size(); item.type=ItemType(type);
        item.tileX=uint16_t(x); item.tileY=uint16_t(y); item.ox=x-item.tileX; item.oy=y-item.tileY;
        if (scene==0) { item.mineCell=1; item.floorZ=-4; }
        if (part || height!=0) {
            RenderPart p; p.type=uint16_t(type); p.y=height; p.yaw=yaw; p.sy=reveal; p.sz=depth; p.sx=width;
            item.renderParts.push_back(p);
        }
        if (type==133 || (type>=136 && type<=138)) item.lightSeconds=3600;
        world.spawnItem(item);
        exhibits_.push_back({item, itemName(item.type)});
    };
    if(scene==12) {
        unsigned index=0;
        auto exhibit=[&](unsigned type,ItemMaterial metal,unsigned species) {
            add(type,24+(index%6)*2,24+(index/6)*2,0,true);
            auto& e=exhibits_.back();auto& i=e.item;i.material=metal;
            auto color=luxuryType(type)?luxuryColor(metal):type<=327?gemColor(species):glm::vec4(1);
            auto& body=i.renderParts[0];body.r=color.r;body.g=color.g;body.b=color.b;
            if(luxuryType(type))for(unsigned n=0;n<(type==333||type==337?5:type==334||type==335?3:1);++n) {
                const auto socket=goldSocket(type,n);GemDetail g;g.microkilograms=uint32_t(20*std::pow(5.0,n));
                const auto c=gemColor(1+(n+species)%6);RenderPart p;p.type=327;p.x=socket.position.x;p.z=-socket.position.z;
                p.sx=p.sy=p.sz=gemScale(g)*socket.size;p.y=socket.position.y-.007f*p.sy;p.yaw=-socket.yaw;p.r=c.r;p.g=c.g;p.b=c.b;i.renderParts.push_back(p);
            }
            e.label=(luxuryType(type)?(metal==ItemMaterial::Gold?"gold ":"silver "):type<=327?std::to_string(species)+" ":"")+std::string(itemName(i.type));
            world.spawnItem(i);++index;
        };
        for(unsigned t=330;t<=337;++t)for(auto metal:{ItemMaterial::Gold,ItemMaterial::Silver})exhibit(t,metal,0);
        for(unsigned t:{326u,327u})for(unsigned species=1;species<=6;++species)exhibit(t,ItemMaterial::None,species);
        exhibit(328,ItemMaterial::Iron,0);exhibit(329,ItemMaterial::Iron,0);
        camera.position={112,10,-82};camera.yaw=0;camera.pitch=-.4f;
    } else if(scene==9 || scene==10 || scene==11) {
        if(scene==11)outfit_=7;
        if(scene==9) {
        add(304,25,25,0,true,0);
        add(304,26,25,0,true,-.3f);
        add(117,25,23);add(131,26,24);add(299,24,24);
        }
        camera.position={100,1.55,-97.5};camera.yaw=0;camera.pitch=-.05f;
        if(scene==10) {camera.position={98.8,10,-112};camera.yaw=3.14159265f;camera.pitch=-.35f;}
        if(scene==11) {camera.position={100,1.02,-99.5};camera.yaw=3.14159265f;camera.pitch=0;}
        for(int n=0;n<(scene==10?50:1);++n) {
            PlayerState player;player.id=900000+n;player.name="Outfit "+std::to_string(n+1);
            player.x=25+(scene==10?(n%10-5)*.6f:0);player.y=scene==10?23-(n/10)*.6f:24.375f;player.z=0;
            world.addPlayer(player,scene==9);

        }
        dressAvatars(world);
        world.reviewAvatar(avatarClips[avatarClip_],avatarTime_);
    } else if (scene==8) {
        // A complete garden built from the same separate container/plant parts
        // and four-metre edge models used by server-authored gardens.
        auto planted=[&](int container,int flower,float x,float y,float height,float scale,glm::vec3 colour) {
            add(container,x,y);
            auto& item=exhibits_.back().item;
            if(container!=240) { RenderPart base;base.type=uint16_t(container);item.renderParts.push_back(base); }
            for(int i=0;i<(container==240?5:1);++i) {
                RenderPart part;part.type=uint16_t(flower);part.y=height;
                if(container==240 && i) { part.x=(i%2?.7f:-.7f);part.z=(i>2?.7f:-.7f); }
                part.sx=part.sy=part.sz=scale;part.r=colour.r;part.g=colour.g;part.b=colour.b;
                item.renderParts.push_back(part);
            }
            world.spawnItem(item);
        };
        for(int y=23;y<32;++y) for(int x=43;x<45;++x) add(93,x+.5f,y+.5f);
        for(int x=40;x<48;++x) {
            add(212,x+.5f,32,0,true);
            if(x!=43 && x!=44) add(213,x+.5f,23,0,true);
        }
        for(int y=23;y<32;++y) { add(214,40,y+.5f,0,true,1.5707963f);add(212,48,y+.5f,0,true,1.5707963f); }
        add(224,44,23);add(219,44,27.5f);add(225,46.5f,30.5f);add(226,41,30.5f);add(227,41,29.5f);
        add(220,47,31);add(221,40.8f,28.5f);add(222,46.5f,28.5f);add(223,47,26);
        for(int i=0;i<4;++i) add(215+i,41.f+i*2,31);
        for(int i=0;i<8;++i) planted(240,198+i,41.5f+(i%2)*5,24.5f+(i/2)*1.1f,.05f,.85f,{i%2?1.f:.4f,.65f,i%2?.45f:1.f});
        for(int i=0;i<4;++i) planted(208+i,204+i,42.f+i*1.2f,29,std::array<float,4>{.45f,.8f,.7f,.4f}[i],.9f,{1,.6,.75});
        planted(135,232,42,24,.36f,.8f,{1,1,1});
        planted(135,233,45.5f,24,.36f,.8f,{1,1,1});
        add(228,41.4f,30.5f,.9f,true);add(229,41,30.5f,.9f,true);
        add(230,45.5f,30.5f);add(231,46.5f,30.5f,.55f,true);
        camera.position={176,12,-76};camera.yaw=0;camera.pitch=-.36f;
    } else if (scene==5) {
        for(int n=0;n<10;++n) add(187+n,20.f+(n%5)*12.f,24.f+(n/5)*15.f,0,true);
        camera.position={150,25,-30};camera.yaw=0;camera.pitch=-.5f;
    } else if (scene==0) {
        // Each closed right-hand face displays an authoritative mineral type.
        const int minerals[]={23,139,140,141,142,143,28};
        for (int y=20;y<30;++y) for(int x=24;x<26;++x) {
            GroundItem m; m.id=500000+y*64+x; m.type=ItemType(145); m.tileX=x; m.tileY=y;
            m.mine.present=true; m.mine.status=1; m.mine.floor=-4;
            m.mine.openFaces=(y<29?1:0)|(x<25?2:0)|(y>20?4:0)|(x>24?8:0);
            m.mine.supported=y%3==0;
            if(x==25 && y>=21 && y<=27) {
                m.mine.faceMinerals[1]=uint8_t(minerals[y-21]);
                exhibits_.push_back({m,std::string(itemName(ItemType(minerals[y-21])))+" in rock"});
            }
            world.spawnItem(m);
        }

        int n=0;
        for(int type: {21,27,43,44,46,64,130,131,136,137}) {
            add(type,24.35f+(n%2)*1.3f,26.f+(n/2)*.65f); ++n;
        }
        for(int y=21;y<30;y+=3) add(133,25.8f,float(y));
        camera.position={100,-2.4,-82}; camera.yaw=0; camera.pitch=-.12f;
    } else if(scene==1) {
        // Complete houses with a generated roof over the entire footprint.
        rebuildRoofs();
        for(int house=0;house<2;++house) {
            const float x=24.f+house*4;
            const int wall=house==0?77:78, window=house==0?79:80;
            for(int dy=0;dy<2;++dy) for(int dx=0;dx<2;++dx) {
                add(93,x+dx+.5f,25.5f+dy);

            }
            // Eight perimeter panels; the door model includes its surrounding frame.
            add(83,x+.5f,25,0,true);
            add(window,x+1.5f,25,0,true);
            for(int dx=0;dx<2;++dx) add(wall,x+.5f+dx,27,0,true);
            for(int dy=0;dy<2;++dy) {
                add(dy==0?window:wall,x,25.5f+dy,0,true,1.5707963f);
                add(dy==0?wall:window,x+2,25.5f+dy,0,true,1.5707963f);
            }
            for(int type=123;type<=135;++type)
                add(type,x+.3f+(type-123)%4*.43f,25.5f+(type-123)/4*.38f);
        }
        for(int i=0;i<12;++i) { WorldTree t; t.id=800000+i; t.tileX=20+i; t.tileY=30+i%3; world.spawnTree(t); }
        // Imported modular panels use the same scale values as server roofs.
        // Keep the complete houses' procedural preview roofs separate.
        for(int material=0;material<2;++material) {
            const float x=34.f+material*4;
            for(int panel=0;panel<2;++panel) {
                add(material?78:77,x+.5f+panel,25,0,true);
                add(material?87:86,x+.5f+panel,25.5f,2.8f,true,0,.05f,25.f);
            }
        }
        camera.position={119,8,-88}; camera.yaw=-.35f; camera.pitch=-.4f;
    } else if(scene==4) {
        // One connected run and a right-angle return for every construction
        // boundary type. Place them on real tile edges, at full reveal.
        const int boundaries[]={73,74,75,76,77,78,79,80,81,82,83,84,85,89};
        for(int n=0;n<14;++n) {
            const int type=boundaries[n];
            const float x=20.f+(n%3)*6, y=22.f+(n/3)*4;
            for(int panel=0;panel<3;++panel) {
                add(type,x+.5f+panel,y,0,true);
                if(panel!=1) exhibits_.back().label.clear();
            }
            add(type,x+3,y+.5f,0,true,1.5707963f);
            // Preserve the edge orientation for stationary doorway frames.
            exhibits_.back().item.renderParts[0].targetEdge=1;
            world.spawnItem(exhibits_.back().item);
            exhibits_.back().label.clear();
        }
        // The original wooden wall uses a separate legacy mesh and placement path.
        for(int panel=0;panel<3;++panel) {
            Wall wall; wall.x=32+panel; wall.y=38; world.addWall(wall);
        }
        GroundItem legacy; legacy.type=ItemType::WoodenWall; legacy.tileX=33; legacy.tileY=38;
        legacy.oy=0;
        exhibits_.push_back({legacy,"wooden wall (legacy)"});
        camera.position={114,18,-74}; camera.yaw=0; camera.pitch=-.48f;
    } else if(scene==6) {
        for (int n=0;n<36;++n) add(198+n,22.5f+(n%6)*2,22.5f+(n/6)*2);
        for (int species=0;species<3;++species) {
            const float x=22.f+species*5, y=36;
            for(int panel=0;panel<3;++panel) add(212+species,x+.5f+panel,y,0,true);
            add(212+species,x+3,y+.5f,0,true,1.5707963f);
        }
        for(int n=0;n<10;++n) {
            GroundItem plant; plant.id=700000+n;plant.type=ItemType(135);
            plant.tileX=23+n;plant.tileY=35;plant.ox=plant.oy=.5;
            RenderPart pot;pot.type=135;plant.renderParts.push_back(pot);
            RenderPart flower;flower.type=n==0?232:n==9?233:198+n;flower.y=.36f;
            flower.sx=flower.sy=flower.sz=.8f+.04f*n;
            flower.r=n%2?.4f:1;flower.g=.5;flower.b=n%2?1:.4f;
            plant.renderParts.push_back(flower);world.spawnItem(plant);
        }
        camera.position={112,13,-79};camera.yaw=0;camera.pitch=-.55f;
    } else if(scene==3 || scene==7) {
        const int crops[]={97,100,103,106,109,112,115,118};
        const float growth[]={.15f,.4f,.7f,1.f};
        const char *stages[]={"seedling","young","growing","mature"};
        for(int row=0;row<8;++row) for(int stage=0;stage<4;++stage) {
            const float x=22.5f+stage*2.5f, y=22.5f+row*2.f;
            add(94,x,y);
            exhibits_.back().label.clear();
            for(int py=0;py<3;++py) for(int px=0;px<3;++px) {
                add(scene==7 ? 198+row : crops[row],x+(px-1)*.28f,y+(py-1)*.28f,0,true,0,growth[stage],growth[stage],growth[stage]);
                // One catalogue entry per patch, focused on its centre plant.
                exhibits_.back().label=px==1 && py==1
                    ? std::string(itemName(ItemType(crops[row])))+" / "+stages[stage] : "";
            }
        }
        camera.position={112,13,-79}; camera.yaw=0; camera.pitch=-.55f;
    } else {
        int n=0;
        for(int type=0;type<kItemTypeCount;++type) {
            if(type==91||type==145) continue;
            add(type,20.5f+(n%12)*2,22.5f+(n/12)*2); ++n;
        }
        camera.position={100,12,-78}; camera.yaw=0; camera.pitch=-.5f;
    }
}
void AssetPreview::rebuildRoofs() {
    roofDraws_.clear();
    for(int house=0;house<2;++house) {
        graphics::Draw draw;
        auto material=roofMaterial_==0 ? (house==0?RoofMaterial::Cedar:RoofMaterial::Slate) : RoofMaterial(roofMaterial_-1);
        draw.mesh=pitchedRoof(8,8,roofPitch_,roofOverhang_,material);
        draw.position={double(25+house*4)*4,2.8,-104};
        roofDraws_.push_back(std::move(draw));
    }
}
void AssetPreview::appendScene(graphics::Scene &scene) const {
    // Focused catalogue inspection must not upload every unrelated model first.
    // The full catalogue can exceed the renderer's bounded residency budget.
    if((scene_==2 || scene_==5 || scene_==12) && selected_>=0 && size_t(selected_)<exhibits_.size()) {
        const auto selected=exhibits_[selected_].item.id;
        scene.draws.erase(std::remove_if(scene.draws.begin(),scene.draws.end(),[&](const auto& draw) {
            return draw.object>=10000 && draw.object<10000+exhibits_.size() && draw.object!=selected;
        }),scene.draws.end());
    }
    if(scene_==1 && roofs_) scene.draws.insert(scene.draws.end(),roofDraws_.begin(),roofDraws_.end());
    // The equipment camera occupies the reflected avatar's head. A carried
    // inspection lamp there lights garments from inside and obscures fit issues.
    if((scene_==9 || scene_==10 || scene_==11) && lamp_)
        scene.lights.push_back({{102,2.5,-99.5},{1.8f,1.7f,1.6f},8});
}
void AssetPreview::reload(WorldView &world, graphics::Camera &camera) {
    const auto saved=camera;
    const int selection=selected_;
    world.shutdown();
    world.init();
    load(world,camera,scene_);
    camera=saved;
    selected_=selection;
}
bool AssetPreview::inspect(graphics::Camera &camera, const std::string &requested) {
    std::string name=requested;
    if(name.rfind("crew:",0)==0) {crewPreview_=true;name.erase(0,5);}
    if(name.rfind("furled:",0)==0) {sailSetting_=0;name.erase(0,7);}
    if(name.rfind("held:",0)==0) { heldPreview_=true; name.erase(0,5); }
    if(name.rfind("unlit:",0)==0) { burningPreview_=false; name.erase(0,6); }
    for(size_t i=0;i<exhibits_.size();++i) if(exhibits_[i].label==name) {
        selected_=int(i); focus(camera,exhibits_[i]); return true;
    }
    for(size_t i=0;i<exhibits_.size();++i) if(exhibits_[i].label.find(name)!=std::string::npos) {
        selected_=int(i); focus(camera,exhibits_[i]); return true;
    }
    return false;
}
void AssetPreview::event(const SDL_Event &e) {
    if(e.type==SDL_KEYDOWN && !e.key.repeat) {
        if(e.key.keysym.sym==SDLK_ESCAPE) {
            flying_=looking_=false;
            SDL_SetRelativeMouseMode(SDL_FALSE);
        } else if(e.key.keysym.sym==SDLK_f && !ImGui::GetIO().WantTextInput) {
            flying_=!flying_;
            SDL_SetRelativeMouseMode(flying_ || looking_ ? SDL_TRUE : SDL_FALSE);
        }
    }
    if(e.type==SDL_MOUSEBUTTONDOWN && e.button.button==SDL_BUTTON_RIGHT && !ImGui::GetIO().WantCaptureMouse) {
        looking_=true;
        SDL_SetRelativeMouseMode(SDL_TRUE);
    }
    if(e.type==SDL_MOUSEBUTTONUP && e.button.button==SDL_BUTTON_RIGHT) {
        looking_=false;
        SDL_SetRelativeMouseMode(flying_ ? SDL_TRUE : SDL_FALSE);
    }
    if(e.type==SDL_WINDOWEVENT && e.window.event==SDL_WINDOWEVENT_FOCUS_LOST) {
        flying_=looking_=false;
        SDL_SetRelativeMouseMode(SDL_FALSE);
    }
}
void AssetPreview::tick(WorldView &world, graphics::Camera &camera, float dt) {
    if(selected_>=0) {
        auto &item=exhibits_[selected_].item;
        world.setHeldItem(item.type,heldPreview_);
        if(!burningPreview_ && item.lightSeconds) {
            item.lightSeconds=0; world.spawnItem(item);
        }
        if(scene_==5 && uint16_t(item.type)>=187 && uint16_t(item.type)<=191) {
            VesselState v;v.id=item.id;v.type=uint16_t(item.type);v.flags=4;v.throttle=sailSetting_;
            v.x=(item.tileX+item.ox)*4;v.y=(item.tileY+item.oy)*4;
            if(crewPreview_ && v.type==191) {
                for(int n=0;n<24;++n) {
                    VesselPassenger a;a.id=20000+n;a.x=-1.8f+(n%4)*1.2f;a.y=-5.f+(n/4)*1.7f;
                    a.z=authoredVesselDeck(v.type,a.x,a.y).value_or(2.2f);v.passengers.push_back(a);
                    if(!crewSpawned_) {PlayerState p;p.id=a.id;p.x=(v.x+a.x)/4;p.y=(v.y+a.y)/4;p.z=a.z;p.name="Crew";world.addPlayer(p,false);}
                }
                crewSpawned_=true;
            }
            world.vesselState(v);world.tickVessels(dt);
        }
    }
    if(flying_ || looking_) {
        int dx=0,dy=0;
        SDL_GetRelativeMouseState(&dx,&dy);
        camera.yaw+=dx*.004f;
        camera.pitch=std::clamp(camera.pitch-dy*.004f,-1.5f,1.5f);
        const auto *keys=SDL_GetKeyboardState(nullptr);
        const double step=speed_*dt*((keys[SDL_SCANCODE_LSHIFT] || keys[SDL_SCANCODE_RSHIFT])?3:1);
        const double forward=keys[SDL_SCANCODE_W]-keys[SDL_SCANCODE_S];
        const double side=keys[SDL_SCANCODE_D]-keys[SDL_SCANCODE_A];
        const double up=keys[SDL_SCANCODE_E]-keys[SDL_SCANCODE_Q];
        glm::dvec3 direction(
            std::sin(camera.yaw)*std::cos(camera.pitch)*forward+std::cos(camera.yaw)*side,
            std::sin(camera.pitch)*forward+up,
            -std::cos(camera.yaw)*std::cos(camera.pitch)*forward+std::sin(camera.yaw)*side);
        const double length=glm::length(direction);
        if(length>1) direction/=length;
        camera.position+=step*direction;
    }
    Climate climate; climate.timeOfDayMs=uint32_t(hour_/24*climate.dayLengthMs);
    world.applyClimate(climate);
    world.updateLighting(float(camera.position.x/4),float(-camera.position.z/4),float(camera.position.y-1.52),lamp_ && scene_!=9 && scene_!=10 && scene_!=11?600:0,dt);
    world.tick(dt);
    if(scene_==11 && !flying_ && !looking_)world.frameReviewAvatar(camera,900000);
}
void AssetPreview::focus(graphics::Camera &camera,const Exhibit &exhibit) {
    const auto &i=exhibit.item;
    if(i.mine.present) {
        camera.position={(i.tileX+.25)*4,i.mine.floor+1.5,-(i.tileY+.5)*4};
        camera.yaw=1.5707963f; camera.pitch=0;
        return;
    }
    const auto size=expansionVisual(uint16_t(i.type));
    glm::vec3 extent(size.x,size.y,size.z);
    for(const auto &def:kImportedModels) if(def.type==uint16_t(i.type)) {
        try {
            const auto mesh=graphics::readYms(assetDir()+"/model_"+def.key+".yms");
            extent=mesh->maximum-mesh->minimum;
        } catch(const std::exception &) { /* Keep fallback inspection usable. */ }
        break;
    }
    float height=scene_==0?-4.f:0.f;
    if(!i.renderParts.empty()) {
        const auto &part=i.renderParts.front(); height+=part.y;
        if(uint16_t(i.type)!=86 && uint16_t(i.type)!=87) extent*=glm::vec3(part.sx,part.sy,part.sz);
    }
    const double distance=i.type==ItemType::WoodenWall ? 6.8 : std::max(.24f,std::max({extent.x,extent.y,extent.z})*1.7f);
    camera.position={(i.tileX+i.ox)*4+distance*.4, height+extent.y*.5+distance*.3,-(i.tileY+i.oy)*4+distance};
    camera.yaw=-std::atan(.4f); camera.pitch=-std::atan(.3f/std::sqrt(1.16f));
    if(scene_==12 && uint16_t(i.type)!=335) {
        camera.position.z=-(i.tileY+i.oy)*4-distance;
        camera.yaw=-3.14159265f+std::atan(.4f);
    }
}
void AssetPreview::reviewOutfit(WorldView& world,const std::string& outfit) {
    const char* names[]={"mixed","clothing","padded","leather","chainmail","plate","trial-paired","fitted","fitted-linen","base","goldsmith","goldsmith-armored"};
    auto found=std::find(std::begin(names),std::end(names),outfit);
    if(found==std::end(names) || (scene_!=9 && scene_!=10 && scene_!=11))throw std::runtime_error("Invalid equipment preview outfit");
    outfit_=int(found-std::begin(names));dressAvatars(world);
}
void AssetPreview::reviewAnimation(WorldView& world,const std::string& clip,float time) {
    auto found=std::find(std::begin(avatarClips),std::end(avatarClips),clip);
    if(found==std::end(avatarClips) || !std::isfinite(time) || time < -1 || (scene_!=9 && scene_!=10 && scene_!=11))
        throw std::runtime_error("Avatar review requires an equipment scene, a canonical clip and time >= -1");
    avatarClip_=int(found-std::begin(avatarClips));avatarTime_=time;world.reviewAvatar(clip,time);
}
void AssetPreview::dressAvatars(WorldView& world) {
    if(scene_==9 && !exhibits_.empty()) {
        auto& mirror=exhibits_[0].item;mirror.type=ItemType(outfit_>=10?335:304);
        mirror.renderParts.resize(1);auto& body=mirror.renderParts[0];body.type=uint16_t(mirror.type);
        const auto color=outfit_>=10?luxuryColor(ItemMaterial::Gold):glm::vec4(1);
        body.r=color.r;body.g=color.g;body.b=color.b;
        if(outfit_>=10)for(unsigned n=0;n<3;++n) {
            RenderPart gem;gem.type=327;const auto socket=goldSocket(335,n);const auto anchor=socket.position;gem.x=anchor.x;gem.sx=gem.sy=gem.sz=socket.size*.7f;gem.y=anchor.y-.007f*gem.sy;gem.z=-anchor.z;gem.yaw=-socket.yaw;
            const auto color=gemColor(2+n);gem.r=color.r;gem.g=color.g;gem.b=color.b;mirror.renderParts.push_back(gem);
        }
        world.spawnItem(mirror);
    }
    ++outfitRevision_;
    for(int n=0;n<(scene_==10?50:1);++n) {
        EquipmentState equipment;equipment.actor=900000+n;equipment.life=1;equipment.revision=outfitRevision_;
        for(int part=0;part<10;++part) {
            if(outfit_==9)continue;
            int type=outfit_>=10?(outfit_==11?(scene_==10?242+(n%5)*10:282):242)+part:242+(outfit_?outfit_-1:n%5)*10+part;
            if(outfit_==7 || outfit_==8) {
                type=part==1?(outfit_==7?253:243):part==4?276:part==5?277:-1;
                if(type<0)continue;
            } else if(outfit_==6) {
                type=part==1?243:part==2?264:part==3?265:part==4?276:part==5?277:part==8?290:part==9?291:-1;
                if(type<0)continue;
            } else if(outfit_==0 && scene_!=10) {
                type=242+((part*3+part/2)%5)*10+part;
            }
            auto& item=equipment.worn[part];item.id=1000000+n*10+part;item.type=ItemType(type);item.quality=100;
        }
        if(outfit_>=10) {
            const unsigned types[]={331,332,332,330,330,333,334,334};
            const unsigned counts[]={3,4,4,5,5,1,1,1};
            for(unsigned z=0;z<8;++z)for(unsigned j=0;j<counts[z];++j) {
                InvItem i;i.id=2000000+n*100+z*10+j;i.type=ItemType(types[z]);i.material=(j+n)%2?ItemMaterial::Silver:ItemMaterial::Gold;i.quality=80;
                for(unsigned socket=0;socket<(z==5?5:z>=6?3:1);++socket) {
                    GemDetail g;g.socket=socket;g.species=1+(z+j+socket)%6;g.microkilograms=200*(1+j);g.naturalQuality=90;g.cutQuality=80;g.settingQuality=75;i.gems.push_back(g);
                }
                equipment.accessories.emplace_back(z,i);
            }
        }
        world.setEquipment(equipment);
    }
}
void AssetPreview::draw(WorldView &world,graphics::Camera &camera) {
    ImGui::SetNextWindowBgAlpha(.94f);
    ImGui::SetNextWindowPos({12,12},ImGuiCond_FirstUseEver);
    ImGui::SetNextWindowSize({340,650},ImGuiCond_FirstUseEver);
    ImGui::Begin("Asset preview");
    ImGui::TextUnformatted("YONDER / MODEL INSPECTION");
    int scene=scene_;
    if(ImGui::Combo("Scene",&scene,"Mine & ores\0Building field\0Dropped item catalogue\0Farming stages\0Boundaries & fences\0Vessels\0Gardening\0Garden density\0Complete garden\0Equipment mirrors\0Equipment density\0Fitted equipment close-up\0Goldsmithing variants\0")) load(world,camera,scene);
    if(ImGui::Button(flying_ ? "Release camera (Esc)" : "Free flight (F)")) {
        flying_=!flying_;
        SDL_SetRelativeMouseMode(flying_ || looking_ ? SDL_TRUE : SDL_FALSE);
    }
    ImGui::TextWrapped("F toggles free flight; Esc releases the mouse. WASD flies in the look direction, Q/E down/up, Shift faster. You can also hold right mouse to fly.");
    ImGui::SliderFloat("Fly speed",&speed_,.5f,20,"%.1f m/s");
    ImGui::SliderFloat("Time of day",&hour_,0,23.99f,"%.1f h");
    ImGui::Checkbox("Inspection lamp",&lamp_);
    if(scene_==5) ImGui::SliderFloat("Sail setting",&sailSetting_,0,1);
    if(scene_==9 || scene_==10 || scene_==11) {
        if(ImGui::Combo("Outfit",&outfit_,"Mixed equipment / families\0Clothing\0Padded cloth\0Leather\0Chainmail\0Plate\0Paired trial limbs\0Fitted padded torso and gloves\0Fitted linen torso and gloves\0Base avatar\0Goldsmith jewelry\0Armored goldsmith\0"))dressAvatars(world);
        bool changed=ImGui::Combo("Animation",&avatarClip_,"Idle\0Walk\0Run\0Attack\0Swim idle\0Swim\0Die\0Craft\0");
        changed|=ImGui::InputFloat("Pose seconds (-1 live)",&avatarTime_,.1f);
        if(changed) {avatarTime_=std::max(-1.f,avatarTime_);world.reviewAvatar(avatarClips[avatarClip_],avatarTime_);}
    }
    if(scene_==0) {
        if(ImGui::Button("Tunnel overview")) {
            camera.position={100,-2.4,-82}; camera.yaw=0; camera.pitch=-.12f;
        }
        ImGui::TextWrapped("Select an ore for a wall close-up; Tunnel overview returns inside the passage. Free flight can pass through rock.");
    }
    if(scene_==1) {
        if(ImGui::Button("Boundary and fence examples")) load(world,camera,4);
        ImGui::Checkbox("Show roofs",&roofs_);
        bool changed=ImGui::SliderFloat("Roof pitch",&roofPitch_,15,55,"%.0f degrees");
        changed|=ImGui::SliderFloat("Overhang",&roofOverhang_,0,.8f,"%.2f m");
        changed|=ImGui::Combo("Roof finish",&roofMaterial_,"House materials\0Cedar\0Slate\0Clay\0");
        if(changed) rebuildRoofs();
    }
    if(ImGui::Button("Reset view")) load(world,camera,scene_);
    ImGui::SameLine();
    ImGui::BeginDisabled(!world.assetsReady());
    if(ImGui::Button("Reload assets")) {
        reload(world,camera);
    }
    ImGui::EndDisabled();
    ImGui::TextUnformatted(world.assetsReady()?"Assets loaded":"Loading models...");
    ImGui::TextWrapped("Replace runtime .yms models/textures on disk, then reload. Source GLB models must first use the existing importer.");
    if(ImGui::Button("Open asset folder")) SDL_OpenURL(("file://"+assetDir()).c_str());
    ImGui::TextWrapped("%s",assetDir().c_str());
    if(scene_==1) ImGui::TextWrapped("Complete timber and stone houses. Hide roofs to inspect the furnishings, or fly through the door. Procedural pitched roofs have staggered shingles, ridge caps and closed gables.");
    if(scene_==4) ImGui::TextWrapped("All fence, wall, window, doorway, door and gate types, plus boundary frames and the legacy wooden wall. Each has a connected run; modern panels also have a corner return. Select a type below for a close-up.");
    if(scene_==3) ImGui::TextWrapped("Rows: wheat, barley, flax, hemp, carrot, onion, potato, flower. Columns: seedling, young, growing, mature. Growth uses the game\'s model scaling.");
    ImGui::Separator();
    ImGui::InputText("Search",filter_,sizeof(filter_));
    ImGui::TextUnformatted("Select an asset to inspect it in place.");
    ImGui::BeginChild("exhibits",{0,170},true);
    for(size_t n=0;n<exhibits_.size();++n) {
        auto label=exhibits_[n].label;
        if(label.empty()) continue;
        std::string query=filter_;
        auto lower=[](unsigned char c){return char(std::tolower(c));};
        std::transform(label.begin(),label.end(),label.begin(),lower);
        std::transform(query.begin(),query.end(),query.begin(),lower);
        if(label.find(query)==std::string::npos) continue;
        ImGui::PushID(int(n));
        if(ImGui::Selectable(exhibits_[n].label.c_str(),selected_==int(n))) { selected_=int(n); focus(camera,exhibits_[n]); }
        ImGui::PopID();
    }
    ImGui::EndChild();
    if(selected_>=0) {
        const auto &e=exhibits_[selected_];
        if(ImGui::Checkbox("Inspect as held item",&heldPreview_))
            world.setHeldItem(e.item.type,heldPreview_);
        if((uint16_t(e.item.type)==133 || (uint16_t(e.item.type)>=136 && uint16_t(e.item.type)<=138)) &&
           ImGui::Checkbox("Station fire",&burningPreview_)) {
            auto &item=exhibits_[selected_].item;
            item.lightSeconds=burningPreview_?3600:0; world.spawnItem(item);
        }
        ImGui::Text("%s / type %u",e.label.c_str(),unsigned(e.item.type));
        bool imported=false;
        for(const auto &def:kImportedModels) if(def.type==uint16_t(e.item.type)) {
            const auto path=assetDir()+"/model_"+def.key+".yms";
            ImGui::TextWrapped("%s",path.c_str());
            ImGui::TextUnformatted(std::filesystem::exists(path)?"Runtime model present":"Missing runtime model (fallback)");
            imported=true;
        }
        if(!imported) ImGui::TextWrapped("Built-in, procedural or shared model. See ItemMeshes / WorldView mapping.");
    }
    ImGui::End();
}
