#include "AssetPreview.h"
#include "AvatarCapture.h"
#include "MiningGeometry.h"
#include "RoofGeometry.h"
#include "ItemMeshes.h"
#include <iostream>
#include <set>
#include <stdexcept>
#include <thread>
#include <cstdlib>

struct AssetPreviewCheck {
    static void require(bool ok,const char *message) { if(!ok) throw std::runtime_error(message); }
    static glm::dvec3 quarterTurn(glm::dvec3 p,int turns) {
        switch(turns) {case 1:return {-p.z,p.y,p.x};case 2:return {-p.x,p.y,-p.z};case 3:return {p.z,p.y,-p.x};default:return p;}
    }
    static glm::dvec3 itemPosition(const yonder::GroundItem& item) {
        return {4.*(item.tileX+item.ox),0,-4.*(item.tileY+item.oy)};
    }
    static glm::dvec3 skinnedPoint(const yonder::graphics::Draw& draw,const yonder::graphics::Vertex& vertex) {
        glm::vec4 point(0);
        for(int j=0;j<4;++j)if(vertex.weights[j]>0)point+=(*draw.pose)[vertex.joints[j]]*glm::vec4(vertex.position,1)*vertex.weights[j];
        return draw.position+glm::dvec3(draw.rotation*glm::vec3(point));
    }
    static void piles(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        using namespace yonder;
        preview.load(world,camera,26);
        require(preview.exhibits_.size()==19,"Pile review must show three, four and twelve loose items");
        while(!world.assetsReady()) {world.tick(.016f);std::this_thread::yield();}
        preview.tick(world,camera,.1f);
        auto itemDraws=[&]() {
            auto scene=world.extract(camera);preview.appendScene(scene);
            std::vector<graphics::Draw> out;
            for(const auto& draw:scene.draws)if(draw.object>=10000 && draw.object<10019)out.push_back(draw);
            return out;
        };
        const auto overview=itemDraws();
        require(overview.size()==5,"Pile review did not retain three loose draws and two piles");
        std::shared_ptr<const graphics::Mesh> pileMesh;
        for(const auto& draw:overview)if(draw.object==10003 || draw.object==10007) {
            require(!pileMesh || draw.mesh==pileMesh,"Pile review allocated separate meshes for each tile");
            pileMesh=draw.mesh;
        }
        require(bool(pileMesh),"Pile review lost its shared mesh");
        for(const char* name:{"Three loose items","Pile of items","Twelve items"})
            for(const char* view:{"quarter:","side:","front:","back:"}) {
                require(preview.inspect(camera,std::string(view)+name),"Pile review cannot focus a tile or view");
                const auto draws=itemDraws();
                require(draws.size()==(std::string(name)=="Three loose items"?3u:1u),
                    "Focused pile review retained another tile or hid a loose item");
                for(const auto& draw:draws)for(const auto& vertex:draw.mesh->vertices) {
                    const auto relative=glm::vec3(draw.position-camera.position)+draw.rotation*(vertex.position*draw.scale);
                    const auto clip=camera.viewProjection()*glm::vec4(relative,1);
                    require(clip.w>0 && std::abs(clip.x)<clip.w && std::abs(clip.y)<clip.w,
                        "Pile inspection cropped its tile contents");
                }
            }
        require(preview.inspect(camera,"held:Pile of items") && !preview.heldPreview_ && !preview.offHandPreview_,
            "Pile inspection equipped its representative loose item");
    }
    static void animals(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        using namespace yonder;
        preview.load(world,camera,25);
        require(preview.exhibits_.size()==18,"Animal review must include nine live species and nine carcasses");
        std::set<int> types;std::set<EntityId> ids;
        for(const auto& exhibit:preview.exhibits_) {
            const auto& item=exhibit.item;types.insert(int(item.type));
            require(ids.insert(item.id).second,"Animal review duplicated an entity identity");
            const bool live=exhibit.label.find("carcass")==std::string::npos;
            require(((item.id>>56)==5)==live,"Animal review bypassed live entity rendering");
            require(item.renderParts.size()==1,"Animal review lost its server-style body part");
        }
        require(types==std::set<int>({119,120,121,122,146,147,148,149,150,151,152,153,398,399,400,401,402,403}),
                "Animal review omitted an active species or carcass");
        while(!world.assetsReady()) {world.tick(.016f);std::this_thread::yield();}
        preview.tick(world,camera,.1f);
        for(const auto& exhibit:preview.exhibits_)for(const char* view:{"quarter:","side:","front:","back:"}) {
            require(preview.inspect(camera,std::string(view)+exhibit.label),"Animal review cannot focus a specimen or view");
            auto scene=world.extract(camera);preview.appendScene(scene);unsigned rendered=0;
            for(const auto& draw:scene.draws)if(ids.count(draw.object)) {
                require(draw.object==exhibit.item.id,"Animal close-up retained another live animal or carcass");
                ++rendered;
                const auto& pose=draw.pose?*draw.pose:draw.bones;
                for(const auto& vertex:draw.mesh->vertices) {
                    glm::vec4 point(vertex.position,1);
                    if(!pose.empty()) {
                        point=glm::vec4(0);
                        for(int joint=0;joint<4;++joint)if(vertex.weights[joint]>0)
                            point+=pose[vertex.joints[joint]]*glm::vec4(vertex.position,1)*vertex.weights[joint];
                    }
                    const auto relative=glm::vec3(draw.position-camera.position)+draw.rotation*(glm::vec3(point)*draw.scale);
                    const auto clip=camera.viewProjection()*glm::vec4(relative,1);
                    require(clip.w>0 && std::abs(clip.x)<clip.w && std::abs(clip.y)<clip.w,
                            "Animal inspection cropped a posed specimen");
                }
            }
            require(rendered==1,"Animal close-up lost its selected specimen");
        }
        require(preview.inspect(camera,"side:dog"),"Dog animation review is missing");
        const auto selected=preview.selected_;
        require(!preview.inspect(camera,"front:missing animal") && preview.selected_==selected && preview.animalView_==1,
                "Failed animal focus changed the selection or view");
        const auto dog=preview.exhibits_[selected].item.id;
        auto dogPose=[&]() {
            auto scene=world.extract(camera);preview.appendScene(scene);
            for(const auto& draw:scene.draws)if(draw.object==dog)return draw.pose?*draw.pose:draw.bones;
            return std::vector<glm::mat4>{};
        };
        const auto idle=dogPose();require(!idle.empty(),"Live animal review lost imported skinning");
        preview.animalWalk_=true;preview.animalTime_=.35f;
        const auto walk=dogPose();require(walk!=idle,"Walking review kept the idle pose");
        preview.tick(world,camera,.5f);
        require(dogPose()==walk,"Frozen animal pose changed as the preview clock advanced");
        preview.animalWalk_=false;preview.animalRun_=true;
        const auto run=dogPose();require(run!=walk && run!=idle,"Running review kept another gait");
        preview.tick(world,camera,.5f);
        require(dogPose()==run,"Frozen running pose changed as the preview clock advanced");
        preview.animalTime_=-1;preview.animalRun_=false;
        require(preview.inspect(camera,"held:camel") && !preview.heldPreview_ && !preview.offHandPreview_,
                "Live animal inspection created a held item");
    }
    static void rotatedFurniture(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        preview.load(world,camera,18,0);preview.reviewOutfit(world,"base");
        for(int n=0;n<90;++n)world.tick(1.f/60,0);
        std::map<yonder::EntityId,yonder::graphics::Draw> originalActors;
        std::map<yonder::EntityId,yonder::RestState> originalRest;
        std::map<yonder::EntityId,glm::dvec3> supports;
        for(const auto& e:preview.exhibits_)supports[e.item.id]=itemPosition(e.item);
        for(const auto& draw:world.extract(camera).draws)if(preview.restSupports_.count(draw.object)) {
            originalActors.emplace(draw.object,draw);originalRest[draw.object]=*world.restState(draw.object);
        }
        require(originalActors.size()==17,"Rotated rest fixture needs all seventeen baseline visitors");
        for(int turn=1;turn<4;++turn) {
            preview.load(world,camera,18,turn);preview.reviewOutfit(world,"base");
            for(int n=0;n<90;++n)world.tick(1.f/60,0);
            for(const auto& e:preview.exhibits_)
                require(glm::length(itemPosition(e.item)-supports.at(e.item.id))<.001,
                        "In-place rest fixture moved the furnishing root");
            std::set<yonder::EntityId> visitors;
            for(const auto& draw:world.extract(camera).draws)if(originalActors.count(draw.object)) {
                visitors.insert(draw.object);
                const auto& before=originalActors.at(draw.object);const auto rest=*world.restState(draw.object);
                const auto& prior=originalRest.at(draw.object);const auto centre=supports.at(rest.support);
                require(rest.support==prior.support && rest.slot==prior.slot && rest.mode==prior.mode && rest.surfaceHeight==prior.surfaceHeight,
                        "Rest rotation changed the support slot or contact height");
                require(std::abs(rest.yaw-prior.yaw-turn*1.5707963268f)<.001f,
                        "Resting visitor did not face with the rotated support");
                require(glm::length(draw.position-centre-quarterTurn(before.position-centre,turn))<.001,
                        "Rotated bench visitor missed its individual seat anchor");
                require(draw.mesh==before.mesh && draw.pose && before.pose,"Rotation replaced the shared avatar mesh or lost its pose");
                for(const auto& vertex:draw.mesh->vertices)
                    require(glm::length(skinnedPoint(draw,vertex)-centre-quarterTurn(skinnedPoint(before,vertex)-centre,turn))<.002,
                            "Rotated rest pose lost its ground, seat or mattress contact");
            }
            require(visitors.size()==17,"Rotated furnishing lost a seated or sleeping visitor");
        }
        preview.load(world,camera,19,0);const auto courtyard=preview.exhibits_;
        for(int turn=1;turn<4;++turn) {
            preview.load(world,camera,19,turn);
            require(preview.exhibits_.size()==courtyard.size(),"Rotating the courtyard lost furnishings");
            for(size_t n=0;n<courtyard.size();++n) {
                const auto& before=courtyard[n].item;const auto& after=preview.exhibits_[n].item;
                const glm::dvec3 centre{100,0,-100};
                require(after.id==before.id && after.type==before.type && after.lightSeconds==before.lightSeconds,
                        "Courtyard rotation changed furniture identity or fuel");
                require(glm::length(itemPosition(after)-centre-quarterTurn(itemPosition(before)-centre,turn))<.001,
                        "Courtyard assembly rotation separated the dining chairs");
                for(size_t part=0;part<before.renderParts.size();++part) {
                    const auto& a=after.renderParts.at(part);const auto& b=before.renderParts[part];
                    require(a.type==b.type && a.targetKind==b.targetKind && a.targetX==b.targetX &&
                            a.expectedChild==b.expectedChild && a.lightSeconds==b.lightSeconds &&
                            a.sx==b.sx && a.sy==b.sy && a.sz==b.sz && a.r==b.r && a.g==b.g && a.b==b.b,
                            "Rotating a surface descriptor changed its identity, fuel, material or dimensions");
                    require(glm::length(glm::dvec3(a.x,a.y,-a.z)-quarterTurn({b.x,b.y,-b.z},turn))<.001 &&
                            std::abs(a.yaw-b.yaw-turn*1.5707963268f)<.001f,
                            "Courtyard rotation omitted a child offset or local yaw");
                }
            }
        }
    }
    static void sharedMeals(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        using namespace yonder;
        const std::map<uint16_t,glm::vec2> footprints={{12,{.07f,.06f}},{13,{.25f,.25f}},{14,{.22f,.22f}},{15,{.20f,.20f}},
            {168,{.09f,.30f}},{344,{.10f,.07f}},{346,{.11f,.10f}},{465,{.18f,.14f}},{466,{.20f,.15f}},
            {467,{.24f,.20f}},{468,{.24f,.20f}},{469,{.30f,.14f}},{470,{.25f,.18f}}};
        const glm::vec3 profiles[]={{1.68f,.74f,.7952f},{1.40f,.80f,.728028f},{1.08f,.59f,.715f}};
        std::map<uint16_t,std::shared_ptr<const graphics::Mesh>> meshes;
        for(int turn=0;turn<4;++turn) {
            preview.load(world,camera,20,turn);preview.reviewOutfit(world,"padded");
            for(int n=0;n<90;++n)world.tick(1.f/60,0);
            preview.tick(world,camera,.016f);
            require(preview.restAvatarCount_==2 && world.restState(900000)->mode==1 && world.restState(900001)->mode==1,
                    "Meal guests lost their seated pose when dressed");
            std::set<uint16_t> foods;std::set<EntityId> children;
            const auto rendered=world.extract(camera);unsigned flames=0,foodDraws=0;
            for(const auto& draw:rendered.draws)if(draw.flags&graphics::Flame)++flames;
            require(flames==3 && rendered.lights.size()==3,"Shared meals lost independent lamp flames or added fake illumination");
            for(size_t tableIndex=0;tableIndex<3;++tableIndex) {
                const auto& table=preview.exhibits_[tableIndex].item;const auto profile=profiles[tableIndex];
                require(table.renderParts.size()==(tableIndex==1?8u:7u) && table.lightSeconds==0,
                        "Meal setting lost a food, cup or independently fueled lamp");
                for(size_t p=1;p<table.renderParts.size();++p) {
                    const auto& part=table.renderParts[p];
                    require(part.targetKind==12 && part.targetX==p && part.expectedChild==810000+tableIndex*100+p &&
                            children.insert(part.expectedChild).second,"Meal descriptor lost its exact child identity or surface slot");
                    const double x=profile.x*.33,z=profile.y*.29;
                    const glm::dvec3 anchors[]={{0,0,0},{-x,0,z},{x,0,z},{-x,0,-z},{x,0,-z},{0,0,z},{0,0,-z},{x,0,0}};
                    require(glm::length(glm::dvec3(part.x,0,-part.z)-quarterTurn(anchors[p],turn))<.0001 &&
                            std::abs(part.y-profile.z)<.00001f,"Meal uses an unauthored support anchor or height");
                    require(p==6?part.lightSeconds>0:part.lightSeconds==0,"Meal lamp fuel leaked onto a food or cup");
                    if(!footprints.count(part.type))continue;
                    foods.insert(part.type);
                    const graphics::Draw* body=nullptr;
                    for(const auto& draw:rendered.draws)if(draw.object==table.id && draw.objectPart==p) {body=&draw;++foodDraws;}
                    require(body && !(body->flags&graphics::Terrain) && body->mesh->bones.empty() && body->bones.empty() && !body->pose,
                            "A supported food became terrain or acquired animation work");
                    const auto& mesh=*body->mesh;const auto footprint=footprints.at(part.type);
                    require(!mesh.indices.empty() && mesh.indices.size()/3<=800 && std::abs(mesh.minimum.y)<.001f &&
                            mesh.maximum.y>0 && mesh.maximum.y<.17f,"Meal geometry lost its low cost or grounded base");
                    require(mesh.maximum.x-mesh.minimum.x<=footprint.x+.001f && mesh.maximum.z-mesh.minimum.z<=footprint.y+.001f,
                            "Meal mesh exceeds the server's placement footprint");
                    const auto inserted=meshes.emplace(part.type,body->mesh);
                    require(inserted.second || inserted.first->second==body->mesh,"Table rotation rebuilt a shared food mesh");
                    graphics::Ray ray;ray.origin=body->position+glm::dvec3(0,.5,0);ray.direction={0,-1,0};
                    const auto hit=world.pick(ray,float(table.tileX+table.ox),float(table.tileY+table.oy));
                    require(hit.kind==WorldPick::Kind::SurfaceItem && hit.id==table.id && hit.x==part.targetX &&
                            hit.expectedChild==part.expectedChild && hit.itemType==ItemType(part.type),
                            "Tabletop food did not select its exact child, including legacy low type IDs");
                }
            }
            require(foods.size()==13 && foodDraws==13 && children.size()==19,"Meal fixture duplicated or omitted a food");
            // Ground and supported copies share the same existing model cache.
            for(const auto& [type,mesh]:meshes) {
                GroundItem copy;copy.id=820000+type;copy.type=ItemType(type);copy.tileX=25;copy.tileY=27;world.spawnItem(copy);
            }
            std::set<uint16_t> copies;
            for(const auto& draw:world.extract(camera).draws)if(draw.object>=820000 && draw.object<821000) {
                const auto type=uint16_t(draw.object-820000);copies.insert(type);
                require(meshes.at(type)==draw.mesh,"Serving food on a table copied or replaced its ordinary cached model");
            }
            require(copies.size()==13,"Shared meal mesh comparison lost a ground copy");
            for(const auto& [type,mesh]:meshes)world.removeItem(820000+type);
            require(preview.inspect(camera,"trestle table"),"Meal table focus is unavailable");
            auto focused=world.extract(camera);preview.appendScene(focused);std::set<EntityId> guests;unsigned focusedFlames=0;
            for(const auto& draw:focused.draws) {
                require(draw.object!=10001 && draw.object!=10002,"Meal focus retained unrelated tables");
                if(draw.object==900000||draw.object==900001)guests.insert(draw.object);
                if(draw.flags&graphics::Flame)++focusedFlames;
            }
            require(guests.size()==2,"Focused meal lost its seated guests");
            require(focusedFlames==1 && focused.lights.size()==1,"Focused meal retained floating flames from hidden tables");
        }
    }
    static void gardenDisplays(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        using namespace yonder;
        const std::map<EntityId,glm::vec3> colours={{830001,{1,.65f,.3f}},{830002,{.65f,.3f,1}},
            {830005,{.3f,.65f,1}},{830006,{1,.3f,.65f}}};
        std::map<uint16_t,std::shared_ptr<const graphics::Mesh>> meshes;
        for(int turn=0;turn<4;++turn) {
            preview.load(world,camera,21,turn);preview.tick(world,camera,.1f);
            require(preview.restAvatarCount_==0,"Static garden displays spawned an unrelated avatar");
            const auto rendered=world.extract(camera);unsigned displays=0;
            require(rendered.lights.empty(),"Garden crafts introduced extra point lights");
            for(const auto& draw:rendered.draws)require(!(draw.flags&graphics::Flame),"Garden crafts introduced a fire effect");
            for(size_t n=0;n<3;++n) {
                const auto& support=preview.exhibits_[n].item;
                require(support.lightSeconds==0 && support.renderParts.size()==(n==0?5u:2u),"Garden display lost its single-part crafts");
                for(size_t p=1;p<support.renderParts.size();++p) {
                    const auto& part=support.renderParts[p];
                    require(part.targetKind==12 && part.expectedChild && part.lightSeconds==0,"Garden craft lost its surface identity or acquired fuel");
                    if(!colours.count(part.expectedChild))continue;
                    const bool wreath=part.type==230;
                    require(wreath||part.type==231,"Garden display substituted a generic flower mesh");
                    const auto slot=part.expectedChild==830002?7:0;
                    require(part.targetX==slot && std::abs(part.y-(n==0?.728028f:1.10f))<.00001f,
                            "Garden craft missed its actual table or plinth slot");
                    const glm::dvec3 original{slot==7?.462:0,0,0};
                    require(glm::length(glm::dvec3(part.x,0,-part.z)-quarterTurn(original,turn))<.0001,
                            "Garden display did not rotate its local surface offset");
                    const graphics::Draw* body=nullptr;
                    for(const auto& draw:rendered.draws)if(draw.object==support.id && draw.objectPart==p) {body=&draw;++displays;}
                    require(body && body->mesh->bones.empty() && body->bones.empty() && !body->pose,"Garden craft acquired a pose or animation cost");
                    require(glm::length(body->position-itemPosition(support)-quarterTurn(original,turn)-glm::dvec3(0,part.y,0))<.001 &&
                            glm::length(glm::dvec3(body->rotation*glm::vec3(1,0,0))-quarterTurn({1,0,0},turn))<.001,
                            "Garden craft draw did not follow the rotated support anchor and yaw");
                    const auto colour=colours.at(part.expectedChild);
                    require(glm::length(glm::vec3(body->color)-colour)<.00001f,"Inherited flower colour was lost on a supported craft");
                    const auto& mesh=*body->mesh;
                    require(std::abs(mesh.minimum.y)<.001f && mesh.maximum.y>0 && mesh.maximum.y<=.451f &&
                            !mesh.indices.empty() && mesh.indices.size()/3<=1000,"Garden display lost its grounded base or static triangle budget");
                    const float span=wreath?.501f:.361f;
                    require(mesh.maximum.x-mesh.minimum.x<=span && mesh.maximum.z-mesh.minimum.z<=span,
                            "Garden craft exceeds its safe surface footprint");
                    const auto inserted=meshes.emplace(part.type,body->mesh);
                    require(inserted.second || inserted.first->second==body->mesh,"Flower tint or rotation rebuilt a shared display mesh");
                    // A wreath has a real open centre. Cast onto triangle
                    // interiors instead of treating that hole as solid.
                    bool picked=false;
                    for(size_t triangle=0;triangle<mesh.indices.size() && !picked;triangle+=3) {
                        const auto point=(mesh.vertices[mesh.indices[triangle]].position+
                            mesh.vertices[mesh.indices[triangle+1]].position+mesh.vertices[mesh.indices[triangle+2]].position)/3.f;
                        graphics::Ray ray;ray.origin=body->position+glm::dvec3(body->rotation*point);
                        ray.origin.y=body->position.y+mesh.maximum.y+.2;ray.direction={0,-1,0};
                        const auto hit=world.pick(ray,support.tileX+support.ox,support.tileY+support.oy);
                        picked=hit.kind==WorldPick::Kind::SurfaceItem && hit.id==support.id && hit.x==part.targetX &&
                            hit.expectedChild==part.expectedChild && hit.itemType==ItemType(part.type);
                    }
                    require(picked,"Rotated garden craft lost its exact supported-item pick target");
                }
            }
            require(displays==4 && meshes.size()==2,"Garden setting lost one of its four floral displays");
            for(const char* label:{"table","flower frame plinth","wreath plinth"}) {
                require(preview.inspect(camera,label),"Cannot focus a garden table display");
                const auto selected=preview.exhibits_[preview.selected_].item.id;
                auto focused=world.extract(camera);preview.appendScene(focused);unsigned pieces=0;
                for(const auto& draw:focused.draws)if(draw.object>=10000 && draw.object<10004) {
                    require(draw.object==selected,"Garden display focus retained unrelated furniture");++pieces;
                }
                require(pieces==(selected==10000?5u:2u),"Focused garden furnishing lost its attached objects");
            }
        }
    }
    static void tableCrafts(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        using namespace yonder;
        const std::map<uint16_t,glm::vec2> footprints={{500,{.04f,.20f}},{501,{.32f,.24f}},
            {502,{.10f,.10f}},{503,{.13f,.10f}},{504,{.16f,.12f}},{505,{.23f,.18f}},
            {506,{.24f,.18f}},{507,{.15f,.12f}},{484,{.18f,.14f}},{487,{.28f,.28f}}};
        const glm::dvec3 anchors[]={{0,0,0},{-.462,0,.232},{.462,0,.232},{-.462,0,-.232},
            {.462,0,-.232},{0,0,.232},{0,0,-.232},{.462,0,0}};
        const unsigned childTurns[][8]={{0,1,2,1,0,0,1,1},{0,3,3,0,1,0,0,0}};
        const std::map<EntityId,glm::vec3> dyes={{840004,{1,1,1}},{840103,{.22f,.38f,.85f}},
            {840105,{.8f,.18f,.14f}},{840106,{.95f,.78f,.15f}}};
        std::map<uint16_t,std::shared_ptr<const graphics::Mesh>> meshes;
        for(int turn=0;turn<4;++turn) {
            preview.load(world,camera,22,turn);preview.tick(world,camera,.1f);
            require(preview.restAvatarCount_==0,"Static table crafts added avatar animation work");
            const auto rendered=world.extract(camera);unsigned flames=0,craftDraws=0,napkins=0;
            for(const auto& draw:rendered.draws)if(draw.flags&graphics::Flame)++flames;
            require(flames==1 && rendered.lights.size()==1,"Table crafts added lights or lost the existing clay lamp");
            std::set<EntityId> children;
            for(size_t tableIndex=0;tableIndex<2;++tableIndex) {
                const auto& table=preview.exhibits_[tableIndex].item;
                require(table.type==ItemType(123)&&table.renderParts.size()==9&&table.lightSeconds==0,
                    "Table crafts must use eight independent ordinary table slots");
                for(size_t p=1;p<table.renderParts.size();++p) {
                    const auto& part=table.renderParts[p];const auto slot=p-1;
                    require(part.targetKind==12 && part.targetX==slot && part.expectedChild==840000+tableIndex*100+slot &&
                        children.insert(part.expectedChild).second,"Table craft lost its independent child identity");
                    require(std::abs(part.y-.728028f)<.00001f &&
                        glm::length(glm::dvec3(part.x,0,-part.z)-quarterTurn(anchors[slot],turn))<.0001 &&
                        std::abs(part.yaw-(turn+childTurns[tableIndex][slot])*1.5707963268f)<.0001f,
                        "Table craft lost its individual yaw or moved outside its authored surface slot");
                    require((part.type==484&&part.lightSeconds==3600)||(part.type!=484&&part.lightSeconds==0),
                        "Table craft acquired light fuel or lost the clay lamp lifetime");
                    auto footprint=footprints.at(part.type);
                    if(childTurns[tableIndex][slot]%2)std::swap(footprint.x,footprint.y);
                    require(std::abs(anchors[slot].x)+footprint.x*.5<=.7001 &&
                        std::abs(anchors[slot].z)+footprint.y*.5<=.4001,"Table craft exceeds the usable tabletop");
                    for(size_t prior=1;prior<p;++prior) {
                        auto other=footprints.at(table.renderParts[prior].type);
                        if(childTurns[tableIndex][prior-1]%2)std::swap(other.x,other.y);
                        const auto distance=glm::abs(anchors[slot]-anchors[prior-1]);
                        require(distance.x>=(footprint.x+other.x)*.5+.018-.0001 ||
                            distance.z>=(footprint.y+other.y)*.5+.018-.0001,
                            "Table craft arrangement overlaps another surface footprint");
                    }
                    if(part.type<500)continue;
                    const graphics::Draw* body=nullptr;
                    for(const auto& draw:rendered.draws)if(draw.object==table.id&&draw.objectPart==p) {
                        require(!body,"A table craft emitted more than one body draw");body=&draw;++craftDraws;
                    }
                    require(body && body->mesh->bones.empty() && body->bones.empty() && !body->pose &&
                        !(body->flags&(graphics::Terrain|graphics::Flame)),"Table craft acquired terrain, effects or animation work");
                    require(glm::length(body->position-itemPosition(table)-quarterTurn(anchors[slot],turn)-glm::dvec3(0,.728028,0))<.001,
                        "Rendered table craft did not follow the rotated descriptor");
                    const auto totalTurns=(turn+childTurns[tableIndex][slot])%4;
                    require(glm::length(glm::dvec3(body->rotation*glm::vec3(1,0,0))-quarterTurn({1,0,0},totalTurns))<.001,
                        "Table craft draw discarded its individual facing when the parent turned");
                    const auto& mesh=*body->mesh;
                    require(std::abs(mesh.minimum.y)<.0001f && !mesh.indices.empty() && mesh.indices.size()/3<=700 &&
                        !mesh.material.albedo&&!mesh.material.normal&&!mesh.material.orm,"Table craft exceeded its static geometry budget");
                    const auto unturnedFootprint=footprints.at(part.type);
                    require(mesh.maximum.x-mesh.minimum.x<=unturnedFootprint.x+.0001f &&
                        mesh.maximum.z-mesh.minimum.z<=unturnedFootprint.y+.0001f,"Table craft exceeds its server footprint");
                    const auto inserted=meshes.emplace(part.type,body->mesh);
                    require(inserted.second||inserted.first->second==body->mesh,"Tint or rotation rebuilt a cached table craft mesh");
                    if(part.type==504) {
                        ++napkins;require(glm::length(glm::vec3(body->color)-dyes.at(part.expectedChild))<.00001f,
                            "Supported napkin lost its ordinary dye multiplier");
                    }
                    bool picked=false;
                    for(size_t triangle=0;triangle<mesh.indices.size()&&!picked;triangle+=3) {
                        const auto point=(mesh.vertices[mesh.indices[triangle]].position+
                            mesh.vertices[mesh.indices[triangle+1]].position+mesh.vertices[mesh.indices[triangle+2]].position)/3.f;
                        graphics::Ray ray;ray.origin=body->position+glm::dvec3(body->rotation*point);
                        ray.origin.y=body->position.y+mesh.maximum.y+.2;ray.direction={0,-1,0};
                        const auto hit=world.pick(ray,table.tileX+table.ox,table.tileY+table.oy);
                        picked=hit.kind==WorldPick::Kind::SurfaceItem && hit.id==table.id && hit.x==slot &&
                            hit.expectedChild==part.expectedChild && hit.itemType==ItemType(part.type);
                    }
                    require(picked,"Rotated table craft cannot select its exact independent child");
                }
            }
            require(meshes.size()==8 && craftDraws==14 && napkins==4 && children.size()==16,
                "Table craft fixture lost a model, colour variant or independent child");
            for(int n=0;n<2;++n) {
                require(preview.inspect(camera,n?"dyed table":"shared table"),"Table craft focus is unavailable");
                auto focused=world.extract(camera);preview.appendScene(focused);unsigned pieces=0,fire=0;
                for(const auto& draw:focused.draws) {
                    if(draw.object>=10000&&draw.object<10004) {
                        require(draw.object==EntityId(10000+n),"Focused table retained another furnishing");++pieces;
                    }
                    if(draw.flags&graphics::Flame)++fire;
                }
                require(pieces==9 && fire==unsigned(n?0:1) && focused.lights.size()==unsigned(n?0:1),
                    "Focused table lost children or retained a hidden lamp");
            }
        }
    }
    static void turnTableChildren(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        using namespace yonder;
        using Key=std::pair<EntityId,uint32_t>;
        auto bodies=[](const graphics::Scene& scene) {
            std::map<Key,graphics::Draw> result;
            for(const auto& draw:scene.draws)if(draw.object==10000||draw.object==10001)
                require(result.emplace(Key{draw.object,draw.objectPart},draw).second,"Child turn duplicated a cached body draw");
            require(result.size()==18,"Child turn lost a table or one of its surface objects");return result;
        };
        auto flame=[](const graphics::Scene& scene) {
            graphics::Draw result;unsigned count=0;
            for(const auto& draw:scene.draws)if(draw.flags&graphics::Flame){result=draw;++count;}
            require(count==1&&scene.lights.size()==1,"Child turn changed the number of lamp effects");return result;
        };
        auto sameNeighbours=[&](const auto& before,const auto& after,Key changed) {
            for(const auto& [key,a]:before) {
                const auto& b=after.at(key);
                require(a.mesh==b.mesh && glm::length(a.position-b.position)<.00001 &&
                    glm::length(a.scale-b.scale)<.00001f && glm::length(a.color-b.color)<.00001f,
                    "Turning one child replaced a mesh, moved a slot or changed its material");
                if(key!=changed)require(glm::length(a.rotation*glm::vec3(1,0,0)-b.rotation*glm::vec3(1,0,0))<.00001f,
                    "Turning one child changed the table or another prop's facing");
            }
        };
        for(int parent=0;parent<4;++parent) {
            preview.load(world,camera,22,parent);preview.tick(world,camera,.1f);
            auto table=preview.exhibits_.front().item;
            table.renderParts[7].lightSeconds=.75f;world.spawnItem(table);
            const auto initial=world.extract(camera);const auto original=bodies(initial);const auto initialFlame=flame(initial);
            const auto spoonKey=Key{table.id,8};const auto& spoonBefore=original.at(spoonKey);
            const glm::vec3 bowlCentre{0,.003f,-.057f};
            graphics::Ray previous;previous.origin=spoonBefore.position+glm::dvec3(spoonBefore.rotation*bowlCentre);
            previous.origin.y=2;previous.direction={0,-1,0};
            require(world.pick(previous,table.tileX+table.ox,table.tileY+table.oy).expectedChild==840007,
                "Spoon rotation fixture missed its original bowl");
            table.renderParts[8].yaw+=1.5707963268f;world.spawnItem(table);
            const auto turned=world.extract(camera);const auto turnedBodies=bodies(turned);const auto turnedFlame=flame(turned);
            sameNeighbours(original,turnedBodies,spoonKey);
            const auto& spoon=turnedBodies.at(spoonKey);
            require(glm::length(glm::dvec3(spoon.rotation*glm::vec3(1,0,0))-quarterTurn({1,0,0},(parent+2)%4))<.001,
                "A live spoon update ignored its new individual yaw");
            graphics::Ray current;current.origin=spoon.position+glm::dvec3(spoon.rotation*bowlCentre);
            current.origin.y=2;current.direction={0,-1,0};
            const auto hit=world.pick(current,table.tileX+table.ox,table.tileY+table.oy);
            require(hit.kind==WorldPick::Kind::SurfaceItem && hit.id==table.id && hit.x==7 &&
                hit.expectedChild==840007 && hit.itemType==ItemType(500),"Live spoon rotation lost its exact surface identity");
            require(world.pick(previous,table.tileX+table.ox,table.tileY+table.oy).expectedChild!=840007,
                "Rotating a spoon left its old picking geometry behind");
            require(glm::length(initialFlame.position-turnedFlame.position)<.00001 &&
                glm::length(initialFlame.color-turnedFlame.color)<.00001f &&
                glm::length(initial.lights.front().position-turned.lights.front().position)<.00001 &&
                glm::length(initial.lights.front().color-turned.lights.front().color)<.00001f,
                "Turning a spoon moved the lamp wick or changed its identity/fuel phase");
            // Refresh the same lamp at each orientation with its settled fuel.
            // Its off-centre wick must turn while the slot remains fixed.
            for(int child=0;child<4;++child) {
                world.tick(.125f);table.renderParts[7].lightSeconds-=.125f;
                const auto before=world.extract(camera);const auto priorBodies=bodies(before);const auto priorFlame=flame(before);
                table.renderParts[7].yaw=(parent+child)*1.5707963268f;world.spawnItem(table);
                const auto after=world.extract(camera);const auto nextBodies=bodies(after);const auto nextFlame=flame(after);
                sameNeighbours(priorBodies,nextBodies,{table.id,7});
                const auto& lamp=nextBodies.at({table.id,7});
                const auto wick=lamp.position+quarterTurn({.0774,.10,0},(parent+child)%4);
                require(glm::length(nextFlame.position-wick)<.001 &&
                    glm::length(after.lights.front().position-wick-glm::dvec3(0,.0315,0))<.001,
                    "Live child rotation separated the flame or light from its authored wick");
                require(glm::length(nextFlame.color-priorFlame.color)<.00001f &&
                    glm::length(nextFlame.scale-priorFlame.scale)<.00001f &&
                    glm::length(after.lights.front().color-before.lights.front().color)<.00001f,
                    "Lamp rotation reset its child identity, flicker phase or finite fuel");
                graphics::Ray ray;ray.origin=lamp.position+glm::dvec3(0,.4,0);ray.direction={0,-1,0};
                const auto selected=world.pick(ray,table.tileX+table.ox,table.tileY+table.oy);
                require(selected.kind==WorldPick::Kind::SurfaceItem && selected.id==table.id && selected.x==6 &&
                    selected.expectedChild==840006 && selected.itemType==ItemType(484),"Turned lamp lost its independent pick target");
            }
            world.tick(.26f);const auto expired=world.extract(camera);const auto expiredBodies=bodies(expired);
            require(expired.lights.empty(),"Turning a lamp extended its settled fuel lifetime");
            for(const auto& draw:expired.draws)require(!(draw.flags&graphics::Flame),"Turned lamp flame survived its fuel expiry");
            for(const auto& [key,draw]:original)require(expiredBodies.at(key).mesh==draw.mesh,
                "Child turns or lamp expiry rebuilt a shared static mesh");
        }
    }
    static void vaseDisplays(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        using namespace yonder;
        using Key=std::pair<EntityId,uint32_t>;
        std::map<std::pair<bool,uint16_t>,std::shared_ptr<const graphics::Mesh>> meshes;
        auto bodies=[](const graphics::Scene& scene) {
            std::map<Key,graphics::Draw> out;
            for(const auto& draw:scene.draws)if(draw.object>=10000&&draw.object<10006)
                require(out.emplace(Key{draw.object,draw.objectPart},draw).second,"Vase fixture duplicated a body draw");
            require(out.size()==16,"Vase fixture exceeded its static part budget or lost a prop");
            return out;
        };
        const auto previous=std::getenv("YONDER_PREVIEW_FLORAL_FALLBACK");
        const std::optional<std::string> original=previous?std::optional<std::string>(previous):std::nullopt;
        for(const bool fallback:{false,true})for(int turn=0;turn<4;++turn) {
            setenv("YONDER_PREVIEW_FLORAL_FALLBACK",fallback?"1":"0",1);
            preview.load(world,camera,23,turn);preview.tick(world,camera,.1f);
            const auto rendered=world.extract(camera);const auto draws=bodies(rendered);
            require(rendered.lights.empty()&&preview.restAvatarCount_==0,"Flower display added light or avatar work");
            for(const auto& draw:rendered.draws)require(!(draw.flags&graphics::Flame),"Flower display added a flame");
            unsigned flowers=0,vases=0;
            for(size_t root=0;root<5;++root) {
                const auto& item=preview.exhibits_[root].item;
                for(size_t n=0;n<item.renderParts.size();++n) {
                    const auto& part=item.renderParts[n];if(part.type!=229&&part.type!=459)continue;
                    const auto& draw=draws.at({item.id,n});
                    require(draw.mesh->bones.empty()&&draw.bones.empty()&&!draw.pose&&draw.color.a==1,
                        "Flower arrangement acquired animation or transparent instance state");
                    const auto shared=meshes.emplace(std::make_pair(fallback,part.type),draw.mesh);
                    require(shared.second||shared.first->second==draw.mesh,"Flower colours or rotations rebuilt a cached mesh");
                    require(bool(draw.mesh->material.albedo)!=fallback,"Flower preview did not select the requested imported/fallback mesh");
                    require(part.lightSeconds==0,"Flower composition inherited unrelated child fuel");
                    if(part.type==459) {++vases;require(glm::vec3(draw.color)==glm::vec3(1),"Flower colour tinted the pottery");continue;}
                    ++flowers;
                    require(n>0&&item.renderParts[n-1].type==459,"Flower descriptor did not follow its primary vase");
                    const auto& base=item.renderParts[n-1];const auto& vase=draws.at({item.id,n-1});
                    require(part.targetKind==base.targetKind&&part.targetX==base.targetX&&part.expectedChild==base.expectedChild,
                        "Flower attachment lost its vase target identity");
                    require(glm::length(draw.position-vase.position-glm::dvec3(0,.60,0))<.00001&&
                        glm::length(draw.scale-glm::vec3(.90f))<.00001f&&
                        glm::length(draw.rotation*glm::vec3(1,0,0)-vase.rotation*glm::vec3(1,0,0))<.00001f,
                        "Flower attachment drifted from its vase under child/parent rotation");
                    const unsigned local=root==0?(n==2?1:3):root==1?2:root==3?1:0;
                    require(glm::length(glm::dvec3(draw.rotation*glm::vec3(1,0,0))-quarterTurn({1,0,0},(local+turn)%4))<.0001,
                        "Vase composition omitted the local or parent yaw");
                    if(fallback)require(draw.mesh->material.petalTint&&!draw.mesh->material.orm,
                        "Fallback bouquet lost its vertex pigment path");
                    const glm::vec3 colour=root==0?(n==2?glm::vec3(1,.30f,.65f):glm::vec3(.30f,.65f,1)):
                        root==1?glm::vec3(.30f,.65f,1):root==3?glm::vec3(1,.30f,.65f):glm::vec3(1);
                    require(glm::length(glm::vec3(draw.color)-colour)<.00001f,"Bouquet lost inherited floral colour");
                    graphics::Ray bodyRay;bodyRay.origin=vase.position+glm::dvec3(vase.rotation*glm::vec3(0,.30f,.5f));
                    bodyRay.direction=vase.rotation*glm::vec3(0,0,-1);
                    const auto bodyPick=world.pick(bodyRay,item.tileX+item.ox,item.tileY+item.oy);
                    require(bodyPick.id==item.id&&bodyPick.itemType==ItemType(459)&&
                        bodyPick.kind==(base.targetKind==12?WorldPick::Kind::SurfaceItem:WorldPick::Kind::Item)&&
                        bodyPick.expectedChild==base.expectedChild,"Vase body lost its canonical item selection");
                    bool pickedFlowers=false;
                    // Rays above the rim can only hit the flowers. Both front
                    // and back facing triangles use the same vase action target.
                    for(size_t triangle=0;triangle<draw.mesh->indices.size();triangle+=3) {
                        const auto a=draw.mesh->vertices[draw.mesh->indices[triangle]].position;
                        const auto b=draw.mesh->vertices[draw.mesh->indices[triangle+1]].position;
                        const auto c=draw.mesh->vertices[draw.mesh->indices[triangle+2]].position;
                        const auto centre=(a+b+c)/3.f;if(centre.y<.20f)continue;
                        graphics::Ray ray;ray.origin=draw.position+glm::dvec3(draw.rotation*(centre*draw.scale+glm::vec3(0,0,.6f)));
                        ray.direction=draw.rotation*glm::vec3(0,0,-1);
                        const auto hit=world.pick(ray,item.tileX+item.ox,item.tileY+item.oy);
                        if(hit.id!=item.id||hit.expectedChild!=base.expectedChild)continue;
                        require(hit==bodyPick&&hit.itemType==ItemType(459)&&hit.label==bodyPick.label,
                            "Selecting flowers labels the bouquet instead of the containing vase");
                        if(base.targetKind==12)require(hit.x==base.targetX,"Flowers selected another surface slot");
                        pickedFlowers=true;break;
                    }
                    require(pickedFlowers,"No visible flower geometry can select its containing vase");
                }
            }
            require(vases==6&&flowers==5,"Flower fixture lost an empty vase or a two-part arrangement");
            auto table=preview.exhibits_.front().item;
            table.renderParts.erase(table.renderParts.begin()+2);world.spawnItem(table);
            unsigned after=0;
            for(const auto& draw:world.extract(camera).draws)if(draw.object==table.id) {
                ++after;const auto previousPart=draw.objectPart<2?draw.objectPart:draw.objectPart+1;
                const auto& before=draws.at({table.id,previousPart});
                require(draw.mesh==before.mesh&&glm::length(draw.position-before.position)<.00001,
                    "Removing flowers replaced or moved another displayed item");
            }
            require(after==6,"Removing flowers did not remove exactly one static part");
            require(preview.inspect(camera,"blue flower plinth"),"Vase display focus is missing");
            auto focused=world.extract(camera);preview.appendScene(focused);unsigned focusedBodies=0;
            for(const auto& draw:focused.draws)if(draw.object>=10000&&draw.object<10006) {
                require(draw.object==10001,"Vase focus retained unrelated furnishings");++focusedBodies;
            }
            require(focusedBodies==3,"Vase focus clipped its table or attached flowers");
        }
        // The environment remains enabled: selecting another scene must still
        // restore normal imported models, even for later ground copies.
        preview.load(world,camera,21,3);
        for(uint16_t type:{229,459}) {
            GroundItem item;item.id=860000+type;item.type=ItemType(type);item.tileX=25;item.tileY=27;world.spawnItem(item);
        }
        unsigned restored=0;
        for(const auto& draw:world.extract(camera).draws)if(draw.object==860229||draw.object==860459) {
            ++restored;require(draw.mesh==meshes.at({false,uint16_t(draw.object-860000)}),
                "Forced flower fallback leaked into another preview scene");
        }
        require(restored==2,"Fallback reset check lost its ground copies");
        world.removeItem(860229);world.removeItem(860459);
        if(original)setenv("YONDER_PREVIEW_FLORAL_FALLBACK",original->c_str(),1);else unsetenv("YONDER_PREVIEW_FLORAL_FALLBACK");
    }
    static void gardenTime(yonder::WorldView& world,yonder::graphics::Camera& camera,AssetPreview& preview) {
        using namespace yonder;
        using Key=std::pair<EntityId,uint32_t>;
        std::map<uint16_t,std::shared_ptr<const graphics::Mesh>> meshes;
        for(int turn=0;turn<4;++turn) {
            preview.load(world,camera,24,turn);preview.hour_=9;preview.tick(world,camera,0);
            const auto morning=world.extract(camera);std::map<Key,graphics::Draw> before;
            require(morning.lights.empty()&&preview.restAvatarCount_==0,"Bell/sundial preview added local lights or animation work");
            for(const auto& draw:morning.draws)if(draw.object>=10000&&draw.object<=10002)
                require(before.emplace(Key{draw.object,draw.objectPart},draw).second,"Bell/sundial preview duplicated an object part");
            require(before.size()==6,"Bell/sundial fixture lost a cup or exceeded its single-part model budget");
            for(size_t root=0;root<preview.exhibits_.size();++root) {
                const auto& item=preview.exhibits_[root].item;
                for(size_t n=0;n<item.renderParts.size();++n) {
                    const auto& part=item.renderParts[n];const auto& draw=before.at({item.id,n});
                    require(draw.mesh->bones.empty()&&draw.bones.empty()&&!draw.pose&&part.lightSeconds==0,
                        "Bell or sundial acquired idle animation, fuel or extra effects");
                    const auto shared=meshes.emplace(part.type,draw.mesh);
                    require(shared.second||shared.first->second==draw.mesh,"Tabletop placement or rotation rebuilt an existing model");
                    if(part.type==425) {
                        const auto& mesh=*draw.mesh;
                        require(std::abs(mesh.minimum.y)<.0001f&&mesh.maximum.y<=.3001f&&mesh.maximum.y>.28f&&
                            mesh.maximum.x-mesh.minimum.x<=.35f&&mesh.maximum.z-mesh.minimum.z<=.35f&&
                            mesh.indices.size()/3<=900,"Existing bell no longer fits the grounded tabletop footprint or budget");
                        require(!mesh.material.albedo&&!mesh.material.normal&&!mesh.material.orm&&mesh.material.metallic>.6f,
                            "Bell lost its texture-free metal surface");
                        for(const auto& vertex:mesh.vertices)
                            require(std::isfinite(vertex.position.x)&&std::isfinite(vertex.position.y)&&std::isfinite(vertex.position.z)&&
                                std::abs(glm::length(vertex.normal)-1)<.0001f,"Bell contains a nonfinite vertex or invalid normal");
                        for(const auto index:mesh.indices)require(index<mesh.vertices.size(),"Bell contains an invalid triangle index");
                        for(size_t triangle=0;triangle<mesh.indices.size();triangle+=3) {
                            const auto& a=mesh.vertices[mesh.indices[triangle]];
                            const auto& b=mesh.vertices[mesh.indices[triangle+1]];
                            const auto& c=mesh.vertices[mesh.indices[triangle+2]];
                            const auto normal=glm::cross(b.position-a.position,c.position-a.position);
                            require(glm::length(normal)>1e-10f&&glm::dot(glm::normalize(normal),a.normal)>.99f,
                                "Bell has a degenerate or reversed face");
                        }
                        graphics::Ray mouth;mouth.origin={.065,-.04,0};mouth.direction={0,1,0};float distance=0;
                        require(graphics::intersect(mesh,mouth,0,.4f,distance)&&distance>.12f,
                            "Bell mouth is filled instead of hollow below its shoulder");
                        graphics::Ray loop;loop.origin={0,.256,.10};loop.direction={0,0,-1};
                        require(!graphics::intersect(mesh,loop,0,.2f,distance),"Bell handle has no open centre");
                    }
                    if(part.type==222)require(draw.mesh->material.albedo&&draw.mesh->indices.size()/3<=1000,
                        "Sundial stopped using its existing static imported model");
                    if(part.targetKind!=12)continue;
                    const auto position=itemPosition(item)+glm::dvec3(part.x,.728028+world.terrainY(item.tileX+item.ox,item.tileY+item.oy),-part.z);
                    require(glm::length(draw.position-position)<.001,"Bell/cup descriptor lost its exact tabletop height");
                    const auto local=part.targetX==0?glm::dvec3(0,0,0):
                        part.targetX==1?glm::dvec3(-.462,0,.232):glm::dvec3(.462,0,.232);
                    require(glm::length(glm::dvec3(part.x,0,-part.z)-quarterTurn(local,turn))<.0001,
                        "Bell/cup surface slot drifted under parent rotation");
                    require(glm::length(glm::dvec3(draw.rotation*glm::vec3(1,0,0))-
                        quarterTurn({1,0,0},(turn+part.targetX)%4))<.0001,
                        "Bell/cup descriptor lost its local or parent facing");
                    graphics::Ray ray;ray.origin=draw.position+glm::dvec3(0,.6,0);ray.direction={0,-1,0};
                    const auto hit=world.pick(ray,item.tileX+item.ox,item.tileY+item.oy);
                    require(hit.kind==WorldPick::Kind::SurfaceItem&&hit.id==item.id&&hit.x==part.targetX&&
                        hit.expectedChild==part.expectedChild&&hit.itemType==ItemType(part.type),
                        "Bell or cup lost its exact surface action target");
                }
            }
            preview.hour_=12;preview.tick(world,camera,0);const auto noon=world.extract(camera);
            require(morning.sunSky.x>.6f&&noon.sunSky.y>.9f&&std::abs(noon.sunSky.x)<.01f,
                "Sundial preview did not follow the existing morning/noon sun direction");
            for(const auto& draw:noon.draws)if(draw.object>=10000&&draw.object<=10002) {
                const auto& prior=before.at({draw.object,draw.objectPart});
                require(draw.mesh==prior.mesh&&glm::length(draw.position-prior.position)<.00001&&
                    glm::length(draw.rotation*glm::vec3(1,0,0)-prior.rotation*glm::vec3(1,0,0))<.00001f,
                    "Changing the hour moved a gnomon or rebuilt a static display mesh");
            }
            require(preview.inspect(camera,"bell table"),"Bell table inspection is missing");
            auto focused=world.extract(camera);preview.appendScene(focused);unsigned bodies=0;
            for(const auto& draw:focused.draws)if(draw.object>=10000&&draw.object<=10002) {
                require(draw.object==10000,"Bell table focus retained unrelated ground objects");++bodies;
            }
            require(bodies==4,"Bell table focus omitted a surface prop");
        }
    }
    static void run() {
        const auto basket=yonder::primitiveItemMesh(352);
        yonder::graphics::Ray down;down.origin={0,1,0};down.direction={0,-1,0};
        float distance=0;
        require(yonder::graphics::intersect(*basket,down,0,2,distance) && distance>.95f,
            "Reed basket must have an open top above its woven base");
        std::istringstream manifest("9 mixed idle 0.5 6 \"/tmp/first pose.bmp\"\n10 plate walk -1 600 \"/tmp/density.bmp\"\n");
        auto cases=readAvatarCaptures(manifest);
        require(cases.size()==2 && cases[0].path=="/tmp/first pose.bmp" && cases[1].scene==10,"Capture manifest lost case data");
        std::istringstream fittedManifest("11 fitted craft 0.5 6 fitted.bmp\n11 fitted-linen walk 0.2 6 linen.bmp\n");
        require(readAvatarCaptures(fittedManifest).size()==2,"Fitted close-up captures rejected");
        for(const auto& invalid:{"9 mixed idle 0 1 x", "9 mixed missing 0 6 x", "9 mixed idle 0 6 x\n9 mixed walk 0 6 x", "0 mixed idle 0 6 x"}) {
            bool rejected=false;try{std::istringstream input(invalid);readAvatarCaptures(input);}catch(const std::runtime_error&){rejected=true;}
            require(rejected,"Invalid or duplicate capture case accepted");
        }
        yonder::WorldView world;
        world.init();
        yonder::graphics::Camera camera;
        AssetPreview preview;
        // A scene switch must clear both previously equipped hands and combat.
        yonder::InvItem stale;stale.id=810001;stale.type=yonder::ItemType(479);
        world.setHeldItem(yonder::ItemType(478),true);world.setHeldDetails(stale);
        world.setOffHandDetails(stale);
        yonder::CombatState staleCombat;staleCombat.offHand=stale.id;world.setCombatView(staleCombat);
        for(int scene: {0,1,2,3,4,6,7,8,9,10,11,12,13,15,16,17,18,19,20,21,22,23,24,0}) {
            preview.load(world,camera,scene,0);
            require(!preview.heldPreview_&&!preview.offHandPreview_,"Scene switch retained hand inspection mode");
            require(world.loadedChunkCount()==9,"Fixture terrain missing after scene switch");
            std::set<int> types;
            for(const auto &e:preview.exhibits_) {
                require(e.item.tileX<world.width() && e.item.tileY<world.height(),"Exhibit outside world");
                require(bool(e.item.mineCell || e.item.mine.present)==(scene==0),"Incorrect underground item placement");
                types.insert(int(e.item.type));
            }
            if(scene==18) {
                for(int type:{124,125,126,127,225,337,353,405,406,407,441,443,457})
                    require(types.count(type),"Rest preview is missing a supported furnishing");
                require(preview.restAvatarCount_==17,"Shared benches did not receive both visitors");
                for(int n=0;n<17;++n) {
                    const auto rest=world.restState(900000+n);
                    require(rest && rest->mode==(n<12?1:2),"Preview visitor lost its authoritative rest pose");
                }
                preview.reviewOutfit(world,"padded");
                require(world.restState(900000)->mode==1 && world.restState(900016)->mode==2,
                        "Changing preview clothing reset resting visitors");
                require(preview.inspect(camera,"sleeping mat") && camera.position.y>.7,
                        "Mat focus did not include its sleeping avatar");
            }
            if(scene==2) {
                for(int type:{356,357,358}) {
                    const auto roof=std::find_if(preview.exhibits_.begin(),preview.exhibits_.end(),
                        [&](const auto& e){return int(e.item.type)==type;});
                    require(roof!=preview.exhibits_.end() && roof->item.renderParts.size()==1 &&
                        roof->item.renderParts[0].type==(type==358?87:86) &&
                        roof->item.renderParts[0].sy==.05f && roof->item.renderParts[0].sz==25.f,
                        "Ecological roof preview must use the construction model and scale");
                }
                while(!world.assetsReady()) { world.tick(.016f); std::this_thread::sleep_for(std::chrono::milliseconds(10)); }
                require(preview.inspect(camera,"settlement token"),"Settlement token missing from catalogue");
                auto rendered=world.extract(camera);
                const auto marker=preview.exhibits_[preview.selected_].item.id;
                preview.appendScene(rendered);
                bool markerVisible=false;
                for(const auto& draw:rendered.draws) {
                    require(draw.object<10000 || draw.object>=10000+preview.exhibits_.size() || draw.object==marker,"Focused preview retains unrelated catalogue assets");
                    if(draw.object==marker) {
                        markerVisible=true;
                        require(draw.mesh->vertices.size()>24 && draw.mesh->maximum.y>=2.49f,"Settlement marker geometry missing after asset load");
                    }
                }
                require(markerVisible,"Selected marker disappeared from preview");
                for(int type=0;type<yonder::kItemTypeCount;++type)
                    if(type!=91 && type!=145) require(types.count(type),"Active item absent from catalogue");
            } else if(scene==0) {
                std::set<int> deposits;
                for(const auto &e:preview.exhibits_) if(e.item.mine.present) {
                    require(!(e.item.mine.openFaces & 2),"Deposit placed on an open face");
                    deposits.insert(e.item.mine.faceMinerals[1]);
                }
                require(deposits==std::set<int>({23,139,140,141,142,143,28}),"Mine missing a geological deposit type");
                const auto extracted=world.extract(camera);
                for(const auto& draw:extracted.draws)
                    require(!(draw.flags&yonder::graphics::ViewModel)||(draw.flags&(yonder::graphics::Sky|yonder::graphics::Rain)),
                        "Scene switch retained held/offhand combat rendering");
                size_t surfaces=0;
                for(const auto &draw:extracted.draws) if(draw.flags & yonder::graphics::MineSurface) ++surfaces;
                require(surfaces>=20,"Tunnel surfaces disappeared after switching scenes");
                for(const auto direction:{glm::vec3(1,0,0),glm::vec3(-1,0,0),glm::vec3(0,1,0),
                                          glm::vec3(0,-1,0),glm::vec3(0,0,1),glm::vec3(0,0,-1)}) {
                    bool enclosed=false;
                    for(const auto &draw:extracted.draws) if(draw.flags & yonder::graphics::MineSurface) {
                        yonder::graphics::Ray ray; ray.origin=camera.position-draw.position; ray.direction=direction;
                        float distance=0;
                        enclosed |= yonder::graphics::intersect(*draw.mesh,ray,0,50,distance);
                    }
                    require(enclosed,"Tunnel camera is outside its enclosing geometry");
                }
            } else if(scene==4) {
                for(int type=73;type<=85;++type) require(types.count(type),"Boundary type missing");
                require(types.count(89) && types.count(5),"Boundary frame or legacy wall missing");
                for(int type=73;type<=85;++type) {
                    int straight=0, corners=0;
                    for(const auto &e:preview.exhibits_) if(int(e.item.type)==type) {
                        const auto &part=e.item.renderParts.at(0);
                        require(part.sy==1,"Boundary not shown at completed height");
                        if(part.targetEdge==1) ++corners; else ++straight;
                    }
                    require(straight==3 && corners==1,"Boundary missing connected run or corner");
                }
            } else if(scene==9 || scene==10 || scene==11) {
                require(scene==9?types.count(304):types.empty(),"Equipment fixture contains the wrong props");
                preview.reviewAnimation(world,"walk",.5f);
                preview.reviewOutfit(world,"plate");
                require(std::string(world.playerAnimation(900000))=="walk","Review clip override ignored");
                auto rendered=world.extract(camera);
                require(scene==9?!rendered.mirrors.empty() && rendered.mirrors.size()<=2:rendered.mirrors.empty(),"Visible mirror budget invalid");
                size_t avatars=0;
                for(const auto& draw:rendered.draws)if(draw.object>=900000 && draw.object<900050) {
                    ++avatars;require(draw.reflectionOnly==(scene==9),"Local avatar leaked into first-person view");
                }
                require(avatars>=(scene==10?50u:1u),"Equipment fixture lost avatars");
                if(scene==10) {
                    std::set<yonder::EntityId> visible;
                    for(const auto& draw:rendered.draws)if(draw.object>=900000 && draw.object<900050) {
                        const auto relative=glm::vec3(draw.position-camera.position)+glm::vec3(0,.85f,0);
                        const auto clip=camera.viewProjection()*glm::vec4(relative,1);
                        if(clip.w>0 && std::abs(clip.x)<clip.w && std::abs(clip.y)<clip.w)visible.insert(draw.object);
                    }
                    require(visible.size()==50,"Density camera must face all fifty avatars");
                }
                if(scene==11) {
                    preview.reviewOutfit(world,"fitted");
                    for(float time:{0.f,2.f,4.f}) {
                        preview.reviewAnimation(world,"swim",time);
                        require(world.frameReviewAvatar(camera,900000),"Cannot frame imported avatar");
                        const auto framed=world.extract(camera);
                        for(const auto& draw:framed.draws)if(draw.object==900000 && draw.pose) {
                            for(const auto index:draw.mesh->indices) {
                                const auto& v=draw.mesh->vertices[index];glm::vec4 p{0};
                                for(int j=0;j<4;++j)if(v.weights[j]>0)
                                    p+=(*draw.pose)[v.joints[j]]*glm::vec4(v.position,1)*v.weights[j];
                                const auto relative=glm::vec3(draw.position-camera.position)+draw.rotation*glm::vec3(p);
                                const auto clip=camera.viewProjection()*glm::vec4(relative,1);
                                require(clip.w>0 && std::abs(clip.x)<clip.w && std::abs(clip.y)<clip.w,
                                        "Root motion moved an equipped vertex outside the review frame");
                            }
                        }
                    }
                }
                camera.position.x+=100;
                require(world.extract(camera).mirrors.empty(),"Distant mirrors still rendered reflections");
            } else if(scene==24) {
                require(types==std::set<int>({123,222,425})&&preview.exhibits_.size()==3,"Garden time fixture lost a display");
            } else if(scene==23) {
                require(types==std::set<int>({123,459,461,455})&&preview.exhibits_.size()==6,"Vase scene lost its ground or surface examples");
            } else if(scene==22) {
                require(types==std::set<int>({123,455}),"Table craft scene added standalone objects or unexpected furnishings");
            } else if(scene==21) {
                require(types==std::set<int>({123,455,461}),"Garden display added standalone crafts or unexpected furnishings");
            } else if(scene==20) {
                require(types==std::set<int>({123,124,404,454}),"Meal scene added standalone foods or unexpected furnishings");
                require(preview.restAvatarCount_==2 && preview.focusGroups_.size()==4,"Meal scene is missing associated dining guests");
            } else if(scene==19) {
                require(preview.restAvatarCount_==3,"Courtyard needs two seated guests and one sleeper");
                for(int n=0;n<3;++n) {
                    const auto rest=world.restState(900000+n);
                    require(rest && rest->mode==(n<2?1:2),"Courtyard guest lost its rest state");
                }
                const auto table=std::find_if(preview.exhibits_.begin(),preview.exhibits_.end(),
                    [](const auto& e){return int(e.item.type)==454;});
                require(table!=preview.exhibits_.end() && table->item.renderParts.size()==7 && table->item.lightSeconds==0,
                        "Courtyard table must own six actual surface props");
                std::set<yonder::EntityId> children;std::set<unsigned> slots;unsigned cups=0,lamps=0;
                for(size_t n=1;n<table->item.renderParts.size();++n) {
                    const auto& p=table->item.renderParts[n];
                    require(p.targetKind==12 && p.expectedChild && children.insert(p.expectedChild).second && slots.insert(p.targetX).second,
                            "Courtyard surface lost child or slot identity");
                    require(std::abs(p.y-.7952f)<1e-5f,"Courtyard prop misses server support height");
                    require(p.targetX==0?(p.x==0 && p.z==0):std::abs(std::abs(p.x)-.5544f)<1e-5f,
                            "Courtyard prop uses an unauthored surface anchor");
                    if(p.type==445)++cups;
                    if(p.type==484||p.type==492){++lamps;require(p.lightSeconds>0,"Courtyard surface lamp has no independent fuel");}
                    else require(p.lightSeconds==0,"Unlit surface prop was given fake light");
                }
                require(cups==2 && lamps==2 && slots==std::set<unsigned>({0,1,2,3,4,7}),"Courtyard table setting changed");
                preview.tick(world,camera,.1f);
                const auto rendered=world.extract(camera);std::set<yonder::EntityId> visitors;unsigned tableParts=0,flames=0;
                for(const auto& draw:rendered.draws) {
                    if(draw.object>=900000 && draw.object<900003){visitors.insert(draw.object);require(bool(draw.pose),"Courtyard visitor is not skinned");}
                    if(draw.object==table->item.id)++tableParts;
                    if(draw.flags&yonder::graphics::Flame)++flames;
                    require(!children.count(draw.object),"Surface child became a duplicate standalone world item");
                }
                require(visitors.size()==3 && tableParts==7,"Courtyard render lost people or table props");
                require(flames==5 && rendered.lights.size()>=3,"Courtyard lost independently lit lamps or hearth");
            } else if(scene==18) {
                for(const char* label:{"chair","bench","bed","sleeping mat"}) {
                    require(preview.inspect(camera,label),"Cannot inspect rest support");
                    auto rendered=world.extract(camera);preview.appendScene(rendered);
                    std::set<yonder::EntityId> actors;
                    const auto support=preview.exhibits_[preview.selected_].item.id;
                    for(const auto& draw:rendered.draws) {
                        if(draw.object>=10000 && draw.object<10000+preview.exhibits_.size())
                            require(draw.object==support,"Rest inspection retained unrelated furniture");
                        if(draw.object>=900000 && draw.object<900017) {
                            actors.insert(draw.object);
                            require(preview.restSupports_.at(draw.object)==support,"Rest inspection retained unrelated avatars");
                        }
                    }
                    require(actors.size()==(std::string(label)=="bench"?2u:1u),"Focused furnishing lost its seated or sleeping visitors");
                }
            } else if(scene==17) {
                for(int type=483;type<=499;++type)require(types.count(type),"Courtyard missing a craftable item");
                for(const auto& e:preview.exhibits_) {
                    const auto type=uint16_t(e.item.type);
                    if(type==483 || type==484 || type==492 || type==493)
                        require(e.item.lightSeconds>0,"Courtyard lamp or hearth has no finite light fixture");
                    if(type==490)require(e.item.renderParts.size()==2&&e.item.renderParts[0].type==490&&
                        e.item.renderParts[1].y==.45f,"Courtyard planter lost its separate flower fixture");
                }
                require(preview.inspect(camera,"unlit:clay lamp"),"Cannot inspect unlit new lamps");
                preview.tick(world,camera,.016f);
                require(preview.exhibits_[preview.selected_].item.lightSeconds==0,"Unlit lamp preview retained fire");
            } else if(scene==16) {
                for(int type=465;type<=482;++type)require(types.count(type),"Trail camp missing a craftable item");
                auto handDraws=[&]() {
                    preview.tick(world,camera,.016f);
                    auto rendered=world.extract(camera);
                    std::vector<yonder::graphics::Draw> hands;
                    for(const auto& draw:rendered.draws)
                        if((draw.flags&yonder::graphics::ViewModel)&&!(draw.flags&(yonder::graphics::Sky|yonder::graphics::Rain)))hands.push_back(draw);
                    return hands;
                };
                require(preview.inspect(camera,"offhand:metal buckler"),"Cannot select offhand buckler");
                require(preview.offHandPreview_&&!preview.heldPreview_&&preview.refreshPanelCollapse_,
                    "Offhand capture must select one hand and collapse its obstructing panel");
                require(camera.position.y>=1.65&&std::abs(camera.pitch+.10f)<1e-5f,
                    "Offhand inspection must use a standing view above terrain");
                auto hands=handDraws();
                require(hands.size()==1&&hands[0].scale==glm::vec3(.7f)&&hands[0].mesh->maximum.x<.211f&&
                    hands[0].mesh->maximum.y<.081f,"Offhand preview rendered fallback shield or duplicate held item");
                const auto selected=preview.selected_;
                require(!preview.inspect(camera,"offhand:missing item")&&preview.selected_==selected&&preview.offHandPreview_,
                    "Failed inspection changed offhand state");
                require(preview.inspect(camera,"held:quarterstaff")&&preview.heldPreview_&&!preview.offHandPreview_,
                    "Held prefix did not replace offhand inspection");
                require(camera.position.y>=1.65&&std::abs(camera.pitch+.10f)<1e-5f,
                    "Held inspection must use a standing view above terrain");
                hands=handDraws();
                require(hands.size()==1&&hands[0].mesh->maximum.y>1.79f&&hands[0].mesh->maximum.y<1.81f,
                    "Held quarterstaff mesh missing");
                require(preview.inspect(camera,"held:metal spear"),"Cannot select held metal spear");
                hands=handDraws();
                require(hands.size()==1&&hands[0].mesh->maximum.y>2.04f&&hands[0].mesh->maximum.y<2.06f,
                    "Held metal spear mesh missing");
                require(preview.inspect(camera,"metal buckler")&&!preview.heldPreview_&&!preview.offHandPreview_,
                    "Ordinary focus did not clear hand preview");
                require(handDraws().empty(),"Ordinary focus retained a combat offhand model");
                require(preview.inspect(camera,"offhand:metal buckler"),"Cannot restore offhand preview");
                require(handDraws().size()==1,"Restored offhand model missing before scene reset");
            } else if(scene==15) {
                for(int type=441;type<=464;++type)require(types.count(type),"Homestead missing a furnishing");
                require(preview.inspect(camera,"market canopy"),"Cannot focus new furnishings");
            } else if(scene==13) {
                for(int type=404;type<=415;++type)require(types.count(type),"Primitive camp missing an asset");
                preview.roofs_=false;auto scene=world.extract(camera);preview.appendScene(scene);
                for(const auto& e:preview.exhibits_)if(int(e.item.type)==415)
                    for(const auto& draw:scene.draws)require(draw.object!=e.item.id,"Camp roof toggle did not hide roof");
                preview.roofs_=true;
            } else if(scene==12) {
                require(preview.exhibits_.size()==30,"Goldsmithing variants missing");
                for(int type=326;type<=337;++type)require(types.count(type),"Goldsmithing asset missing");
                for(const auto& e:preview.exhibits_) {
                    const int type=int(e.item.type);
                    const size_t sockets=type==333 || type==337?5:type==334 || type==335?3:type>=330?1:0;
                    require(e.item.renderParts.size()==1+sockets,"Goldsmithing preview lost settings");
                }
            } else if(scene==6) {
                for(int type=198;type<=233;++type) require(types.count(type),"Gardening kit missing asset");
            } else if(scene==8) {
                for(int type: {212,213,214,215,216,217,218,219,220,221,224,226,227,240})
                    require(types.count(type),"Complete garden missing planting or furnishing");
            } else if(scene==3 || scene==7) {
                std::map<int,std::set<float>> stages;
                for(const auto &e:preview.exhibits_) if(!e.item.renderParts.empty())
                    stages[int(e.item.type)].insert(e.item.renderParts[0].sy);
                const std::vector<int> crops=scene==7 ? std::vector<int>{198,199,200,201,202,203,204,205}
                                                     : std::vector<int>{97,100,103,106,109,112,115,118};
                for(int type: crops)
                    require(stages[type]==std::set<float>({.15f,.4f,.7f,1.f}),"Crop missing a growth stage");
            } else {
                for(int type: {77,78,79,80,83,93,123,127,133}) require(types.count(type),"Building fixture missing asset");
                int perimeter=0, floors=0, modularRoofs=0;
                for(const auto &e:preview.exhibits_) {
                    const int type=int(e.item.type);
                    if(type>=77 && type<=83) ++perimeter;
                    if(type==93) ++floors;
                    if(type==86 || type==87) {
                        ++modularRoofs;
                        const auto &part=e.item.renderParts.at(0);
                        require(part.sy==.05f && part.sz==25.f,"Roof fixture changed server placement scales");
                    }

                }
                require(perimeter==20 && floors==8 && modularRoofs==4,"Incomplete house or adjoining roof fixture");
                require(preview.roofDraws_.size()==2,"Missing complete house roofs");
                yonder::graphics::Scene rendered;
                preview.appendScene(rendered);
                require(rendered.draws.size()==2,"Visible roofs absent from scene");
                preview.roofs_=false;
                rendered.draws.clear(); preview.appendScene(rendered);
                require(rendered.draws.empty(),"Hidden roofs remain in scene");
                preview.roofs_=true;
                for(const auto &draw:preview.roofDraws_) {
                    const auto &mesh=*draw.mesh;
                    require(mesh.minimum.x<-4 && mesh.maximum.x>4,"Roof missing eaves");
                    require(mesh.maximum.y>2 && mesh.minimum.y>=-.2f,"Invalid pitched roof silhouette");
                    for(float x:{-3.9f,0.f,3.9f}) {
                        yonder::graphics::Ray ray; ray.origin={x,10,0}; ray.direction={0,-1,0};
                        float distance=0;
                        require(yonder::graphics::intersect(mesh,ray,0,20,distance),"Roof shell has a hole");
                        ray.origin={x,-1,0}; ray.direction={0,1,0};
                        require(yonder::graphics::intersect(mesh,ray,0,20,distance),"Roof missing ceiling");
                    }
                }
            }
        }
        piles(world,camera,preview);
        animals(world,camera,preview);
        rotatedFurniture(world,camera,preview);
        sharedMeals(world,camera,preview);
        gardenDisplays(world,camera,preview);
        tableCrafts(world,camera,preview);
        turnTableChildren(world,camera,preview);
        vaseDisplays(world,camera,preview);
        gardenTime(world,camera,preview);
        require(yonder::mineMineralTint(4,1,1)==std::array<float,3>{1,1,1},"Ordinary rock was tinted");
        for(int mineral: {23,139,140,141,142,143,28})
            require(yonder::mineMineralTint(mineral,1,1)!=std::array<float,3>{1,1,1},"Deposit has no visible tint");
        while(!world.assetsReady()) { world.tick(.016f); std::this_thread::yield(); }
        camera.position={101, -2, -92}; camera.yaw=.4f; camera.pitch=-.3f;
        preview.hour_=19; preview.lamp_=false; preview.selected_=2;
        const auto count=preview.exhibits_.size();
        preview.reload(world,camera);
        while(!world.assetsReady()) { world.tick(.016f); std::this_thread::yield(); }
        require(camera.position==glm::dvec3(101,-2,-92) && camera.yaw==.4f && camera.pitch==-.3f,"Reload moved camera");
        require(preview.hour_==19 && !preview.lamp_,"Reload changed lighting");
        require(preview.selected_==2,"Reload lost selected asset");
        require(preview.furnitureTurns_==3,"Reload lost the selected furniture rotation");
        require(preview.exhibits_.size()==count,"Reload duplicated or lost exhibits");
    }
};
int main() {
    try { AssetPreviewCheck::run(); std::cout<<"Asset preview fixtures and reload passed\n"; }
    catch(const std::exception &e) { std::cerr<<e.what()<<'\n'; return 1; }
}
