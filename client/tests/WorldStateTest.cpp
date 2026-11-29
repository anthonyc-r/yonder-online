#include "WorldView.h"
#include "ItemMeshes.h"
#include "ExpansionVisuals.h"
#include "LightSources.h"
#include <chrono>
#include <thread>
#include <iostream>
#include <stdexcept>
#include <set>
#include <filesystem>
using namespace yonder;
void require(bool v, const char *message) {
    if (!v)
        throw std::runtime_error(message);
}
// Inspect both cached sectors and residency-dependent streamed fallbacks.
std::vector<graphics::Draw> terrainDraws(graphics::Scene scene) {
    for (const auto& page : scene.staticPages)
        scene.draws.insert(scene.draws.end(), page->draws.begin(), page->draws.end());
    return scene.draws;
}
namespace yonder {
struct RopeVisualCheck {
    static void run() {
        // Independent float32 evaluations of the Slang fields. Tolerance also
        // covers the shader's multiply/add contraction on different GPUs.
        require(std::abs(terrain_relief::noise({1.25f,-3.5f})-.2915323973f)<.00005f &&
            std::abs(terrain_relief::noise({50,-50})-.0781791210f)<.00005f,
            "CPU terrain noise disagrees with shader reference values");
        require(std::abs(terrain_relief::rockField({1.25f,40,-3.5f})+.17311433f)<.00005f &&
            std::abs(terrain_relief::rockField({50,68.75f,-50})+.01516957f)<.00005f,
            "CPU rock displacement disagrees with shader reference values");
        WorldView world;world.init();
        ZoneSnapshot snapshot;snapshot.width=snapshot.height=32;snapshot.chunkSize=32;snapshot.waterHeight=-100;
        world.applySnapshot(snapshot);
        ChunkData chunk;chunk.tileW=chunk.tileH=32;
        for(int y=0;y<33;++y)for(int x=0;x<33;++x)chunk.corners.push_back({1000-x*25,Material::Rock});
        world.applyChunk(chunk);
        GroundItem rope;rope.id=53999;rope.type=ItemType(539);rope.tileX=rope.tileY=12;rope.ox=rope.oy=.5f;
        RenderPart part;part.type=539;part.y=.04f;part.sy=10.6f;part.sz=16.96f;part.yaw=-1.570796327f;part.targetKind=4;
        rope.renderParts={part};world.spawnItem(rope);
        for(int i=0;i<4;++i)world.tick(.016f);
        world.assets_["primitive_539"]=primitiveItemMesh(539);
        for(auto& [key,resident]:world.chunks_) {resident.groundcover.reset();resident.decorationTiles.clear();}
        graphics::Camera camera;camera.position={55,70,-40};world.extract(camera);
        const auto physical=world.terrainY(14,12.5f);
        const auto& item=world.items_.at(rope.id);
        const auto draws=world.itemDraws(item);
        const auto cache=item.ropeVisual;
        require(draws.size()==1 && cache->segments.size()>200 && cache->segments.size()<=512,
                "Rock rope lost its joined mesh or escaped its bounded geometry budget");
        const auto& terrain=*world.visibleTerrainPage(world.key(0,0));
        const auto near=terrain_relief::sample(terrain,{14,12},{.25f,.5f},{57,-50},-10);
        const auto rebased=terrain_relief::sample(terrain,{14,12},{.25f,.5f},{57+512,-50+512},-10);
        require(glm::length(near.rock-rebased.rock)<.000001f && std::abs(near.soil-rebased.soil)<.000001f,
                "CPU relief changed across a renderer origin rebase");
        require(near.point(camera.position,false)==near.ground,"Disabling surface effects retained rope relief");
        auto settled=terrain;settled.words[graphics::terrainTileWord(14,12)]|=512u;
        const auto flat=terrain_relief::sample(settled,{14,12},{.25f,.5f},{57,-50},-10);
        require(flat.rock==glm::vec3(0) && flat.soil==0,"Settled ground retained cosmetic rope displacement");
        auto surfaceHeight=[&](glm::dvec3 p) {
            glm::dvec2 uv(p.x,p.z);
            for(int i=0;i<6;++i) {
                const auto q=world.ropeSurface(uv).point(camera.position,true);
                uv+=glm::dvec2(p.x-q.x,p.z-q.z);
            }
            return world.ropeSurface(uv).point(camera.position,true).y;
        };
        auto worldVertex=[](const graphics::Draw& draw,const graphics::Vertex& vertex) {
            return draw.position+glm::dvec3(draw.rotation*(vertex.position*draw.scale));
        };
        const auto& tube=draws.front();
        const auto& mesh=*tube.mesh;
        const size_t rings=cache->segments.size()+1;
        require(mesh.vertices.size()==rings*13+28 && mesh.indices.size()==cache->segments.size()*72+72,
                "Joined rope inserted caps between its bend rings");
        double clearance=100,maximumOffset=0;
        bool pickedInset=false;
        // Test the actual joined tube's vertices, edges and triangle interiors,
        // rather than treating it as independent cylinder instances.
        for(size_t i=0;i<mesh.indices.size();i+=3) {
            const auto a=worldVertex(tube,mesh.vertices[mesh.indices[i]]);
            const auto b=worldVertex(tube,mesh.vertices[mesh.indices[i+1]]);
            const auto c=worldVertex(tube,mesh.vertices[mesh.indices[i+2]]);
            for(const auto p:{a,b,c,(a+b)*.5,(b+c)*.5,(c+a)*.5,(a+b+c)/3.})
                clearance=std::min(clearance,p.y-surfaceHeight(p));
        }
        for(size_t i=0;i<rings;++i) {
            glm::dvec3 middle(0);
            for(size_t side=0;side<12;++side)middle+=worldVertex(tube,mesh.vertices[i*13+side])/12.;
            maximumOffset=std::max(maximumOffset,std::abs(middle.y-world.terrainY(float(middle.x/4),float(-middle.z/4))));
            const auto& seamA=mesh.vertices[i*13];const auto& seamB=mesh.vertices[i*13+12];
            require(glm::length(seamA.position-seamB.position)<.000001f &&
                glm::length(seamA.normal-seamB.normal)<.000001f && seamA.uv.x==0 && seamB.uv.x==1,
                "Rope texture seam has different positions or lighting normals");
            if(i%23==0 || (!pickedInset && middle.y<world.terrainY(float(middle.x/4),float(-middle.z/4)))) {
                const auto normal=glm::normalize(glm::vec3(.625f,1,0));
                const auto picked=world.pick({middle+glm::dvec3(normal*.5f),-normal},float(middle.x/4),float(-middle.z/4));
                require(picked.kind==WorldPick::Kind::Item && picked.id==rope.id,
                        "Displaced rope could not be selected on its visible rock facet");
                pickedInset|=middle.y<world.terrainY(float(middle.x/4),float(-middle.z/4));
            }
        }
        std::cout<<"Rock rope minimum tube clearance "<<clearance<<" m, maximum displacement "<<maximumOffset<<" m\n";
        require(clearance>.001,"A rendered rope tube still cuts through a rock facet");
        require(maximumOffset>.1 && pickedInset,"Rock fixture did not exercise raised and inset facets");
        require(world.terrainY(14,12.5f)==physical,"Cosmetic rope relief changed physical movement terrain");
        camera.position.x+=.5;world.extract(camera);
        require(item.ropeVisual==cache,"Camera movement resampled the rope's static noise field");
        require(cache->draws.front().mesh==tube.mesh,"Constant relief rebuilt the joined rope mesh");
        const auto* samples=cache->points.data();
        camera.position.x+=80;world.extract(camera);
        require(item.ropeVisual==cache && cache->points.data()==samples,"Distance fade rebuilt static rope samples");
        const auto& faded=cache->draws.front();
        require(glm::length(worldVertex(faded,faded.mesh->vertices[1300])-worldVertex(tube,mesh.vertices[1300]))>.005,
                "Rope did not follow the terrain's camera-distance relief fade");
        require(faded.mesh->vertices.size()==mesh.vertices.size(),"Relief fade changed rope topology");
        for(size_t i=0;i<mesh.vertices.size();++i)
            require(faded.mesh->vertices[i].uv==mesh.vertices[i].uv,"Camera fade slid the fibre texture along the rope");
        auto& resident=world.chunks_.at(world.key(0,0));
        auto changed=std::make_shared<graphics::TerrainPage>(*resident.page);
        changed->revision++;
        resident.surfacePage=changed;
        world.extract(camera);
        require(item.ropeVisual!=cache,"Replacing a local visual terrain page left stale rope geometry");
        // Separate server descriptors share one joined ring and one texture
        // phase, while retaining their own context target part indices.
        part.sy*=.5f;part.sz*=.5f;
        auto second=part;second.x=part.sz;second.y-=part.sy;
        rope.renderParts={part,second};world.spawnItem(rope);
        camera.position={55,70,-40};world.extract(camera);
        const auto joined=world.itemDraws(world.items_.at(rope.id));
        require(joined.size()==1,"Joined rope created a renderer batch for every descriptor");
        const float joint=std::hypot(part.sy,part.sz)/.12f;
        std::set<uint32_t> shared;
        for(size_t i=0;i<joined[0].mesh->vertices.size();++i)
            if(std::abs(joined[0].mesh->vertices[i].uv.y-joint)<.001f)shared.insert(uint32_t(i));
        require(shared.size()==13,"An internal server descriptor joint duplicated its ring or retained an end cap");
        const auto& parts=world.items_.at(rope.id).ropeVisual->triangleParts;
        require(parts.size()*3==joined[0].mesh->indices.size(),"Rope triangle context mapping is incomplete");
        std::set<uint32_t> touching;
        for(size_t i=0;i<joined[0].mesh->indices.size();++i)
            if(shared.count(joined[0].mesh->indices[i]))touching.insert(parts[i/3]);
        require(touching==std::set<uint32_t>({0,1}),"Both descriptor surfaces do not share the same joined ring");
        world.shutdown();
    }
};
struct GroundPileCheck {
    static void run(WorldView& world, const graphics::Camera& camera) {
        const auto before=world.items_.size();
        GroundItem summary;summary.id=53001;summary.tileX=summary.tileY=6;summary.pileCount=1000;
        world.spawnItem(summary);
        require(world.items_.size()==before+1,"Pile allocated member world objects");
        const auto& cached=world.items_.at(summary.id);
        require(cached.meshes.empty() && cached.parts.empty() && cached.felledDraws.empty(),
                "Pile summary built an individual item mesh");
        auto scene=world.extract(camera);
        require(std::count_if(scene.draws.begin(),scene.draws.end(),[](const auto& d){return d.object==53001;})==1,
                "Summary without member rows did not render one pile");
        const graphics::Ray ray{{26,10,-26},{0,-1,0}};
        auto picked=world.pick(ray,6.5f,6.5f);
        require(picked.kind==WorldPick::Kind::Pile && picked.id==summary.id,"Summary lost its pile target");
        summary.pileCount=999;world.spawnItem(summary);
        require(world.items_.size()==before+1 && world.items_.at(summary.id).meshes.empty(),
                "Pile count update allocated extra objects or meshes");
        // Server breakup replaces the anchor and supplies the other two rows.
        summary.pileCount=0;summary.pileEligible=true;world.spawnItem(summary);
        for(EntityId id=53002;id<=53003;++id) {summary.id=id;world.spawnItem(summary);}
        require(world.items_.size()==before+3,"Breakup did not restore three real items");
        require(world.pick(ray,6.5f,6.5f).kind!=WorldPick::Kind::Pile,"Breakup retained a summary target");
        for(EntityId id=53001;id<=53003;++id)world.removeItem(id);
        require(world.items_.size()==before,"Pile scenery removal leaked objects");
    }
};
struct GroundDecorationCheck {
    static void run(WorldView& world) {
        auto& chunk = world.chunks_.at(world.key(0,0));
        require(chunk.groundcover && !chunk.decorationTiles.empty(), "Missing decoration fixture");
        const auto tile = chunk.decorationTiles.find(world.key(12,12));
        require(tile != chunk.decorationTiles.end(), "Missing plant tile");
        const auto slot = tile->second.front();
        const auto& draw = chunk.groundcover->draws[slot];
        const auto original = chunk.groundcover;
        const float px = float(draw.position.x/4), py = float(-draw.position.z/4);
        GroundDecoration plant{12,12,slot,false,true};
        const auto& mesh = *draw.mesh;
        const glm::vec3 point = (mesh.vertices[mesh.indices[0]].position + mesh.vertices[mesh.indices[1]].position +
                                mesh.vertices[mesh.indices[2]].position)/3.f;
        const auto surface = draw.position+glm::dvec3(draw.rotation*(point*draw.scale));
        graphics::Ray ray{surface+glm::dvec3(0,.8,0),{0,-1,0}};
        WorldPick picked;
        world.pickDecoration(ray,px,py,picked,1.f);
        require(picked.decoration.valid && picked.kind==WorldPick::Kind::Tile && picked.x==12 && picked.y==12,
                "Visible decoration did not retain its underlying tile target");
        const auto pickStarted=std::chrono::steady_clock::now();
        for(int i=0;i<500;++i) {WorldPick sample;world.pickDecoration(ray,px,py,sample,1.f);}
        std::cout << "Decoration pick mean: " << std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-pickStarted).count()/500 << " ms\n";
        require(!world.kickDecoration(plant,px+2,py,1,0), "Distant decoration could be kicked");
        require(!world.kickDecoration(plant,px,py,-5,0), "Underground player kicked a surface plant");
        require(world.kickDecoration(plant,px,py,1,.4f), "Nearby plant could not be kicked");
        require(chunk.groundcover == original && chunk.kickedGroundcover &&
            chunk.kickedGroundcover->draws.size()+2 == original->draws.size(), "Kick rebuilt or duplicated an untouched plant");
        world.tick(.08f,0);
        require(world.decorationDraw(world.decorationKicks_.back()).rotation != draw.rotation, "Plant kick did not bend");
        world.tick(1.5f,0);
        require(world.decorationKicks_.empty() && !chunk.kickedGroundcover, "Plant did not recover");
        for (int x=10; x<25; ++x) for(int y=15; y<17; ++y) {
            const auto variant=clutterVariant(x,y);
            const auto root=world.clutterStones_[variant].begin()->first;
            const float rx=x+float(root&65535u)/65535, ry=y+float(root>>16)/65535;
            GroundDecoration stone{uint16_t(x),uint16_t(y),root,true,true};
            require(world.kickDecoration(stone,rx,ry,1,0), "Nearby stone could not be kicked");
            require(world.decorationKicks_.size()<=24 && world.kickedClutter_.size()<=24, "Local kicks exceeded memory bound");
            const auto& mesh=world.kickedClutter_.at(world.key(x,y));
            require(mesh->indices.size()<world.groundClutter_[variant]->indices.size(), "Kicked stone retained a static duplicate");
        }
        world.tick(.7f,0);
        const auto& kick=world.decorationKicks_.back();
        require(glm::length(world.decorationDraw(kick).position-kick.draw.position)>1, "Stone did not move after kick");
        require(chunk.groundcover==original && !chunk.kickedGroundcover, "Stone kicks rebuilt plant pages");
        world.decorationKicks_.clear(); world.refreshKickedDecorations();
        require(world.kickedClutter_.empty(), "Decoration reset leaked override meshes");
        elevatedStones(world);
    }
    static void elevatedStones(WorldView& world) {
        constexpr int x=12,y=15;
        const auto variant=clutterVariant(x,y);
        const auto slot=world.clutterStones_[variant].begin()->first;
        const auto mesh=world.clutterStones_[variant].begin()->second;
        const auto uv=glm::vec2(slot&65535u,slot>>16)/65535.f;
        const glm::vec2 root=glm::vec2(x,y)+uv;
        const GroundDecoration stone{uint16_t(x),uint16_t(y),slot,true,true};
        // A raised patch leaves room for the kicked stone to move twice while
        // retaining the original fixture outside it. Cover never determines
        // whether a nearby kicked stone is submitted to the renderer.
        for(int tx=x-1;tx<=x+2;++tx)for(int ty=y-1;ty<=y+2;++ty)
            world.setCorner(tx,ty,480,Material::Grass);
        for(size_t material=0;material<terrainTraits.size();++material) {
            if(Material(material)==Material::Clay) continue; // Clay has no clutter.
            world.setCorner(x,y,480,Material(material));
            world.tick(.016f,0);
            require(world.decorationKicks_.empty() && world.kickedClutter_.empty(),
                "Terrain refresh retained a stale kicked stone or hid its replacement");
            graphics::Camera camera;
            camera.position={root.x*4,49.6,-root.y*4};
            auto scene=world.extract(camera);
            const auto original=std::find_if(scene.draws.begin(),scene.draws.end(),[&](const auto& d) {
                return d.mesh==world.groundClutter_[variant] && d.position==glm::dvec3(x*4,0,-y*4);
            });
            require(original!=scene.draws.end(),"Elevated terrain fixture did not render its original stone");
            const auto originalDraw=*original;
            require(world.kickDecoration(stone,root.x,root.y,48,.4f),"Elevated stone could not be kicked");
            auto shown=[&]() {
                const auto extracted=world.extract(camera);
                require(std::count_if(extracted.draws.begin(),extracted.draws.end(),[&](const auto& d) {
                    return d.mesh==mesh;
                })==1,"Kick removed the original stone without rendering its elevated replacement");
                return *std::find_if(extracted.draws.begin(),extracted.draws.end(),[&](const auto& d) {
                    return d.mesh==mesh;
                });
            };
            const auto start=shown();
            require(start.terrain==originalDraw.terrain && start.color==originalDraw.color &&
                start.flags==originalDraw.flags && start.scale==originalDraw.scale,
                "Kicked stone lost its original terrain shading or shape");
            const auto& remaining=world.kickedClutter_.at(world.key(x,y));
            require(std::none_of(remaining->vertices.begin(),remaining->vertices.end(),[&](const auto& vertex) {
                return vertex.color.a==2 && clutterRoot(vertex)==slot;
            }),"Kicked stone still appeared in the original ground clutter");
            world.tick(.7f,0);
            const auto moved=shown();
            require(glm::length(moved.position-start.position)>1,"Elevated stone disappeared instead of moving");
            const glm::vec2 movedRoot=root+glm::vec2(moved.position.x-start.position.x,
                start.position.z-moved.position.z)/4.f;
            WorldPick picked;
            world.pickDecoration({{movedRoot.x*4,48.6,-movedRoot.y*4},{0,-1,0}},movedRoot.x,movedRoot.y,picked,1.f);
            require(picked.decoration==stone,"Moved elevated stone could not be targeted again");
            require(world.kickDecoration(picked.decoration,movedRoot.x,movedRoot.y,48,.4f),
                "Moved elevated stone could not be kicked again");
            require(shown().position==moved.position,"Repeated kick reset the stone to its original position");
        }
        for(int tx=x-1;tx<=x+2;++tx)for(int ty=y-1;ty<=y+2;++ty)
            world.setCorner(tx,ty,10,Material::Grass);
        world.tick(.016f,0);
        require(world.decorationKicks_.empty() && world.kickedClutter_.empty(),
            "Restored terrain retained a stale kicked stone");
    }
};
}

int main() {
    try {
        {
            GroundItemPiles piles;
            GroundItem item;item.pileEligible=true;item.tileX=6;item.tileY=6;
            for(EntityId id=1;id<=3;++id) {item.id=id;piles.add(item);}
            require(piles.anchor(item)==0,"Three loose items must remain separate");
            item.id=4;piles.add(item);
            require(piles.anchor(item)==1,"Fourth loose item did not form a pile");
            item.id=5;item.pileEligible=false;piles.add(item);
            require(piles.anchor(item)==0,"A fixed object joined the loose-item pile");
            item.pileEligible=true;item.floorZ=.004f;
            require(piles.anchor(item)==1,"Equivalent centimetre floor heights split a pile");
            item.floorZ=.006f;
            require(piles.anchor(item)==0,"Different floor heights shared a pile");
            item.floorZ=0;item.mineCell=9;
            require(piles.anchor(item)==0,"Mine and surface items shared a pile");
            item.mineCell=0;item.tileX=7;
            require(piles.anchor(item)==0,"Adjacent tiles shared a pile");
            item.tileX=6;item.id=1;piles.remove(item);
            require(piles.anchor(item)==0,"Pile persisted below four loose items");
            item.id=5;piles.add(item);
            require(piles.anchor(item)==2,"Pile did not recover after its anchor was removed");
            piles.clear();require(piles.anchor(item)==0,"Snapshot reset retained a pile");
        }
        for(uint16_t type=404;type<=415;++type) {
            const auto mesh=primitiveItemMesh(type);
            const auto expected=expansionVisual(type);
            require(!mesh->indices.empty(),"Missing primitive camp model");
            std::string iconName=expected.name;std::replace(iconName.begin(),iconName.end(),' ','_');
            const auto icon=graphics::readTexture(std::string(YONDER_ASSET_DIR)+"/icon_"+iconName+".png");
            require(icon->width==64 && icon->height==64,"Camp icon dimensions changed");
            size_t solid=0,transparent=0;std::set<uint32_t> colours;
            for(size_t pixel=0;pixel<icon->rgba.size();pixel+=4) {
                const auto* rgba=&icon->rgba[pixel];
                if(rgba[3]>200) {++solid;colours.insert((uint32_t(rgba[0])<<16)|(uint32_t(rgba[1])<<8)|rgba[2]);}
                if(!rgba[3])++transparent;
            }
            require(solid>100 && transparent>500 && colours.size()>20,"Camp icon is empty or a flat-colour fallback");
            for(const auto& vertex:mesh->vertices)
                require(std::isfinite(vertex.position.x) && std::isfinite(vertex.position.y) &&
                    std::isfinite(vertex.position.z),"Camp model has invalid vertices");
            require(mesh->maximum.x-mesh->minimum.x>expected.x*.8f,"Camp model width too small");
            require(mesh->maximum.z-mesh->minimum.z>expected.z*.7f,"Camp model depth too small");
        }
        WorldView world;
        world.init();
        ZoneSnapshot snapshot;
        snapshot.width = 64;
        snapshot.height = 32;
        snapshot.chunkSize = 32;
        snapshot.waterHeight = -100;
        world.applySnapshot(snapshot);
        require(!world.initialViewReady(4, 4), "Loading accepted a snapshot without terrain");
        EquipmentState appearance;appearance.actor=71;appearance.life=2;appearance.revision=10;
        require(world.setEquipment(appearance),"Initial appearance rejected");
        require(!world.setEquipment(appearance),"Duplicate appearance accepted");
        appearance.revision=9;require(!world.setEquipment(appearance),"Stale appearance accepted");
        appearance.life=1;appearance.revision=999;require(!world.setEquipment(appearance),"Old-life appearance accepted");
        appearance.life=3;appearance.revision=1;require(world.setEquipment(appearance),"New-life appearance rejected");
        Incoming begin;
        begin.revision = 1;
        begin.chunk.tileW = begin.chunk.tileH = 32;
        begin.chunk.corners.resize(33 * 33, {10, Material::Grass});
        world.beginChunk(begin);
        require(world.loadedChunkCount() == 1, "chunk begin failed");
        require(!world.initialViewReady(4, 4), "Loading accepted unfinished scenery pages");
        require(std::abs(world.terrainY(4.5, 4.5) - 1) < .001, "height decode failed");
        Incoming page;
        page.revision = 1;
        page.pageLast = true;
        WorldTree tree;
        tree.id = 42;
        tree.tileX = tree.tileY = 8;
        tree.scale = 128;
        page.chunk.trees.push_back(tree);
        world.applyObjectPage(page);
        require(world.treeCount() == 1, "page not applied");
        world.unloadChunk(0, 0);
        world.applyObjectPage(page);
        world.beginChunk(begin);
        require(world.loadedChunkCount() == 0 && world.treeCount() == 0, "stale stream resurrected unloaded scenery");
        begin.revision = 2;
        world.beginChunk(begin);
        page.revision = 2;
        world.applyObjectPage(page);
        world.tick(.016f); // The old immutable page remains usable while the edit is prepared.
        world.setCorner(4, 4, 90, Material::Rock);
        require(std::abs(world.terrainY(4, 4) - 9) < .001, "edit missed authoritative corner");
        const auto loadStarted = std::chrono::steady_clock::now();
        // Detailed actor skins and wardrobe maps can take close to ten
        // seconds to decode. Allow bounded setup time on a busy test host,
        // while proceeding immediately once both background jobs are ready.
        auto deadline = loadStarted + std::chrono::seconds(30);
        graphics::Camera camera;
        camera.position = {18, 14, -18};
        bool terrainReady = false;
        do {
            world.tick(.016f);
            auto scene = world.extract(camera);
            for (const auto &d : scene.draws)
                if (d.mesh && d.mesh->vertices.size() > 10000)
                    terrainReady = true;
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        } while ((!terrainReady || !world.assetsReady()) && std::chrono::steady_clock::now() < deadline);
        require(terrainReady && world.assetsReady(), "background terrain/asset jobs failed");
        std::cout<<"World assets and terrain ready in "
                 <<std::chrono::duration<double>(std::chrono::steady_clock::now()-loadStarted).count()<<" s\n";
        require(world.initialViewReady(4, 4), "Prepared local world never became ready");
        {
            // A tower stays upright while its masonry footing follows the
            // downhill terrain, and terraforming refreshes that footing.
            GroundItem tower;tower.id=55001;tower.type=ItemType(170);
            tower.tileX=tower.tileY=20;tower.ox=tower.oy=.5f;
            RenderPart part;part.type=170;part.yaw=.35f;tower.renderParts.push_back(part);
            for(int x=18;x<=23;++x)for(int y=18;y<=23;++y)
                world.setCorner(x,y,10+(x-20)*12,Material::Grass);
            world.spawnItem(tower);
            auto draws=[&]() {
                std::vector<graphics::Draw> found;
                for(const auto& draw:world.extract(camera).draws)if(draw.object==tower.id)found.push_back(draw);
                require(found.size()==2,"Tower did not render its foundation exactly once");
                return found;
            };
            auto first=draws();const auto foundation=first[1];
            require(foundation.mesh->minimum.y<first[0].mesh->minimum.y-.5f,
                    "Sloping tower foundation does not extend below the base");
            size_t grounded=0;
            for(const auto& vertex:foundation.mesh->vertices) {
                const auto p=foundation.position+glm::dvec3(foundation.rotation*(vertex.position*foundation.scale));
                if(std::abs(p.y-world.terrainY(float(p.x/4),float(-p.z/4))+.12f)<.002f)++grounded;
            }
            require(grounded>30,"Tower foundation did not follow the terrain around its footprint");
            require(draws()[1].mesh==foundation.mesh,"Unchanged tower foundation rebuilt every frame");
            world.setCorner(19,20,-30,Material::Grass);
            require(draws()[1].mesh!=foundation.mesh,"Terrain edit left a stale tower foundation");
            world.removeItem(tower.id);
            for(int x=18;x<=23;++x)for(int y=18;y<=23;++y)world.setCorner(x,y,10,Material::Grass);
        }
        {
            GroundItem loose;loose.tileX=loose.tileY=6;loose.pileEligible=true;
            for(EntityId id=51001;id<=51005;++id) {loose.id=id;world.spawnItem(loose);}
            const auto pileDraws=[&]() {
                std::vector<graphics::Draw> out;
                for(const auto& draw:world.extract(camera).draws)
                    if(draw.object>=51001 && draw.object<=51005) out.push_back(draw);
                return out;
            };
            auto draws=pileDraws();
            require(draws.size()==1 && draws[0].object==51001,"Pile did not replace individual item draws");
            require(draws[0].mesh->maximum.x-draws[0].mesh->minimum.x>1.1f,"Pile is too small to distinguish");
            const auto mesh=draws[0].mesh;
            const auto rotation=draws[0].rotation;
            require(mesh->indices.size()/3<=3000 && mesh->bones.empty() && mesh->animations.empty(),
                "Pile exceeded its static mesh budget");
            require(std::abs(mesh->minimum.y)<.01f && mesh->maximum.y<=1.f &&
                mesh->maximum.x-mesh->minimum.x<=1.8f && mesh->maximum.z-mesh->minimum.z<=1.6f,
                "Pile lost its ground pivot or compact tile footprint");
            if(std::filesystem::exists(std::string(YONDER_ASSET_DIR)+"/item_pile.yms")) {
                for(const auto& texture:{mesh->material.albedo,mesh->material.normal,mesh->material.orm})
                    require(texture && texture->width<=512 && texture->height<=512,
                        "Imported pile lost a texture or exceeded its atlas budget");
                require(mesh->material.albedo->srgb && !mesh->material.normal->srgb && !mesh->material.orm->srgb,
                    "Pile textures use incorrect colour spaces");
            }
            const graphics::Ray ray{{26,10,-26},{0,-1,0}};
            auto pick=world.pick(ray,6.5f,6.5f);
            require(pick.kind==WorldPick::Kind::Pile && pick.id==51001 && pick.label=="Pile of items",
                "Visible pile did not expose its dedicated context target");
            GroundItem table;table.id=51006;table.type=ItemType(123);
            table.tileX=table.tileY=6;table.ox=table.oy=.85f;table.pileEligible=false;
            world.spawnItem(table);
            const auto withTable=world.extract(camera);
            require(std::any_of(withTable.draws.begin(),withTable.draws.end(),[](const auto& draw){return draw.object==51006;}),
                "Table sharing a resource pile's tile disappeared");
            const auto tablePick=world.pick({{27.4,10,-27.4},{0,-1,0}},6.5f,6.5f);
            require(tablePick.id==51006 && tablePick.kind==WorldPick::Kind::Item,
                "Table sharing a resource pile's tile lost its independent target");
            world.removeItem(51006);
            world.removeItem(51001);
            draws=pileDraws();
            require(draws.size()==1 && draws[0].object==51002,"Removing pile anchor left stale rendering");
            require(draws[0].mesh==mesh && draws[0].rotation==rotation,
                "Removing the pile anchor changed its shared mesh or orientation");
            world.removeItem(51002);
            require(pileDraws().size()==3,"Pile did not reveal its last three loose items");
            require(world.pick(ray,6.5f,6.5f).kind!=WorldPick::Kind::Pile,"Dissolved pile remained pickable");
            loose.id=51003;loose.tileX=7;world.spawnItem(loose);
            loose.id=51002;loose.tileX=6;world.spawnItem(loose);
            require(pileDraws().size()==4,"Moving a member left it in the old tile's pile");
            loose.id=51003;loose.tileX=6;world.spawnItem(loose);
            require(pileDraws().size()==1,"Returning a member did not restore the pile");
            loose.pileEligible=false;world.spawnItem(loose);
            require(pileDraws().size()==4,"Eligibility update did not remove a member from the pile");
            for(EntityId id=51001;id<=51005;++id)world.removeItem(id);
        }
        RopeVisualCheck::run();
        GroundPileCheck::run(world,camera);
        GroundDecorationCheck::run(world);
        {
            const auto mesh=primitiveItemMesh(539);
            require(!mesh->indices.empty() && mesh->indices.size()/3<100,
                    "Rappel line has no rope geometry or exceeds its segment budget");
            for(const auto& vertex:mesh->vertices)
                require(std::isfinite(vertex.position.x) && std::isfinite(vertex.position.y) &&
                    std::isfinite(vertex.position.z) && std::abs(glm::length(vertex.normal)-1)<.001f,
                    "Rappel line contains invalid geometry");
            GroundItem rope;rope.id=53900;rope.type=ItemType(539);rope.tileX=rope.tileY=12;
            rope.ox=rope.oy=.5f;
            for(int direction=0;direction<4;++direction) for(const auto delta:
                {glm::vec2(16,12),glm::vec2(20,0),glm::vec2(0,20)}) {
                RenderPart part;part.type=539;part.y=25;part.sx=1;part.sy=delta.x;part.sz=delta.y;
                part.yaw=direction*1.570796327f;part.targetKind=4;
                rope.renderParts={part};world.spawnItem(rope);
                std::vector<graphics::Draw> draws;
                for(const auto& draw:world.extract(camera).draws)if(draw.object==rope.id)draws.push_back(draw);
                require(draws.size()==1,"A flat or vertical rope segment was hidden");
                const auto& draw=draws.front();
                const auto expected=glm::angleAxis(-part.yaw,glm::vec3(0,1,0))*glm::vec3(0,-delta.x,delta.y);
                const auto endpoint=draw.rotation*glm::vec3(0,draw.scale.y,0);
                require(glm::length(endpoint-expected)<.001f,"Rope endpoint did not match its cardinal descriptor");
                require(draw.scale.x==1 && draw.scale.z==1,"Long rope segments stretched their thickness");
                glm::vec3 low(std::numeric_limits<float>::max()),high(-std::numeric_limits<float>::max());
                for(int corner=0;corner<8;++corner) {
                    const auto p=glm::vec3(corner&1?draw.mesh->maximum.x:draw.mesh->minimum.x,
                        corner&2?draw.mesh->maximum.y:draw.mesh->minimum.y,
                        corner&4?draw.mesh->maximum.z:draw.mesh->minimum.z);
                    const auto transformed=draw.rotation*(p*draw.scale);
                    low=glm::min(low,transformed);high=glm::max(high,transformed);
                }
                require(glm::all(glm::lessThanEqual(low,expected+glm::vec3(.001f))) &&
                    glm::all(glm::greaterThanEqual(high,expected-glm::vec3(.001f))),
                    "Rope draw bounds excluded the far endpoint");
                const auto side=glm::angleAxis(-part.yaw,glm::vec3(0,1,0))*glm::vec3(1,0,0);
                for(float fraction:{.05f,.5f,.95f}) {
                    const auto point=draw.position+glm::dvec3(endpoint*fraction);
                    const auto hit=world.pick({point+glm::dvec3(side*.5f),-side},point.x/4,-point.z/4);
                    require(hit.kind==WorldPick::Kind::Item && hit.id==rope.id && hit.itemType==ItemType(539),
                            "Rappel line could not be selected along its full length");
                }
            }
            // Adjacent segments remain one context target across a changing slope.
            RenderPart first;first.type=539;first.y=25;first.sy=8;first.sz=6;first.targetKind=4;
            auto second=first;second.y-=8;second.z=-6;second.sy=6;second.sz=8;
            rope.renderParts={first,second};world.spawnItem(rope);
            size_t segments=0;
            for(const auto& draw:world.extract(camera).draws)if(draw.object==rope.id) {
                ++segments;
                const auto& part=rope.renderParts.at(draw.objectPart);
                const glm::dvec3 anchor{(rope.tileX+rope.ox)*4,
                    world.terrainY(rope.tileX+rope.ox,rope.tileY+rope.oy),-(rope.tileY+rope.oy)*4};
                require(glm::length(draw.position-anchor-glm::dvec3(part.x,part.y,-part.z))<.001,
                        "Rappel polyline segment lost its ground-relative origin offset");
                const auto middle=draw.position+glm::dvec3(draw.rotation*glm::vec3(0,draw.scale.y*.5f,0));
                const auto hit=world.pick({middle+glm::dvec3(.5,0,0),{-1,0,0}},middle.x/4,-middle.z/4);
                require(hit.kind==WorldPick::Kind::Item && hit.id==rope.id,
                        "Offset rope segment did not retain its owning context target");
            }
            require(segments==1,"Rappel polyline did not share one renderer batch");
            // A combined mesh still routes an exact hit to its original
            // descriptor instead of always using the first part's context.
            first.targetKind=1;first.targetX=3;first.targetY=4;
            second.targetKind=2;second.targetX=7;second.targetY=8;
            rope.renderParts={first,second};world.spawnItem(rope);world.extract(camera);
            for(const auto& part:rope.renderParts) {
                const glm::dvec3 anchor{(rope.tileX+rope.ox)*4,
                    world.terrainY(rope.tileX+rope.ox,rope.tileY+rope.oy),-(rope.tileY+rope.oy)*4};
                const auto delta=glm::angleAxis(-part.yaw,glm::vec3(0,1,0))*glm::vec3(0,-part.sy,part.sz);
                const auto point=anchor+glm::dvec3(part.x,part.y,-part.z)+glm::dvec3(delta*.5f);
                const auto hit=world.pick({point+glm::dvec3(.5,0,0),{-1,0,0}},point.x/4,-point.z/4);
                require(hit.kind==(part.targetKind==1?WorldPick::Kind::Tile:WorldPick::Kind::Edge) &&
                    hit.x==part.targetX && hit.y==part.targetY,"Joined rope hit used the wrong descriptor's context target");
            }
            world.removeItem(rope.id);
        }
        for(uint16_t type:{508,509}) {
            GroundItem pick;pick.id=52000+type;pick.type=ItemType(type);pick.tileX=pick.tileY=6;
            world.spawnItem(pick);
            bool found=false;
            for(const auto& draw:world.extract(camera).draws)if(draw.object==pick.id) {
                found=true;
                const auto size=draw.mesh->maximum-draw.mesh->minimum;
                require(size.x>.4f && size.x<.7f,"Stone pickaxe head lost its authored width");
                require(type==508 || size.y>1.f,"Stone pickaxe lost its wooden shaft");
                require(!draw.mesh->vertices.empty() && !draw.mesh->indices.empty(),"Stone pickaxe has no model");
            }
            require(found,"Stone pickaxe item did not render");world.removeItem(pick.id);
        }
        require(!world.initialViewReady(31, 4), "Loading exposed missing ground across a nearby chunk boundary");
        for(uint16_t type:{511,512}) {
            GroundItem crafted;crafted.id=53000+type;crafted.type=ItemType(type);crafted.tileX=crafted.tileY=6;
            world.spawnItem(crafted);
            bool found=false;
            for(const auto& draw:world.extract(camera).draws)if(draw.object==crafted.id) {
                found=true;
                const auto size=draw.mesh->maximum-draw.mesh->minimum;
                require(type==511 ? size.x>.45f && size.y>1.3f : size.x>2.8f && size.z>2.4f && size.y>2.2f,
                    "Foraged item lost its recognizable shape");
                require(draw.mesh->indices.size()/3<1200,"Foraged item exceeded its geometry budget");
            }
            require(found,"Foraged item did not render");world.removeItem(crafted.id);
        }
        require(!world.initialViewReady(-1, 4), "Loading accepted a position outside the world");
        {
            GroundItem log;
            log.id=200021;log.type=ItemType::Log;log.tileX=log.tileY=20;
            world.spawnItem(log);
            bool found=false;
            for (const auto& draw:world.extract(camera).draws) if(draw.object==log.id) {
                found=true;
                const auto size=draw.mesh->maximum-draw.mesh->minimum;
                const auto bounds=size*draw.scale;
                require(glm::length(bounds-size*1.5f)<.0001f,"Loose log bounds are not 50 percent larger");
                require(std::abs(draw.position.y+draw.mesh->minimum.y*draw.scale.y-world.terrainY(20,20))<.0001,
                    "Enlarged log no longer rests on the ground");
            }
            require(found,"Enlarged log was not drawn");
            world.removeItem(log.id);
        }
        {
            GroundItem fallen;
            fallen.id=200022;fallen.type=ItemType::FelledTree;
            fallen.tileX=fallen.tileY=20;fallen.quality=50;
            RenderPart part;part.type=22;part.sx=part.sy=part.sz=.75f;part.yaw=.7f;
            fallen.renderParts.push_back(part);world.spawnItem(fallen);
            auto draws=[&]() {
                std::vector<graphics::Draw> out;
                for(const auto& draw:world.extract(camera).draws)if(draw.object==fallen.id)out.push_back(draw);
                return out;
            };
            const auto flat=draws();
            require(flat.size()==3,"Felled tree needs bark, needles and cut end without the old slab");
            size_t triangles=0;
            for(const auto& draw:flat) {
                triangles+=draw.mesh->indices.size()/3;
                require(draw.position==flat[0].position && draw.rotation==flat[0].rotation && draw.scale==glm::vec3(.75f),
                        "Felled tree materials lost their shared placement or server scale");
            }
            require(triangles>3000 && triangles<8000,"Felled tree must use the detailed but bounded LOD1 crown");
            require(flat[0].mesh->material.albedo==flat[1].mesh->material.albedo &&
                    flat[0].mesh->material.normal==flat[1].mesh->material.normal &&
                    flat[1].mesh->material.barkDepthMetres==0,"Bark and needle material split is inconsistent");
            require((flat[2].flags&graphics::CutWood) && !(flat[2].flags&graphics::TreeLod),
                    "Cut end needs end grain without needle wind");
            const auto direction=flat[0].rotation*glm::vec3(0,0,-1);
            require(glm::length(direction-glm::vec3(std::sin(part.yaw),0,-std::cos(part.yaw)))<.001f,
                    "Felled tree lost its server yaw on level terrain");
            const auto& cap=flat[2];
            const auto centre=(cap.mesh->minimum+cap.mesh->maximum)*.5f;
            const auto normal=cap.rotation*glm::vec3(0,0,1);
            const auto point=cap.position+glm::dvec3(cap.rotation*(centre*cap.scale));
            const auto hit=world.pick({point+glm::dvec3(normal*1.5f),-normal},20.5f,20.5f);
            require(hit.kind==WorldPick::Kind::Item && hit.id==fallen.id,"Derived felled cut end is not pickable");
            world.setHighlight(hit);
            const auto repeat=draws();
            for(size_t n=0;n<flat.size();++n)
                require(repeat[n].mesh==flat[n].mesh && repeat[n].position==flat[n].position,
                        "Hover or repeated extraction replaced felled geometry");
            world.clearHighlight();
            for(int y=18;y<=27;++y)for(int x=18;x<=27;++x)
                world.setCorner(x,y,10+(x-18)*2+(y-18)*4,Material::Grass);
            const auto slope=draws();
            require((slope[0].rotation*glm::vec3(0,0,-1)).y>.05f,"Felled trunk did not follow uphill terrain");
            require(slope[0].position.y>flat[0].position.y,"Terrain edits did not invalidate felled placement");
            for(const auto& vertex:slope[2].mesh->vertices) {
                const auto p=slope[2].position+glm::dvec3(slope[2].rotation*(vertex.position*slope[2].scale));
                require(p.y>=world.terrainY(float(p.x/4),float(-p.z/4))-.025,"Cut butt penetrates sloped ground");
            }
            auto duplicate=fallen;duplicate.id++;
            world.spawnItem(duplicate);
            unsigned shared=0;
            for(const auto& draw:world.extract(camera).draws)if(draw.object==duplicate.id)
                for(const auto& original:slope)shared+=draw.mesh==original.mesh;
            require(shared==3,"Felled trees allocate separate copies of their shared crown");
            world.removeItem(duplicate.id);world.removeItem(fallen.id);
            for(int y=18;y<=27;++y)for(int x=18;x<=27;++x)world.setCorner(x,y,10,Material::Grass);
            // A ridge six metres along the trunk lies between LOD1's sparse
            // original rings. Both endpoints are flat, so pitch cannot hide it.
            fallen.renderParts[0].yaw=0;
            fallen.renderParts[0].sx=fallen.renderParts[0].sy=fallen.renderParts[0].sz=1;
            world.setCorner(20,22,30,Material::Grass);world.setCorner(21,22,30,Material::Grass);
            world.spawnItem(fallen);
            const auto ridge=draws();
            require(ridge[0].position.y>2.6,"Felled trunk penetrates the ridge between its original support rings");
            world.removeItem(fallen.id);
            world.setCorner(20,22,10,Material::Grass);world.setCorner(21,22,10,Material::Grass);
        }
        {
            auto ground=[&]() -> std::shared_ptr<const graphics::TerrainPage> {
                for(const auto &draw:world.extract(camera).draws)
                    if(draw.flags==graphics::Terrain && draw.position.x==0) return draw.terrain;
                throw std::runtime_error("missing ecology test terrain");
            };
            auto original=ground();
            Incoming ecology;ecology.ecology.resize(1034);ecology.ecology[0]=1;ecology.ecology[2]=1;
            ecology.ecology[10+10*32+10]=6;
            ecology.ecology[10+4*32+4]=6; // exposed physical rock remains protected
            require(!world.applyEcology(ecology),"initial ecology requested recovery");
            require(world.ecologicalSurface(10,10)==6,"ecology footing was delayed by render preparation");
            world.tick(.016f);
            auto forest=ground();
            require(forest!=original && forest->id==original->id,"ecology discarded terrain GPU residency");
            require((forest->words[graphics::terrainTileWord(10,10)]&255u)==6,"forest-floor material missing");
            require((forest->words[graphics::terrainTileWord(4,4)]&255u)==4,"ecology covered exposed physical rock");
            require(std::equal(original->words.begin(),original->words.begin()+graphics::terrainHeightWords,
                               forest->words.begin()),"ecology changed packed terrain heights");
            require(std::equal(original->words.begin()+graphics::terrainReliefWords,original->words.end(),
                               forest->words.begin()+graphics::terrainReliefWords),"ecology changed relief geometry");
            require(world.terrainY(4,4)==9 && world.faceMaterial(10,10)==Material::Grass,
                    "ecology changed physical collision or substrate");
            ecology.ecology[2]=2; // revision-only snapshot must retain immutable render page
            world.applyEcology(ecology);world.tick(.016f);
            require(ground()==forest,"unchanged ecological surface rebuilt terrain");
            ecology.ecology[2]=3;ecology.ecology[10+10*32+10]=6|(2<<5);
            world.applyEcology(ecology);world.tick(.016f);
            require(ground()==forest,"density-only forest update rebuilt geometry");
            ecology.ecology[2]=4;ecology.ecology[10+10*32+10]=0;
            world.applyEcology(ecology);world.tick(.016f);
            auto cleared=ground();
            require(cleared->id==forest->id && cleared->revision>forest->revision && cleared->words==original->words,
                    "clearing cover failed to restore physical material without losing residency");
            ecology.ecology.resize(1164);ecology.ecology[1034]='S';ecology.ecology[1035]='P';
            const unsigned seep=10*32+10;ecology.ecology[1036+seep/8]|=1u<<(seep%8);
            world.applyEcology(ecology);world.tick(.016f);
            auto spring=ground();
            require((spring->words[graphics::terrainTileWord(10,10)]&8192u)!=0,"immutable spring metadata was lost");
            require(spring->id==cleared->id && std::equal(spring->words.begin(),spring->words.begin()+graphics::terrainHeightWords,
                cleared->words.begin()),"spring rendering changed terrain heights or residency");
            GroundItem road;road.id=98765;road.type=ItemType(368);road.tileX=road.tileY=10;
            world.spawnItem(road);world.tick(.016f);
            auto roadGeometry=ground();
            ecology.ecology[2]=5;ecology.ecology[10+seep]=10|(2<<5)|128;
            world.applyEcology(ecology);world.tick(.016f);
            auto overgrown=ground();const auto word=overgrown->words[graphics::terrainTileWord(10,10)];
            require((word&16384u) && (word&255u)==10 && ((word>>11)&3u)==2,"road entity suppressed recoverable weed growth");
            require(graphics::terrainPavingLayer(word)==10,"Ecology replaced the installed gravel texture");
            require(overgrown->id==roadGeometry->id && std::equal(overgrown->words.begin(),overgrown->words.begin()+graphics::terrainHeightWords,
                roadGeometry->words.begin()),"road overgrowth rebuilt physical heights");
            world.removeItem(road.id);ecology.ecology[2]=6;ecology.ecology[10+seep]=0;
            world.applyEcology(ecology);world.tick(.016f);
        }
        {
            PlayerState carter;carter.id=95101;carter.x=carter.y=6.5f;carter.z=world.groundedPlayerZ(6.5f,6.5f,1);
            world.addPlayer(carter,true);
            GroundItem groundCart;groundCart.id=95102;groundCart.type=ItemType(510);groundCart.tileX=groundCart.tileY=6;groundCart.ox=groundCart.oy=.5f;
            world.spawnItem(groundCart);
            EquipmentState equipment;equipment.actor=carter.id;equipment.life=1;equipment.revision=1;equipment.cart=95102;
            world.setEquipment(equipment);
            const auto scene=world.extract(camera);
            auto cart=std::find_if(scene.draws.begin(),scene.draws.end(),[](const auto& d){return d.object==95102;});
            require(cart!=scene.draws.end() && !cart->reflectionOnly,"Local pulled cart must remain visible in first person");
            require(std::abs(cart->position.z+24.3)<.01,"Cart does not trail the puller by 1.7 metres");
            equipment.cart=0;++equipment.revision;world.setEquipment(equipment);
            const auto parked=world.extract(camera);
            auto stopped=std::find_if(parked.draws.begin(),parked.draws.end(),[](const auto& d){return d.object==95102;});
            require(stopped!=parked.draws.end(),"Stopped cart disappeared from the world");
            require(std::abs(stopped->position.z+26)<.01,"Stopped cart retained its player attachment");
            require(std::count_if(scene.draws.begin(),scene.draws.end(),[](const auto& d){return d.object==95102;})==1,"Dragging duplicated the world cart");
            world.removeItem(groundCart.id);world.removePlayer(carter.id);
        }
        {
            // Camps and villages may contain many copies of these crafted items.
            // Their placement and tint must reuse the one cached mesh per type.
            constexpr EntityId firstFurnishing = 200000;
            constexpr uint16_t firstType=441, lastType=499;
            constexpr EntityId instanceCount=(lastType-firstType+1)*2;
            std::map<uint16_t, std::shared_ptr<const graphics::Mesh>> meshes;
            std::set<const graphics::Mesh*> uniqueMeshes;
            for (uint16_t type=firstType; type<=lastType; ++type) for (int copy=0; copy<2; ++copy) {
                GroundItem item; item.id=firstFurnishing+(type-firstType)*2+copy;
                item.type=ItemType(type); item.tileX=item.tileY=6;
                item.ox=.25f+copy*.5f;
                RenderPart part; part.type=type;
                if(copy) { part.r=.45f; part.g=.7f; part.b=.9f; }
                item.renderParts.push_back(part);
                world.spawnItem(item);
            }
            for(int frame=0; frame<2; ++frame) {
                world.tick(.016f);
                std::map<EntityId, int> draws;
                for(const auto& draw:world.extract(camera).draws) {
                    if(draw.object<firstFurnishing || draw.object>=firstFurnishing+instanceCount) continue;
                    ++draws[draw.object];
                    const uint16_t type=firstType+(draw.object-firstFurnishing)/2;
                    const auto inserted=meshes.emplace(type,draw.mesh);
                    require(inserted.second || inserted.first->second==draw.mesh,
                            "Furnishing copies or frames rebuilt their cached model");
                    uniqueMeshes.insert(draw.mesh.get());
                    require(draw.mesh->bones.empty() && draw.bones.empty() && !draw.pose,
                            "Static furnishings acquired an animation cost");
                    if((draw.object-firstFurnishing)%2)
                        require(draw.color==glm::vec4(.45f,.7f,.9f,1.f),
                                "Furnishing instance lost its server tint");
                }
                require(draws.size()==instanceCount,"Crafted item copies disappeared from the world");
                for(const auto& entry:draws)require(entry.second==1,"Furnishing uses multiple draws per instance");
            }
            require(uniqueMeshes.size()==lastType-firstType+1,"Crafted items used a fallback instead of their individual models");

            auto viewCamera=camera;viewCamera.yaw=.7f;viewCamera.pitch=-.25f;
            auto heldDraws=[&]() {
                std::vector<graphics::Draw> draws;
                for(const auto& draw:world.extract(viewCamera).draws)
                    if((draw.flags & graphics::ViewModel) && !(draw.flags & (graphics::Sky|graphics::Rain)))
                        draws.push_back(draw);
                return draws;
            };
            auto singleHeld=[&]() {
                const auto draws=heldDraws();
                require(draws.size()==1,"One equipped hand must produce one item draw");
                return draws.front();
            };
            world.setHeldItem(ItemType(156),true);
            const auto legacyShield=singleHeld().mesh;
            world.setHeldItem(ItemType::Stick,false);
            CombatState combat;combat.actor=987001;combat.offHand=987002;
            InvItem buckler;buckler.id=combat.offHand;buckler.type=ItemType(479);
            world.setOffHandDetails(buckler);world.setCombatView(combat);
            const auto equippedBuckler=singleHeld();
            require(equippedBuckler.mesh==meshes.at(479) && equippedBuckler.mesh!=legacyShield,
                    "Matching off-hand details still render the wooden shield");
            require((equippedBuckler.mesh->maximum.x-equippedBuckler.mesh->minimum.x)*equippedBuckler.scale.x>.28f,
                    "Buckler is too small to read in the equipped hand");
            ++combat.offHand;world.setCombatView(combat);
            require(singleHeld().mesh==legacyShield,"Stale off-hand details leaked into a new equipment ID");
            buckler.id=combat.offHand;world.setOffHandDetails(buckler);
            require(singleHeld().mesh==meshes.at(479),"New off-hand details did not replace the fallback");
            world.setOffHandDetails({});
            require(singleHeld().mesh==legacyShield,"Clearing inventory details retained the old buckler");
            world.setOffHandDetails(buckler);combat.offHand=0;world.setCombatView(combat);
            require(heldDraws().empty(),"Unequipping the off hand left its model visible");
            world.setOffHandDetails({});world.setCombatView({});

            // Long shafts must sit in the grip and project forward, including
            // when the camera turns. Their ground model remains shared.
            for(uint16_t type:{uint16_t(476),uint16_t(478)}) {
                world.setHeldItem(ItemType(type),true);
                const auto draw=singleHeld();
                require(draw.mesh==meshes.at(type),"Held long weapon copied its ground mesh");
                auto cameraPoint=[&](glm::vec3 point) {
                    const auto relative=glm::vec3(draw.position-viewCamera.position)+draw.rotation*(point*draw.scale);
                    return glm::vec3(viewCamera.view()*glm::vec4(relative,1));
                };
                const float bottom=draw.mesh->minimum.y,top=draw.mesh->maximum.y;
                const auto butt=cameraPoint({0,bottom,0}),tip=cameraPoint({0,top,0});
                const auto grip=cameraPoint({0,bottom+(top-bottom)*.35f,0});
                require(grip.x>.3f && grip.x<.4f && grip.y>-.4f && grip.y<-.3f && grip.z>-.7f && grip.z<-.6f,
                        "Long weapon floats above the hand instead of meeting its grip");
                require(tip.z<butt.z-.8f && tip.z<-.9f && tip.y>butt.y+.6f,
                        "Long weapon is not angled forward from the hand");
                const auto clip=viewCamera.projection()*glm::vec4(tip,1);
                require(clip.w>0 && std::abs(clip.x)<clip.w && std::abs(clip.y)<clip.w,
                        "Long weapon tip left the first-person view");
            }
            world.setHeldItem(ItemType::Stick,false);
            require(heldDraws().empty(),"Unequipping the main hand left a long weapon visible");
            for(EntityId id=firstFurnishing; id<firstFurnishing+instanceCount; ++id)world.removeItem(id);
        }
        {
            auto groundPage=[&]() {
                for(const auto& draw:world.extract(camera).draws)
                    if(draw.flags==graphics::Terrain && draw.position.x==0) return draw.terrain;
                throw std::runtime_error("Missing surface-pick terrain fixture");
            };
            world.tick(.016f);
            const auto originWord=groundPage()->words[graphics::terrainTileWord(2,0)];
            GroundItem table;table.id=290001;table.type=ItemType(454);table.tileX=table.tileY=6;
            RenderPart top;top.type=454;table.renderParts.push_back(top);
            RenderPart cup;cup.type=445;cup.y=.8f;cup.x=.5f;
            cup.targetKind=12;cup.targetX=2;cup.expectedChild=290002;
            table.renderParts.push_back(cup);world.spawnItem(table);
            world.tick(.016f);
            const auto furnishedGround=groundPage();
            require(furnishedGround->words[graphics::terrainTileWord(2,0)]==originWord,
                    "Surface slot index was treated as a terrain coordinate");
            graphics::Ray ray;ray.origin={26.5,2.9,-26};ray.direction={0,-1,0};
            const auto hit=world.pick(ray,6.5f,6.5f);
            require(hit.kind==WorldPick::Kind::SurfaceItem && hit.id==table.id && hit.x==2 &&
                    hit.expectedChild==cup.expectedChild && hit.itemType==ItemType(445),
                    "Cup on table did not select its exact child identity and slot");
            table.renderParts[1].expectedChild=290003;world.spawnItem(table);
            world.tick(.016f);
            require(groundPage()==furnishedGround,"Replacing a surface child unnecessarily rebuilt terrain");
            const auto replacement=world.pick(ray,6.5f,6.5f);
            require(replacement!=hit && replacement.expectedChild==290003,
                    "Replacing a tabletop object left a stale pick identity");
            ray.origin.x=25.5;
            require(world.pick(ray,6.5f,6.5f).kind==WorldPick::Kind::Item,
                    "Empty tabletop space selected the attached cup");
            // The root stays in place; the server turns the body and each
            // supported descriptor around it without changing child identity.
            const glm::vec2 corners[]={{.5f,.2f},{.2f,-.5f},{-.5f,-.2f},{-.2f,.5f}};
            const double furnitureFloor=world.terrainY(6.5f,6.5f);
            for(int turn=0;turn<4;++turn) {
                const float angle=turn*1.5707963268f;
                table.renderParts[0].yaw=angle;
                auto& child=table.renderParts[1];child.x=corners[turn].x;child.z=corners[turn].y;child.yaw=angle;
                world.spawnItem(table);
                const auto rendered=world.extract(camera);
                unsigned pieces=0;
                for(const auto& draw:rendered.draws)if(draw.object==table.id) {
                    ++pieces;
                    const auto expected=draw.objectPart==0?glm::dvec3(26,furnitureFloor,-26):
                        glm::dvec3(26+corners[turn].x,furnitureFloor+.8,-26-corners[turn].y);
                    if(glm::length(draw.position-expected)>=.001) {
                        std::cerr<<"Rotation "<<turn<<" part "<<draw.objectPart<<" actual "<<draw.position.x<<','<<draw.position.y<<','<<draw.position.z
                                 <<" expected "<<expected.x<<','<<expected.y<<','<<expected.z<<'\n';
                        throw std::runtime_error("Rotation moved the table root or omitted a surface offset");
                    }
                    require(glm::length(draw.rotation*glm::vec3(1,0,0)-glm::vec3(std::cos(angle),0,std::sin(angle)))<.001f,
                            "Furniture or supported child yaw was lost");
                }
                require(pieces==2,"Furniture rotation duplicated a supported item");
                ray.origin={26+corners[turn].x,2.9,-26-corners[turn].y};
                const auto rotated=world.pick(ray,6.5f,6.5f);
                require(rotated.kind==WorldPick::Kind::SurfaceItem && rotated.id==table.id && rotated.x==2 &&
                        rotated.expectedChild==290003 && rotated.itemType==ItemType(445),
                        "Rotated tabletop cup lost its slot, child identity or click target");
            }
            world.removeItem(table.id);
        }
        {
            // Exercise the actual caravel and fire triangles: a hit on the
            // loose object must retain its child ID as the ship turns/moves.
            GroundItem ship;ship.id=291001;ship.type=ItemType(189);
            ship.tileX=ship.tileY=6;ship.ox=ship.oy=.5f;ship.floorZ=3;
            RenderPart hull;hull.type=189;
            RenderPart fire;fire.type=136;fire.x=1;fire.z=1;fire.y=1.85f;
            fire.targetKind=13;fire.expectedChild=291002;fire.lightSeconds=60;
            ship.renderParts={hull,fire};world.spawnItem(ship);
            VesselState state;state.id=ship.id;state.type=189;state.flags=5;
            state.x=state.y=26;
            graphics::Camera deckCamera;deckCamera.position={26,7,-24};
            auto pickFire=[&]() {
                const auto scene=world.extract(deckCamera);
                auto body=std::find_if(scene.draws.begin(),scene.draws.end(),[&](const auto& draw) {
                    return draw.object==ship.id && draw.objectPart==1;
                });
                require(body!=scene.draws.end(),"Deck fire body is missing");
                const auto profile=lightProfile(136);
                const auto wick=body->position+glm::dvec3(body->rotation*glm::vec3(0,profile.height,0));
                require(std::any_of(scene.lights.begin(),scene.lights.end(),[&](const auto& light) {
                    return glm::length(light.position-wick-glm::dvec3(0,profile.flameHeight*.35f,0))<.001;
                }),"Deck fire light stayed at the terrain or hull origin");
                for(size_t i=0;i<body->mesh->indices.size();i+=3) {
                    glm::vec3 centre(0);
                    for(int k=0;k<3;++k)centre+=body->mesh->vertices[body->mesh->indices[i+k]].position/3.f;
                    const auto point=body->position+glm::dvec3(body->rotation*(centre*body->scale));
                    const auto hit=world.pick({point+glm::dvec3(0,1,0),{0,-1,0}},state.x/4,state.y/4);
                    if(hit.kind==WorldPick::Kind::DeckItem) {
                        require(hit.id==ship.id && hit.expectedChild==fire.expectedChild && hit.itemType==ItemType(136),
                                "Deck fire pick lost its parent, child or type");
                        return hit;
                    }
                }
                throw std::runtime_error("Clicking the deck fire only selected the caravel");
            };
            for(int turn=0;turn<3;++turn) {
                state.x=26+turn*.5f;state.yaw=turn*1.5707963268f;
                world.vesselState(state);world.tickVessels(.1f);
                pickFire();
            }
            // A replacement must invalidate the old context-menu identity.
            const auto previous=pickFire();
            ship.renderParts[1].expectedChild=fire.expectedChild=291003;
            world.spawnItem(ship);state.x=state.y=26;state.yaw=0;
            world.vesselState(state);world.tickVessels(.1f);
            require(pickFire()!=previous,"Deck replacement retained a stale menu target");
            ship.renderParts.resize(1);world.spawnItem(ship);
            require(world.pick({{27,6,-27},{0,-1,0}},6.5f,6.5f).kind!=WorldPick::Kind::DeckItem,
                    "Removed deck fire remains selectable");
            world.removeItem(ship.id);
        }
        Wall locked; locked.kind=EdgeKind::Vertical; locked.x=11; locked.y=10;
        world.applyLockEdges({locked});
        require(world.predictMove({10.8f,10.5f},{11.2f,10.5f},1.05f).x<11, "private lock did not block movement");
        require(world.predictMove({11.2f,10.5f},{10.8f,10.5f},1.05f).x>11, "private lock allowed reverse passage");
        world.applyLockEdges({});
        require(world.predictMove({10.8f,10.5f},{11.2f,10.5f},1.05f).x>11, "key acquisition left stale collision");
        {
            PlayerState local;local.id=9698;local.x=local.y=5;local.z=1;
            world.addPlayer(local,true);
            PlayerState remote=local;remote.id=9699;world.addPlayer(remote,false);
            auto body=[&](EntityId actor) {
                for(const auto& draw:world.extract(camera).draws)
                    if(draw.object==actor && !draw.mesh->bones.empty())return draw;
                throw std::runtime_error("Movement fixture missing from scene");
            };
            LocalMovement movement;movement.reset(5,5,0);movement.input(0,0,1,0,.5f);
            auto open=[](MovePosition,MovePosition next){return next;};
            for(int frame=1;frame<=4;++frame) {
                const double now=frame*.05;
                if(frame==3) {
                    world.movePlayer(local.id,5,5.025f,1,-1); // Delayed server position/facing.
                    movement.acknowledge(1,5,5.025f,.05);
                }
                const auto predicted=movement.sample(now,.05f,open);
                world.updateLocalPlayerPose(local.id,predicted.x,predicted.y,1.4f,.7f);
                world.tick(.05f);
                const auto draw=body(local.id);
                require(glm::length(draw.position-glm::dvec3(predicted.x*4,1.35f,-predicted.y*4))<.0001,
                        "Local shadow/reflection caster lagged behind the camera prediction");
                const auto expected=glm::angleAxis(-(.7f-3.14159265f),glm::vec3(0,1,0));
                require(std::abs(glm::dot(draw.rotation,expected))>.99999f,
                        "Server interpolation pulled local facing away from camera");
                require(draw.reflectionOnly && !(draw.flags&graphics::NoShadowCast),
                        "Local avatar no longer casts shadows or appears in reflections");
                require(std::string(world.playerAnimation(local.id))=="walk","Local walking waited for a server pose");
            }
            movement.input(.2,0,0,0,.5f);
            const auto stopped=movement.sample(.25,.05f,open);
            world.updateLocalPlayerPose(local.id,stopped.x,stopped.y,1.4f,.7f);world.tick(.05f);
            require(std::string(world.playerAnimation(local.id))=="idle","Local walking continued after prediction stopped");
            world.updateLocalPlayerPose(local.id,stopped.x,stopped.y,1.8f,-.4f);world.tick(.05f);
            require(std::string(world.playerAnimation(local.id))=="idle","Height correction or turning started a walk cycle");
            world.movePlayer(remote.id,6,5,1,0);
            world.updateLocalPlayerPose(remote.id,9,9,9,1);world.tick(.05f);
            const auto other=body(remote.id);
            require(other.position.x>20 && other.position.x<24 && !other.reflectionOnly,
                    "Local presentation changed remote interpolation");
            world.updateLocalPlayerPose(local.id,20,20,1,0);world.tick(.05f);
            require(std::string(world.playerAnimation(local.id))=="idle","Local teleport started a gait cycle");
            world.movePlayer(remote.id,20,20,1,0);world.tick(.05f);
            require(std::string(world.playerAnimation(remote.id))=="idle","Remote teleport started a gait cycle");
            world.tick(.05f);
            require(glm::length(body(remote.id).position-glm::dvec3(80,.95,-80))<.0001,
                    "Remote teleport rebounded toward its old interpolation origin");
            RestState rest;rest.actor=local.id;rest.life=rest.revision=1;rest.mode=1;rest.support=1;rest.yaw=-.8f;
            world.setRestState(rest);world.updateLocalPlayerPose(local.id,5,5,1,.7f);world.tick(.05f);
            const auto seated=glm::angleAxis(-(-.8f-3.14159265f),glm::vec3(0,1,0));
            require(std::abs(glm::dot(body(local.id).rotation,seated))>.99999f,"Local camera facing overrode seated orientation");
            world.removePlayer(local.id);world.removePlayer(remote.id);
        }
        {
            PlayerState local;local.id=9697;local.x=local.y=5;local.z=1;
            auto body=[&]() {
                for(const auto& draw:world.extract(camera).draws)
                    if(draw.object==local.id && !draw.mesh->bones.empty())return draw;
                throw std::runtime_error("Gait fixture missing from scene");
            };
            for(float speed:{1.4f,4.f}) {
                world.addPlayer(local,true);
                for(int frame=1;frame<=20;++frame) {
                    world.updateLocalPlayerPose(local.id,5+speed*frame*.05f/4,5,1,0);
                    world.tick(.05f);
                }
                const char* name=speed<3?"walk":"run";
                require(std::string(world.playerAnimation(local.id))==name,"Player speed selected the wrong gait");
                const auto draw=body();
                const auto clip=std::find_if(draw.mesh->animations.begin(),draw.mesh->animations.end(),
                    [&](const auto& clip){return clip.name==name;});
                require(clip!=draw.mesh->animations.end(),"Player fixture has no walk/run clip");
                const float cycles=speed<3?speed/1.50f:
                    speed*(.16f*std::log(3.01f/1.50f)/(3.01f-1.50f)+.84f/3.01f);
                const auto expected=graphics::animate(*draw.mesh,name,std::fmod(cycles,1.f)*clip->duration);
                for(size_t bone=0;bone<expected.size();++bone)for(int column=0;column<4;++column)
                    require(glm::length((*draw.pose)[bone][column]-expected[bone][column])<.0005f,
                            "Player feet did not advance with visible ground travel");
            }
            world.removePlayer(local.id);
            world.addPlayer(local,false);world.tick(.25f);
            for(int packet=0;packet<4;++packet) {
                world.movePlayer(local.id,5+(packet+1)*.1f,5,1,0);
                for(int frame=1;frame<=5;++frame) {
                    world.tick(.05f);
                    require(std::abs(body().position.x-(20+packet*.4f+frame*.08f))<.0001,
                            "Remote player sped up and slowed down between regular snapshots");
                }
            }
            const auto endpoint=body();world.tick(.25f);
            require(glm::length(body().position-endpoint.position)<.0001 &&
                    std::string(world.playerAnimation(local.id))=="idle",
                    "Remote actor kept walking or extrapolated past the last snapshot");
            world.removePlayer(local.id);
        }
        for(uint16_t type:{uint16_t(174),uint16_t(152)}) { // Guard and dog use the same live-actor path.
            GroundItem actor;actor.id=(uint64_t(5)<<56)|type;actor.type=ItemType(type);
            actor.tileX=actor.tileY=6;actor.ox=actor.oy=0;
            RenderPart part;part.type=type;part.targetKind=11;part.yaw=3.10f;actor.renderParts.push_back(part);
            world.spawnItem(actor);world.tick(.25f);
            auto body=[&]() {
                for(const auto& draw:world.extract(camera).draws)if(draw.object==actor.id)return draw;
                throw std::runtime_error("NPC movement fixture missing from scene");
            };
            auto checkPose=[&](const graphics::Draw& draw,const char* clip,float at) {
                require(!draw.mesh->bones.empty(),"NPC fixture lacks a skeleton");
                const auto expected=graphics::animate(*draw.mesh,clip,at,true);
                require(draw.bones.size()==expected.size(),"NPC pose missing");
                for(size_t bone=0;bone<expected.size();++bone)for(int column=0;column<4;++column)
                    if(glm::length(draw.bones[bone][column]-expected[bone][column])>=.0001f)
                        throw std::runtime_error("NPC animation mismatch: type="+std::to_string(type)+" clip="+clip+
                            " time="+std::to_string(at)+" bone="+std::to_string(bone)+" error="+
                            std::to_string(glm::length(draw.bones[bone][column]-expected[bone][column])));
            };
            const float frameMetres=std::min(1.6f,actorRunStartMetresPerSecond(type)*.7f)*.05f;
            float travelled=0;
            for(int packet=0;packet<4;++packet) {
                const auto previous=body();actor.ox+=frameMetres*5/4;actor.renderParts[0].yaw=-3.10f;
                world.spawnItem(actor);
                require(glm::length(body().position-previous.position)<.0001 &&
                        std::abs(glm::dot(body().rotation,previous.rotation))>.99999f,
                        "NPC snapshot snapped position or facing");
                for(int frame=1;frame<=5;++frame) {
                    world.tick(.05f);travelled+=frameMetres;const auto draw=body();
                    require(std::abs(draw.position.x-(previous.position.x+frame*frameMetres))<.0001,
                            "NPC sped up and slowed down between regular movement snapshots");
                    if(packet==0 && frame==1)
                        require(std::abs(glm::dot(draw.rotation,previous.rotation))>.999f,
                                "NPC facing crossed the long arc at the yaw wrap");
                    // After the short start blend, the pose must match metres
                    // travelled rather than the actor's unrelated idle clock.
                    if(packet>0 || frame>=3) {
                        const auto name=std::find_if(draw.mesh->animations.begin(),draw.mesh->animations.end(),
                            [](const auto& clip){return clip.name=="walk" || clip.name=="move";});
                        require(name!=draw.mesh->animations.end(),"NPC fixture has no gait");
                        checkPose(draw,"walk",std::fmod(travelled/actorStrideMetres(type),1.f)*name->duration);
                    }
                }
            }
            // An early arrival must continue from the displayed pose. Metadata
            // refreshes must not restart the in-flight segment or the gait.
            actor.ox+=.25f;world.spawnItem(actor);world.tick(.1f);
            const auto early=body();actor.ox+=.25f;world.spawnItem(actor);
            require(glm::length(body().position-early.position)<.0001,"Early NPC snapshot caused a jump");
            world.tick(.05f);const auto halfway=body();
            actor.quality+=1;world.spawnItem(actor);world.tick(.05f);
            require(halfway.position.x>early.position.x && std::abs(body().position.x-(actor.tileX+actor.ox)*4)<.0001,
                    "NPC refresh restarted interpolation or failed to reach its endpoint");
            const auto final=body();world.tick(.5f);
            require(glm::length(body().position-final.position)<.0001,"NPC extrapolated beyond its last known position");
            // Ambient clips keep their identity-staggered clock through the
            // movement and settle. A static frame-zero expectation would miss
            // a reset or a breathing pose that freezes when movement stops.
            const float idleAt=float((actor.id*2654435761ULL)%10000)*.001f+1.95f;
            checkPose(body(),"idle",idleAt);
            actor.tileX=25;world.spawnItem(actor);
            require(std::abs(body().position.x-(actor.tileX+actor.ox)*4)<.0001,"NPC teleport swept across the world");
            if(type==174) {
                world.removeItem(actor.id);actor.tileX=6;actor.ox=0;world.spawnItem(actor);world.tick(.25f);
                constexpr float speed=5.5f; // Authoritative unencumbered guard pursuit speed.
                for(int packet=0;packet<4;++packet) {
                    actor.ox+=speed*.25f/4;world.spawnItem(actor);
                    for(int frame=0;frame<5;++frame)world.tick(.05f);
                }
                const auto draw=body();
                const auto clip=std::find_if(draw.mesh->animations.begin(),draw.mesh->animations.end(),
                    [](const auto& clip){return clip.name=="run";});
                require(clip!=draw.mesh->animations.end(),"Guard pursuit has no separate run gait");
                const float walk=actorStrideMetres(type),run=actorRunStrideMetres(type);
                const float cycles=speed*(.16f*std::log(run/walk)/(run-walk)+.84f/run);
                checkPose(draw,"run",std::fmod(cycles,1.f)*clip->duration);
            }
            // NPC combat must play the actual authored action through its
            // recovery; neither the old .7 second cutoff nor idle fallback is
            // acceptable for the guard spear thrust or dog's bite.
            world.removeItem(actor.id);actor.tileX=6;actor.ox=0;world.spawnItem(actor);world.tick(.25f);
            const auto beforeAttack=body();
            const auto attack=std::find_if(beforeAttack.mesh->animations.begin(),beforeAttack.mesh->animations.end(),
                [](const auto& clip){return clip.name=="attack";});
            require(attack!=beforeAttack.mesh->animations.end() && attack->duration>.7f,"NPC has no full attack clip");
            CombatState combat;combat.actor=actor.id;combat.actorKind=1;combat.sequence=1;combat.phase=2;
            world.combatPhase(combat);
            const auto entry=body();
            for(size_t bone=0;bone<beforeAttack.bones.size();++bone)for(int column=0;column<4;++column)
                require(glm::length(entry.bones[bone][column]-beforeAttack.bones[bone][column])<.0001f,
                        "NPC attack snaps on entry");
            world.tick(attack->duration-.015f);
            checkPose(body(),"attack",attack->duration-.015f);
            world.tick(.215f);
            const float combatIdle=float((actor.id*2654435761ULL)%10000)*.001f+.25f+attack->duration+.2f;
            checkPose(body(),"idle",combatIdle);
            require(glm::length(body().position-beforeAttack.position)<.0001f,"NPC attack moved the network position");
            world.removeItem(actor.id);
        }
        {
            // A steady intermediate gait used to sink a bear's rear paw by
            // 13.7mm even though its separate walk/run clips were grounded.
            GroundItem bear;bear.id=(uint64_t(5)<<56)|148;bear.type=ItemType(148);bear.tileX=bear.tileY=6;
            RenderPart part;part.type=148;part.targetKind=11;bear.renderParts.push_back(part);
            world.spawnItem(bear);world.tick(.25f);
            ActorLocomotion expected;expected.reset(bear.id);
            constexpr float speed=1.82f,dt=.05f;
            float maximumCorrection=0;
            for(int packet=0;packet<12;++packet) {
                bear.ox+=speed*.25f/4;world.spawnItem(bear);
                for(int frame=0;frame<5;++frame) {
                    world.tick(dt);expected.travel(speed*dt);
                    expected.tick(dt,actorStrideMetres(148),actorRunStrideMetres(148),
                        actorRunStartMetresPerSecond(148),actorRunFullMetresPerSecond(148));
                    if(packet==0)continue; // Begin after the initial gait fade.
                    const auto scene=world.extract(camera);
                    const auto draw=std::find_if(scene.draws.begin(),scene.draws.end(),[&](const auto& d){return d.object==bear.id;});
                    require(draw!=scene.draws.end(),"Blended bear fixture missing");
                    const auto duration=[&](const char* name) {
                        for(const auto& clip:draw->mesh->animations)if(clip.name==name)return clip.duration;
                        throw std::runtime_error("Blended bear clip missing");
                    };
                    const auto target=graphics::sampleAnimationPose(*draw->mesh,"run",expected.phase*duration("run"));
                    const auto raw=graphics::animate(*draw->mesh,"walk",expected.phase*duration("walk"),true,&target,expected.runWeight);
                    const float correction=draw->bones[0][3].y-raw[0][3].y;
                    maximumCorrection=std::max(maximumCorrection,correction);
                    require(correction>=-.0001f && correction<graphics::maximumBlendContactLift,
                            "NPC contact correction lowers a pose or exceeds its cap");
                    for(const auto& vertex:draw->mesh->vertices) {
                        glm::vec4 point(0);
                        for(int influence=0;influence<4;++influence)if(vertex.weights[influence]>0)
                            point+=draw->bones[vertex.joints[influence]]*glm::vec4(vertex.position,1)*vertex.weights[influence];
                        require(point.y>-.003f,"Live blended bear paw penetrates the floor");
                    }
                }
            }
            require(maximumCorrection>.01f,"Live bear fixture did not exercise a penetrating blended pose");
            world.removeItem(bear.id);
        }
        {
            PlayerState attacker;attacker.id=9700;attacker.x=attacker.y=5;attacker.z=1;
            world.addPlayer(attacker,false);
            auto bodyDraw=[&]() {
                for(const auto& draw:world.extract(camera).draws)
                    if(draw.object==attacker.id && !draw.mesh->bones.empty())return draw;
                throw std::runtime_error("Attacking player missing from scene");
            };
            const auto mesh=bodyDraw().mesh;
            float duration=0;
            for(const auto& clip:mesh->animations)if(clip.name=="attack")duration=clip.duration;
            require(duration>.8f,"Attack fixture must extend beyond the old 0.7 second cutoff");
            // Both action feedback and network combat must render the full clip,
            // including its recovery, then release the player back to locomotion.
            for(bool network:{false,true}) {
                CombatState combat;combat.actor=attacker.id;combat.actorKind=0;
                combat.life=1;combat.sequence=1;combat.phase=2;
                const auto beforeAttack=bodyDraw();
                if(network)world.combatPhase(combat);else world.playAttack(attacker.id);
                const auto attackStart=bodyDraw();
                for(size_t bone=0;bone<beforeAttack.pose->size();++bone)for(int column=0;column<4;++column)
                    require(glm::length((*beforeAttack.pose)[bone][column]-(*attackStart.pose)[bone][column])<.0001f,
                            "Attack entry snapped away from the previous pose");
                float elapsed=0;
                for(float time:{.8f,duration-.01f}) {
                    world.tick(time-elapsed);elapsed=time;
                    require(std::string(world.playerAnimation(attacker.id))=="attack","Player attack ended before the clip completed");
                    const auto draw=bodyDraw();const auto expected=graphics::animate(*mesh,"attack",time,false);
                    require(draw.pose && draw.pose->size()==expected.size(),"Attack pose missing");
                    for(size_t bone=0;bone<expected.size();++bone)for(int column=0;column<4;++column)
                        require(glm::length((*draw.pose)[bone][column]-expected[bone][column])<.0001f,
                                "Attack did not reach its authored late pose");
                    if(network) {combat.phase=3;world.combatPhase(combat);}
                }
                if(network)world.movePlayer(attacker.id,5.1f,5,1,0);
                world.tick(.02f);
                require(std::string(world.playerAnimation(attacker.id))==(network?"walk":"idle"),
                        "Completed attack did not return to locomotion");
                const auto recovery=bodyDraw();const auto end=graphics::animate(*mesh,"attack",duration,false);
                for(size_t bone=0;bone<end.size();++bone)for(int column=0;column<4;++column)
                    require(glm::length((*recovery.pose)[bone][column]-end[bone][column])<.04f,
                            "Completed attack snapped away before recovery blending");
                world.tick(.2f);
            }
            world.removePlayer(attacker.id);
        }
        for(int type:{86,87}) {
            GroundItem roof; roof.id=9000+type; roof.type=ItemType(type);
            roof.tileX=roof.tileY=5;
            RenderPart part;part.type=uint8_t(type);part.y=2.8f;part.sy=.05f;part.sz=25.f;
            roof.renderParts.push_back(part);world.spawnItem(roof);
            bool found=false;
            for(const auto &draw:world.extract(camera).draws) if(draw.object==roof.id) {
                found=true;
                const auto size=(draw.mesh->maximum-draw.mesh->minimum)*draw.scale;
                require(glm::length(size-glm::vec3(4,.1f,4))<.001f,"Imported roof violates server placement dimensions");
                for(float x:{-1.99f,0.f,1.99f}) for(float z:{-1.99f,0.f,1.99f}) {
                    graphics::Ray ray;ray.origin={x,1,z};ray.direction={0,-1,0};float distance=0;
                    require(graphics::intersect(*draw.mesh,ray,0,2,distance),"Modular roof has an uncovered seam or hole");
                }
            }
            require(found,"Imported modular roof missing from scene");
            world.removeItem(roof.id);
        }
        {
            GroundItem shaft;
            shaft.id = 991; shaft.type = ItemType(145);
            shaft.tileX = shaft.tileY = 5;
            shaft.mine.present = true; shaft.mine.status = 1;
            shaft.mine.floor = -3; shaft.mine.supported = true;
            world.spawnItem(shaft);
            unsigned materials = 0;
            for (const auto &draw : world.extract(camera).draws) if (draw.object == shaft.id) {
                ++materials;
                const auto &m = draw.mesh->material;
                require(m.albedo && m.normal && m.orm, "mine lost PBR texture maps");
                require(m.albedo->srgb && !m.normal->srgb && !m.orm->srgb, "mine map colour spaces are incorrect");
                require((draw.flags & graphics::MineSurface) && (draw.flags & graphics::Underground) &&
                        !(draw.flags & graphics::Unlit), "mine bypasses surface lighting");
                for (const auto &v : draw.mesh->vertices)
                    require(std::isfinite(v.uv.x) && std::isfinite(v.uv.y) && glm::length(v.normal) > .99f,
                            "mine has invalid texture coordinates or normals");
                require(draw.mesh->vertices.size() < 4096, "mine surface subdivision is unbounded");
                for (size_t i = 0; i < draw.mesh->indices.size(); i += 3) {
                    const auto &a = draw.mesh->vertices[draw.mesh->indices[i]];
                    const auto &b = draw.mesh->vertices[draw.mesh->indices[i+1]];
                    const auto &c = draw.mesh->vertices[draw.mesh->indices[i+2]];
                    if (glm::length(glm::cross(b.position-a.position, c.position-a.position)) < 1e-7f) continue;
                    const auto u = b.uv-a.uv, v = c.uv-a.uv;
                    require(std::abs(u.x*v.y-u.y*v.x) > 1e-7f, "mine face has collapsed normal-map UVs");
                }
            }
            require(materials == 2, "rock and timber must have independent shared materials");
            auto hit = world.pick({{22, -1.5, -21}, {1, 0, 0}}, 5.5, 5.5);
            require(hit.kind == WorldPick::Kind::Mine && hit.id == shaft.id && hit.mineFace == 1,
                    "textured mine changed wall picking");
            // Probe every fractured wall at many heights and offsets. Recessed
            // triangles must retain their face even beyond the former 20 cm band.
            shaft.mine.supported = false;
            for (int dir=0; dir<4; ++dir) for (int rise : {-1,0,1}) {
                shaft.mine.dir=dir; shaft.mine.rise=rise;
                world.spawnItem(shaft);
                for (uint8_t face=0; face<4; ++face)
                    for (float along : {-.9f,-.45f,0.f,.45f,.9f})
                        for (float height : {.7f,1.1f,1.5f,1.9f}) {
                            const glm::vec3 directions[]={{0,0,-1},{1,0,0},{0,0,1},{-1,0,0}};
                            const glm::dvec3 eye={22+(face%2?0:along),-3+rise*.5f+height,
                                                   -22+(face%2?along:0)};
                            auto wall=world.pick({eye,directions[face]},5.5,5.5);
                            require(wall.kind==WorldPick::Kind::Mine && wall.id==shaft.id && wall.mineFace==face,
                                    "fractured mine wall lost its clicked direction");
                        }
                auto floor=world.pick({{22,-1.5+rise*.5,-22},{0,-1,0}},5.5,5.5);
                require(floor.kind==WorldPick::Kind::Mine && floor.mineFace==4,"mine floor became a mining wall");
                auto ceiling=world.pick({{22,-1.5+rise*.5,-22},{0,1,0}},5.5,5.5);
                require(ceiling.kind==WorldPick::Kind::Mine && ceiling.mineFace==4,"mine ceiling became a mining wall");
            }
            shaft.mine.dir=0; shaft.mine.rise=0; shaft.mine.supported=true;
            world.spawnItem(shaft);
            auto outside = world.extract(camera);
            auto insideCamera = camera;
            insideCamera.position = {22, -1.5, -22};
            auto inside = world.extract(insideCamera);
            require(world.undergroundAt(5.5, 5.5, -1.5), "mine fixture camera is not underground");
            auto has = [](const auto &scene, uint32_t flag) {
                return std::any_of(scene.draws.begin(), scene.draws.end(), [&](const auto &d) { return (d.flags & flag) != 0; });
            };
            require(has(outside, graphics::Water) && has(inside, graphics::Water), "water disappears inside a mine");
            require(has(inside, graphics::Sky) && inside.sky == outside.sky && inside.ambient == outside.ambient,
                    "entering a mine changes the outdoor sky or shading");
            require(inside.terrainRelief == outside.terrainRelief && inside.terrainRelief,
                    "entering a mine disables terrain relief");
            require(inside.mineAir.size() == 1 && outside.mineAir.size() == 1 && inside.mineDustDensity > .1f,
                    "mine dust must occupy tunnels from either side of the entrance");
            require(inside.minePortals.empty(), "a sealed mine acquires daylight");
            float relief = 0, protrusion = 0;
            for (const auto &draw : inside.draws) if (draw.object == shaft.id && draw.mesh->material.barkDepthMetres > .02f)
                for (const auto &v : draw.mesh->vertices)
                    if (v.position.x > 1.5f && std::abs(v.normal.x) > .7f) {
                        relief = std::max(relief, std::abs(2.f - v.position.x));
                        protrusion = std::max(protrusion, 2.f - v.position.x);
                    }
            require(relief > .12f && relief < .36f, "excavated wall lacks bounded physical rock relief");
            require(protrusion < .06f, "rock bulges clip the camera at the server wall inset");
            shaft.mine.entrance = true;
            world.spawnItem(shaft);
            require(world.extract(insideCamera).minePortals.size() == 1, "entrance is missing its daylight source");
            auto stoneMesh = [&]() {
                for (const auto& draw : world.extract(insideCamera).draws)
                    if (draw.object == shaft.id && draw.mesh->material.barkDepthMetres > .02f) return draw.mesh;
                throw std::runtime_error("Live mine stone mesh is missing");
            };
            const auto openMesh = stoneMesh();
            const auto entranceScene = world.extract(insideCamera);
            std::shared_ptr<graphics::Texture> terrainAlbedo, terrainDetail;
            for (const auto& draw : entranceScene.draws)
                if ((draw.flags & graphics::Terrain) && draw.mesh->material.terrainArray) {
                    terrainAlbedo = draw.mesh->material.terrainArray;
                    terrainDetail = draw.mesh->material.terrainDetail;
                    break;
                }
            require(terrainAlbedo && terrainDetail && openMesh->material.terrainArray == terrainAlbedo &&
                    openMesh->material.terrainDetail == terrainDetail,
                    "Entrance stone does not share the surrounding terrain maps");
            bool entranceTimber = false;
            for (const auto& draw : entranceScene.draws)
                if (draw.object == shaft.id && draw.mesh->material.barkDepthMetres < .02f) {
                    entranceTimber = true;
                    require(!draw.mesh->material.terrainArray && !draw.mesh->material.terrainDetail,
                            "Entrance terrain blending changed the timber material");
                    for (const auto& vertex : draw.mesh->vertices)
                        require(vertex.joints.x == 0 && vertex.weights.x == 0,
                                "Entrance timber was tagged as a terrain bank");
                }
            require(entranceTimber, "Covered entrance lost its timber supports");
            bool deepBank = false, blendedBank = false, terrainRim = false, untaggedFloor = false;
            for (const auto& vertex : openMesh->vertices) {
                require(vertex.color.a == 1, "Entrance blending changed opaque coverage");
                if (vertex.joints.x == 0) {
                    untaggedFloor = true;
                    require(vertex.weights.x == 0, "Mine floor inherited entrance blending weights");
                    continue;
                }
                require(std::isfinite(vertex.weights.x) && vertex.weights.x >= 0 && vertex.weights.x <= 1,
                        "Entrance terrain blend escaped its bounded range");
                deepBank |= vertex.weights.x == 0;
                blendedBank |= vertex.weights.x > .01f && vertex.weights.x < .99f;
                if (vertex.weights.x > .99999f) {
                    terrainRim = true;
                    const float ground = world.terrainY(shaft.tileX + .5f + vertex.position.x / 4,
                                                       shaft.tileY + .5f - vertex.position.z / 4);
                    require(std::abs(vertex.position.y + shaft.mine.floor - ground) < .0001f,
                            "Entrance rim does not meet the physical terrain height");
                    require(glm::length(vertex.normal - glm::vec3(0, 1, 0)) < .0001f,
                            "Entrance rim lighting does not meet the flat terrain normal");
                }
            }
            require(deepBank && blendedBank && terrainRim && untaggedFloor,
                    "Entrance mesh lost its full terrain-to-stone transition or separate floor");
            bool taggedZeroWeight = false;
            for (size_t triangle = 0; triangle < openMesh->indices.size(); triangle += 3) {
                const auto& a = openMesh->vertices[openMesh->indices[triangle]];
                const auto& b = openMesh->vertices[openMesh->indices[triangle + 1]];
                const auto& c = openMesh->vertices[openMesh->indices[triangle + 2]];
                if (a.joints.x || b.joints.x || c.joints.x) {
                    // The material ID is a flat shader varying: even vertices
                    // below the blend must retain their triangle's material tag.
                    require(a.joints.x != 0 && a.joints.x == b.joints.x && a.joints.x == c.joints.x,
                            "Entrance triangle has inconsistent terrain material tags");
                    taggedZeroWeight |= a.weights.x == 0 || b.weights.x == 0 || c.weights.x == 0;
                }
            }
            require(taggedZeroWeight, "Deep entrance bank lost the material tag used by its shader");
            const auto entranceWall = world.pick({{22, -1.5, -21}, {1, 0, 0}}, 5.5, 5.5);
            require(entranceWall.kind == WorldPick::Kind::Mine && entranceWall.id == shaft.id &&
                    entranceWall.mineFace == 1, "Blended entrance bank changed mining-face picking");
            const auto entranceFloor = world.pick({{22, -1.5, -22}, {0, -1, 0}}, 5.5, 5.5);
            require(entranceFloor.kind == WorldPick::Kind::Mine && entranceFloor.id == shaft.id &&
                    entranceFloor.mineFace == 4, "Blended entrance changed floor picking");
            shaft.mine.status = 2;
            world.spawnItem(shaft); // Ordinary live item replacement, no snapshot/reconnect.
            const auto collapsedMesh = stoneMesh();
            require(collapsedMesh != openMesh && collapsedMesh->indices.size() > openMesh->indices.size(),
                    "Live collapse did not replace the entrance mesh with rubble");
            for (const glm::vec3 direction : {glm::vec3(1,0,0),glm::vec3(-1,0,0),glm::vec3(0,0,1),glm::vec3(0,0,-1)}) {
                const auto rubble = world.pick({{22,-1.65,-22},direction},5.5,5.5);
                require(rubble.kind == WorldPick::Kind::Mine && rubble.id == shaft.id,
                        "Trapped player cannot target collapsed entrance rubble");
            }
            shaft.mine.status = 1;
            world.spawnItem(shaft);
            const auto clearedMesh = stoneMesh();
            require(clearedMesh != collapsedMesh && clearedMesh->indices.size() == openMesh->indices.size(),
                    "Live rubble clearing did not restore the entrance mesh");
            world.setCorner(6, 6, 20, Material::Grass);
            const auto editedMesh = stoneMesh();
            require(editedMesh != clearedMesh, "Terrain edit left a stale entrance mesh");
            bool raisedCorner = false;
            for (const auto& vertex : editedMesh->vertices)
                if (vertex.joints.x && vertex.weights.x > .99999f &&
                    std::abs(vertex.position.x - 2) < .0001f && std::abs(vertex.position.z + 2) < .0001f) {
                    raisedCorner = true;
                    require(std::abs(vertex.position.y + shaft.mine.floor - 2) < .0001f,
                            "Rebuilt entrance rim missed the edited terrain corner");
                }
            require(raisedCorner, "Rebuilt entrance no longer seals its raised terrain corner");
            world.setCorner(6, 6, 10, Material::Grass);
            world.setCorner(6, 5, 10, Material::Rock);
            for (int frame = 0; frame < 4; ++frame) world.tick(.016f);
            shaft.mine.faceMinerals[1] = 23;
            world.spawnItem(shaft);
            bool exposedBank = false, exposedDeepBank = false, mineralBank = false;
            for (const auto& vertex : stoneMesh()->vertices)
                if (vertex.joints.x == uint32_t(Material::Rock) + 1) {
                    exposedBank = true;
                    require(vertex.weights.x == 1, "Exposed rock bank fades back to unrelated mine stone");
                    const float height = vertex.position.y + shaft.mine.floor;
                    exposedDeepBank |= height < -.5f;
                    if (height < -.5f) mineralBank |= glm::length(glm::vec3(vertex.color) - glm::vec3(1)) > .01f;
                    if (std::abs(height - 1) < .0001f)
                        require(glm::length(glm::vec3(vertex.color) - glm::vec3(1)) < .0001f,
                                "Entrance mineral tint leaves a seam against the terrain");
                }
            require(exposedBank && exposedDeepBank && mineralBank,
                    "Exposed entrance bank lost its terrain material or deeper mineral cues");
            world.removeItem(shaft.id);
            world.setCorner(6, 5, 10, Material::Grass);
        }
        {
            // An open horizontal entrance in a steep slope must wait for the
            // authoritative mine transition, rather than predict a climb.
            world.setCorner(10,11,90,Material::Rock);
            world.setCorner(11,11,90,Material::Rock);
            GroundItem entrance;
            entrance.id = 992; entrance.type = ItemType(145);
            entrance.tileX = entrance.tileY = 10;
            entrance.mine.present = entrance.mine.entrance = true;
            entrance.mine.status = 1; entrance.mine.floor = 1;
            const MovePosition old{10.5f,9.99f}, next{10.5f,10.015f};
            const auto climbed = world.predictMove(old,next,1.05f,{});
            require(climbed.y > old.y && climbed.y < next.y, "steep terrain no longer predicts climbing");
            const auto corrected = world.predictMove(old,next,1.05f,{},false,0,false);
            require(corrected.x==next.x && corrected.y==next.y,
                "Acknowledgement correction applied slope speed a second time");
            Wall correctionWall;correctionWall.kind=EdgeKind::Horizontal;correctionWall.x=10;correctionWall.y=10;
            world.addWall(correctionWall);
            const auto blockedCorrection = world.predictMove(old,next,1.05f,{},false,0,false);
            require(blockedCorrection.x==old.x && blockedCorrection.y<=old.y,
                "Acknowledgement correction bypassed a wall when disabling slope speed");
            world.removeWall(correctionWall);
            world.spawnItem(entrance);
            const auto entered = world.predictMove(old,next,1.05f,{});
            require(entered.x == old.x && entered.y == old.y, "mine entry predicts climbing over the opening");
            const auto correctedEntry = world.predictMove(old,next,1.05f,{},false,0,false);
            require(correctedEntry.x==old.x && correctedEntry.y==old.y,
                "Acknowledgement correction bypassed the authoritative mine transition");
            entrance.mine.status = 2; // Rubble does not provide a walk-in opening.
            world.spawnItem(entrance);
            require(world.predictMove(old,next,1.05f,{}).y == climbed.y, "collapsed entrance bypassed terrain prediction");
            entrance.mine.status = 1; entrance.mine.floor = -4;
            world.spawnItem(entrance);
            require(world.predictMove(old,next,1.05f,{}).y == climbed.y, "unreachable mine floor blocked surface prediction");
            world.removeItem(entrance.id);
            world.setCorner(10,11,10,Material::Grass);
            world.setCorner(11,11,10,Material::Grass);
        }
        auto pick = world.pick({{18, 20, -18}, {0, -1, 0}}, 4.5, 4.5);
        require(pick.kind == WorldPick::Kind::Tile && pick.x == 4 && pick.y == 4, "terrain picking failed");
        GroundItem plan;
        plan.id = 400;
        plan.type = ItemType(88);
        plan.tileX = 14;
        plan.tileY = 12;
        RenderPart a;
        a.type = 88;
        a.targetKind = 1;
        a.targetX = 14;
        a.targetY = 12;
        plan.renderParts.push_back(a);
        a.x = 4;
        a.targetX = 15;
        plan.renderParts.push_back(a);
        world.spawnItem(plan);
        GroundItem wall;
        wall.id = 401;
        wall.type = ItemType(77);
        wall.tileX = 14;
        wall.tileY = 15;
        a = {};
        a.type = 77;
        a.sy = .4f;
        wall.renderParts = {a};
        world.spawnItem(wall);
        GroundItem paving;
        paving.id = 402;
        paving.type = ItemType(92);
        paving.tileX = 10;
        paving.tileY = 10;
        world.spawnItem(paving);
        {
            auto ground=[&]() -> graphics::Draw {
                for (const auto& draw:world.extract(camera).draws)
                    if (draw.flags==graphics::Terrain && draw.position.x==0 && draw.position.z==0) return draw;
                throw std::runtime_error("Missing paved terrain");
            };
            const auto natural=ground().terrain;
            for (const auto [type,layer]:{std::pair{90,22},{91,22},{92,23},{93,24},{368,10},{369,13}}) {
                paving.type=ItemType(type);world.spawnItem(paving);
                world.tick(.016f);world.tick(.016f);
                const auto draw=ground();
                require(graphics::terrainPavingLayer(draw.terrain->words[graphics::terrainTileWord(10,10)])==layer,
                        "Paving replacement did not update the terrain texture");
                require(graphics::terrainPavingLayer(draw.terrain->words[graphics::terrainTileWord(11,10)])==-1,
                        "Paving texture escaped its tile");
                require(draw.mesh->material.terrainArray->layers==25 && draw.mesh->material.terrainDetail->layers==25,
                        "Paved terrain is missing texture-array layers");
                require(std::equal(natural->words.begin(),natural->words.begin()+graphics::terrainHeightWords,
                                   draw.terrain->words.begin()),"Paving changed the ground height");
                for (const auto& item:world.extract(camera).draws)
                    require(item.object!=paving.id,"Paving still draws a separate overlapping surface");
                const auto pick=world.pick({{42,20,-42},{0,-1,0}},10.5,10.5);
                require(pick.kind==WorldPick::Kind::Tile && pick.id==paving.id && pick.itemType==paving.type,
                        "Terrain paving lost its tile identity or context label");
                const auto edge=world.pick({{40.02,20,-42},{0,-1,0}},10.5,10.5);
                require(edge.kind==WorldPick::Kind::Edge,"Paving covered the tile edge target");
            }
            world.removeItem(paving.id);world.tick(.016f);world.tick(.016f);
            require(graphics::terrainPavingLayer(ground().terrain->words[graphics::terrainTileWord(10,10)])==-1,
                    "Removing paving left a stale ground texture");
            paving.type=ItemType(92);world.spawnItem(paving);world.tick(.016f);world.tick(.016f);
        }
        auto drawn = world.extract(camera);
        int edges = 0;
        bool partial = false;
        for (const auto &d : drawn.draws) {
            if (d.object == 400)
                ++edges;
            if (d.object == 401) {
                float top = float(d.position.y) + d.mesh->maximum.y * d.scale.y,
                      bottom = float(d.position.y) + d.mesh->minimum.y * d.scale.y;
                require(top <= 2.13f && bottom < 1.f, "partial wall clipping or grounding failed");
                partial = true;
            }
        }
        require(edges == 6 && partial, "building plan union or wall extraction failed");
        {
            // Finished plans send only their surviving sections. A missing
            // section remains targetable through the ordinary terrain border.
            GroundItem ruin;
            ruin.id = 4200;
            ruin.type = ItemType(88);
            ruin.tileX = 18;
            ruin.tileY = 12;
            RenderPart standing;
            standing.type = 77;
            standing.z = -2;
            standing.targetKind = 2;
            standing.targetX = 18;
            standing.targetY = 12;
            ruin.renderParts = {standing};
            world.spawnItem(ruin);
            int surviving = 0;
            for (const auto &draw : world.extract(camera).draws)
                if (draw.object == ruin.id) ++surviving;
            require(surviving == 1, "Ruined building generated frames for missing walls");
            auto gap = world.pick({{72, 20, -50}, {0, -1, 0}}, 18.5f, 12.5f);
            require(gap.kind == WorldPick::Kind::Edge && gap.edge == EdgeKind::Vertical &&
                    gap.x == 18 && gap.y == 12, "Ruined wall gap lost its tile-border context target");
            GroundItem floor;
            floor.id = 4201;
            floor.tileX = ruin.tileX;
            floor.tileY = ruin.tileY;
            for (uint16_t type : {90, 92, 93, 368, 369}) {
                floor.type = ItemType(type);
                world.spawnItem(floor);
                for (float x : {18.025f, 18.975f}) {
                    gap = world.pick({{x * 4, 20, -50}, {0, -1, 0}}, 18.5f, 12.5f);
                    require(gap.kind == WorldPick::Kind::Edge && gap.edge == EdgeKind::Vertical &&
                            gap.x == (x < 18.5f ? 18 : 19) && gap.y == 12,
                            "Paving intercepted the missing wall's vertical border target");
                }
                gap = world.pick({{74, 20, -51.9}, {0, -1, 0}}, 18.5f, 12.5f);
                require(gap.kind == WorldPick::Kind::Edge && gap.edge == EdgeKind::Horizontal &&
                        gap.x == 18 && gap.y == 13,
                        "Paving intercepted the missing wall's horizontal border target");
                auto centre = world.pick({{74, 20, -50}, {0, -1, 0}}, 18.5f, 12.5f);
                require(centre.kind == WorldPick::Kind::Tile && centre.x == 18 && centre.y == 12 &&
                        centre.id == floor.id && centre.itemType == floor.type,
                        "Paved floor centre lost its existing tile interaction");
                world.removeItem(floor.id);
            }
            ruin.renderParts.front().sy = .4f;
            world.spawnItem(ruin);
            bool restoring = false;
            for (const auto &draw : world.extract(camera).draws)
                if (draw.object == ruin.id) restoring = true;
            require(restoring, "Partially rebuilt ruined wall is invisible");
            ruin.renderParts.clear();
            world.spawnItem(ruin);
            for (const auto &draw : world.extract(camera).draws)
                require(draw.object != ruin.id, "Fully collapsed building drew a fallback plan model");
            ruin.renderParts = {standing};
            ruin.renderParts.front().type = 89;
            world.spawnItem(ruin);
            int planned = 0;
            for (const auto &draw : world.extract(camera).draws)
                if (draw.object == ruin.id) ++planned;
            require(planned == 1, "Unbuilt planned section lost its boundary frame");
            world.removeItem(ruin.id);
        }
        GroundItem wattle=wall;wattle.id=4100;wattle.type=ItemType(412);
        wattle.renderParts.front().type=412;wattle.renderParts.front().sy=.25f;
        world.spawnItem(wattle);
        bool campDrawn=false;
        for(const auto& d:world.extract(camera).draws)if(d.object==4100) {
            campDrawn=true;
            const auto& albedo=d.mesh->material.albedo;
            require(albedo && !albedo->srgb && albedo->rgba[0]<160 && albedo->rgba[1]<120,
                    "Construction clipping lost the wattle's wood colour");
            const float top=(d.mesh->maximum.y-primitiveItemMesh(412)->minimum.y)*d.scale.y;
            require(std::abs(top-.7f)<.01f,"Partial wattle wall was not clipped");
        }
        require(campDrawn,"Wattle wall missing from scene");world.removeItem(4100);
        GroundItem mine;
        mine.id = 404;
        mine.tileX = mine.tileY = 6;
        mine.mine.present = true;
        mine.mine.status = 1;
        world.spawnItem(mine);
        // Exercise real objects: an empty world cannot catch item draw highlights.
        for (const auto &object : {plan, wall, mine}) {
            WorldPick hovered;
            hovered.kind = object.mine.present ? WorldPick::Kind::Mine : WorldPick::Kind::Item;
            hovered.id = object.id;
            world.setHighlight(hovered);
            for (uint8_t tool : {uint8_t(ItemType::Stick), uint8_t(ItemType::Shovel), uint8_t(62), uint8_t(46), uint8_t(52)}) {
                for (bool equipped : {false, true}) {
                    world.setHeldItem(ItemType(tool), equipped);
                    world.setActiveItem(ItemType(tool), equipped);
                    bool found = false;
                    for (const auto &draw : world.extract(camera).draws) {
                        if (draw.object != object.id)
                            continue;
                        found = true;
                        require(!(draw.flags & graphics::Highlight), "hover highlighted a populated world object");
                    }
                    require(found, "hover regression object was not drawn");
                }
            }
        }
        world.clearHighlight();
        world.removeItem(mine.id);
        // Hidden parts must not shift the interaction metadata of later parts.
        wall.id = 403;
        wall.tileY = 20;
        a.sy = 0;
        wall.renderParts = {a};
        a.sy = .4f;
        a.x = 20;
        a.targetKind = 2;
        a.targetX = 19;
        a.targetY = 20;
        wall.renderParts.push_back(a);
        world.spawnItem(wall);
        drawn = world.extract(camera);
        float beforeBottom = 0;
        bool offsetWall = false;
        for (const auto &d : drawn.draws)
            if (d.object == 403) {
                offsetWall = true;
                beforeBottom = d.mesh->minimum.y;
                auto center = (d.mesh->minimum + d.mesh->maximum) * .5f;
                auto point = d.position + glm::dvec3(d.rotation * (center * d.scale));
                pick = world.pick({point + glm::dvec3(0, 10, 0), {0, -1, 0}}, 19, 20);
                require(pick.kind == WorldPick::Kind::Edge && pick.x == 19 && pick.y == 20,
                        "hidden construction part shifted the picking target");
            }
        require(offsetWall, "offset wall missing");
        world.setCorner(19, 20, -20, Material::Rock);
        drawn = world.extract(camera);
        for (const auto &d : drawn.draws)
            if (d.object == 403)
                require(d.mesh->minimum.y < beforeBottom, "terrain edit missed an offset construction part");
        pick = world.pick({{42, 20, -42}, {0, -1, 0}}, 10.5, 10.5);
        require(pick.kind == WorldPick::Kind::Tile && pick.x == 10 && pick.y == 10,
                "paving must retain tile interaction targets");
        tree.stage = 4;
        world.spawnTree(tree);
        drawn = world.extract(camera);
        bool stumpPicked = false;
        for (const auto &page : drawn.staticPages)
            for (const auto &d : page->draws)
                if (d.object == 42 && std::abs(d.mesh->maximum.y - d.mesh->minimum.y) < .001f) {
                    auto center = (d.mesh->minimum + d.mesh->maximum) * .5f;
                    auto point = d.position + glm::dvec3(d.rotation * (center * d.scale));
                    pick = world.pick({point + glm::dvec3(0, 10, 0), {0, -1, 0}}, 8.5, 8.5);
                    stumpPicked = pick.kind == WorldPick::Kind::Tree && pick.id == 42;
                }
        require(stumpPicked, "cut surface must remain pickable");
        bool cutRings = false;
        for (const auto &page : drawn.staticPages)
            for (const auto &d : page->draws)
                cutRings |= d.object == 42 && (d.flags & graphics::CutWood);
        require(cutRings, "stump cap lost its end-grain material");
        world.tick(.016f);
        drawn = world.extract(camera);
        auto vegetation = drawn.staticPages;
        camera.position.x += 2;
        world.tick(.016f);
        require(world.extract(camera).staticPages == vegetation, "camera movement rebuilt static vegetation");
        WorldPick selected;
        selected.kind = WorldPick::Kind::Tree;
        selected.id = 42;
        world.setHighlight(selected);
        auto highlighted = world.extract(camera);
        require(highlighted.staticPages == vegetation && highlighted.highlightedObject == 0,
                "tree hover must not outline objects or rebuild vegetation");
        WorldTree streamed = tree;
        streamed.id = 99;
        streamed.tileX = 40;
        world.spawnTree(streamed);
        auto paged = world.extract(camera);
        require(paged.staticPages.size() == vegetation.size() + 1 && paged.staticPages[0] == vegetation[0],
                "tree streaming rebuilt an unrelated chunk");
        world.spawnTree(streamed);
        require(world.extract(camera).staticPages == paged.staticPages, "duplicate tree update rebuilt scenery");
        streamed.yaw += 1;
        world.spawnTree(streamed);
        auto updated = world.extract(camera);
        require(updated.staticPages[0] == paged.staticPages[0] && updated.staticPages[1] != paged.staticPages[1],
                "tree update did not stay within its chunk");
        world.removeTree(streamed.id);
        require(world.extract(camera).staticPages == vegetation, "tree removal rebuilt an unrelated chunk");
        begin.chunk.x = 1;
        begin.revision = 3;
        world.beginChunk(begin);
        world.setCorner(32, 5, 50, Material::Clay);
        world.tick(.016f);
        world.tick(.016f);
        bool materialBorder = false;
        for (const auto &draw : world.extract(camera).draws)
            if (draw.terrain && draw.position.x == 0)
                materialBorder =
                    (draw.terrain->words[graphics::terrainTileWord(32, 5)] & 255u) == uint32_t(Material::Clay);
        require(materialBorder, "material edits did not refresh the adjacent chunk blend border");
        {
            Incoming ecology;ecology.chunk.x=1;ecology.ecology.resize(1034);
            ecology.ecology[0]=1;ecology.ecology[2]=1;ecology.ecology[10+6*32]=6;
            world.applyEcology(ecology);world.tick(.016f);world.tick(.016f);
            bool own=false,border=false;
            for(const auto &draw:world.extract(camera).draws) if(draw.flags==graphics::Terrain && draw.terrain) {
                if(draw.position.x==0) border=(draw.terrain->words[graphics::terrainTileWord(32,6)]&255u)==6;
                if(draw.position.x==128) own=(draw.terrain->words[graphics::terrainTileWord(0,6)]&255u)==6;
            }
            require(own && border,"ecology left a stale material border in the adjacent chunk");
            GroundItem road;road.id=99001;road.type=ItemType(93);road.tileX=32;road.tileY=6;
            world.spawnItem(road);world.tick(.016f);world.tick(.016f);
            own=border=false;
            for(const auto& draw:world.extract(camera).draws) if(draw.flags==graphics::Terrain && draw.terrain) {
                if(draw.position.x==0) border=graphics::terrainPavingLayer(draw.terrain->words[graphics::terrainTileWord(32,6)])==24;
                if(draw.position.x==128) own=graphics::terrainPavingLayer(draw.terrain->words[graphics::terrainTileWord(0,6)])==24;
            }
            require(own && border,"Paving left a stale texture at the chunk seam");
            world.removeItem(road.id);world.tick(.016f);world.tick(.016f);
            for(const auto& draw:world.extract(camera).draws) if(draw.flags==graphics::Terrain && draw.terrain)
                require(graphics::terrainPavingLayer(draw.terrain->words[graphics::terrainTileWord(draw.position.x==0?32:0,6)])==-1,
                        "Removed paving survived in a neighboring page");
        }
        world.unloadChunk(0, 0);
        require(world.terrainY(32, 5) == 5, "shared edited corner was lost on adjacent unload");
        world.applySnapshot(snapshot);
        world.tick(.016f);
        require(world.loadedChunkCount() == 0 && world.treeCount() == 0, "snapshot did not clear residency");
        auto outlines = [&](const graphics::Scene &scene) {
            size_t count = 0;
            require(scene.highlightedObject == 0, "hover enabled an object outline");
            for (const auto &draw : scene.draws)
                {
                    require(!(draw.flags & graphics::Highlight), "grid used the object silhouette pass");
                    if (draw.flags & graphics::GridOutline) ++count;
                }
            return count;
        };
        for (auto kind : {WorldPick::Kind::Tile, WorldPick::Kind::Edge, WorldPick::Kind::Tree, WorldPick::Kind::Item,
                          WorldPick::Kind::Player, WorldPick::Kind::Wall}) {
            selected.kind = kind;
            world.setHighlight(selected);
            for (uint8_t tool : {uint8_t(ItemType::Shovel), uint8_t(62), uint8_t(46), uint8_t(52),
                                 uint8_t(ItemType::ShovelHead), uint8_t(61), uint8_t(45), uint8_t(51),
                                 uint8_t(ItemType::Stick)}) {
                // The active work tool is independent of the combat main hand.
                world.setHeldItem(ItemType::Stick, false);
                world.setActiveItem(ItemType(tool), true);
                const bool expected = (tool == 11 || tool == 62 || tool == 46 || tool == 52) &&
                                      (kind == WorldPick::Kind::Tile || kind == WorldPick::Kind::Edge);
                require(outlines(world.extract(camera)) == size_t(expected),
                        "active-tool tile outline policy failed");
                world.setActiveItem(ItemType(tool), false);
                world.setHeldItem(ItemType(tool), true, ItemMaterial::Iron);
                require(outlines(world.extract(camera)) == 0, "inactive combat tool enabled a grid outline");
            }
        }
        world.clearHighlight();
        camera.position = {64, 2, -64};
        auto lighting = [&](uint32_t day, float hour, WeatherKind weather = WeatherKind::Rain, uint8_t intensity = 0) {
            Climate climate;
            climate.calendarDay = day;
            climate.timeOfDayMs = uint32_t(hour / 24 * climate.dayLengthMs);
            WeatherSystem system;
            system.kind = weather;
            system.intensity = intensity;
            system.x = system.y = 16;
            system.radius = 100;
            climate.systems.push_back(system);
            world.applyClimate(climate);
            return world.extract(camera);
        };
        GroundItem candle;
        candle.id = 990001;
        candle.type = ItemType(133);
        candle.tileX = candle.tileY = 16;
        candle.lightSeconds = 30;
        RenderPart body;
        body.type = 133;
        RenderPart marker = body;
        marker.y = .3f; marker.sx = marker.sy = marker.sz = 2;
        marker.g = .5f; marker.b = .1f;
        candle.renderParts = {body, marker};
        world.spawnItem(candle);
        auto burning = world.extract(camera);
        int bodies = 0, flames = 0;
        double wick = 0;
        for (const auto &draw : burning.draws) {
            if (draw.object == candle.id) { ++bodies; wick = draw.position.y + draw.mesh->maximum.y * draw.scale.y; }
        }
        for (const auto &draw : burning.draws)
            if (draw.flags & graphics::Flame) {
                ++flames;
                require(std::abs(draw.position.y - wick - .008) < .001, "flame missed the transformed wick");
                require(draw.flags & graphics::Billboard, "flame must remain upright");
            }
        require(bodies == 1 && flames == 1, "legacy lit marker stacked a second candle");
        require(burning.lights.size() == 1 && burning.lights.front().color.r > 4.f &&
                    !burning.lights.front().excludeLocalPlayer,
                "Placed candle lost its doubled brightness or player shadows");
        candle.lightSeconds = 0; // An old server may briefly retain the marker after fuel expires.
        world.spawnItem(candle);
        for (const auto &draw : world.extract(camera).draws)
            require(!(draw.flags & graphics::Flame), "extinguished candle retained fire");
        world.removeItem(candle.id);
        {
            // Authored wicks follow each body's placement, rotation and scale.
            // A lantern's wick sits inside its frame, below the carrying handle.
            struct WickFixture { uint16_t type; glm::vec3 wick; unsigned flames; };
            const WickFixture fixtures[] = {
                {483,{0,.38f,0},1}, {484,{.0774f,.10f,0},1},
                {492,{0,.234f,0},1}, {493,{0,.17f,.085f},3}
            };
            for(const auto& fixture:fixtures) {
                GroundItem lamp;lamp.id=991000+fixture.type;lamp.type=ItemType(fixture.type);
                lamp.tileX=lamp.tileY=16;lamp.lightSeconds=30;
                RenderPart part;part.type=fixture.type;part.x=.4f;part.y=.2f;part.z=-.3f;
                part.sx=1.4f;part.sy=1.5f;part.sz=.75f;part.yaw=.7f;
                part.r=.6f;part.g=.8f;part.b=.9f;lamp.renderParts={part};
                world.spawnItem(lamp);
                const auto scene=world.extract(camera);
                glm::dvec3 wick;unsigned bodies=0,flames=0;
                std::shared_ptr<const graphics::Mesh> bodyMesh,flameMesh;
                for(const auto& draw:scene.draws)if(draw.object==lamp.id) {
                    ++bodies;bodyMesh=draw.mesh;
                    wick=draw.position+glm::dvec3(draw.rotation*(fixture.wick*draw.scale));
                    require(draw.color==glm::vec4(.6f,.8f,.9f,1),"Lit body lost its instance tint");
                }
                for(const auto& draw:scene.draws)if(draw.flags & graphics::Flame) {
                    if(!flames) {
                        require(glm::length(draw.position-wick)<.001,"Lamp flame missed its transformed wick");
                        flameMesh=draw.mesh;
                    }
                    require(draw.mesh==flameMesh && (draw.flags & graphics::Billboard) &&
                            (draw.flags & graphics::NoShadowCast),"Lamp flames rebuilt geometry or cast shadows");
                    ++flames;
                }
                require(bodies==1 && flames==fixture.flames && scene.lights.size()==1,
                        "A lit lamp must keep one body and its bounded flame count");
                require(bodyMesh && bodyMesh->bones.empty() && bodyMesh->animations.empty(),
                        "Lighting introduced animated body geometry");
                lamp.lightSeconds=0;world.spawnItem(lamp);
                const auto dark=world.extract(camera);
                require(dark.lights.empty(),"An extinguished lamp retained a point light");
                for(const auto& draw:dark.draws)
                    require(!(draw.flags & graphics::Flame),"An extinguished lamp retained a flame");
                world.removeItem(lamp.id);
            }

            // More visible flames than point-light slots must not increase the
            // renderer's light work or hide the farther physical flames.
            constexpr unsigned lampCount=12;
            for(unsigned n=0;n<lampCount;++n) {
                GroundItem lamp;lamp.id=992000+n;lamp.type=ItemType(483);
                lamp.tileX=lamp.tileY=16;lamp.lightSeconds=30;
                RenderPart part;part.type=483;part.x=1.f+n*.4f;lamp.renderParts={part};
                world.spawnItem(lamp);
            }
            auto checkLights=[&](bool carried) {
                const auto scene=world.extract(camera);
                require(scene.lights.size()==kLocalLightCapacity,"Local point lights exceeded their fixed budget");
                unsigned flames=0;
                for(const auto& draw:scene.draws)if(draw.flags & graphics::Flame)++flames;
                require(flames==lampCount,"Point-light selection hid a visible physical flame");
                if(carried)require(glm::length(scene.lights.front().position-(camera.position+glm::dvec3(0,-.4,0)))<.001,
                                   "A village full of lamps displaced carried illumination");
                for(size_t n=carried?1:0;n<scene.lights.size();++n)
                    require(std::abs(scene.lights[n].position.x-(67.0+(n-(carried?1:0))*.4))<.001,
                            "Local light selection retained farther lamps before nearer lamps");
            };
            checkLights(false);
            world.updateLighting(16,16,2,10,0);checkLights(true);
            world.updateLighting(16,16,2,0,0);checkLights(false);
            for(unsigned n=0;n<lampCount;++n)world.removeItem(992000+n);
        }
        auto newMoon = lighting(0, 0), fullMoon = lighting(12, 0);
        require(glm::length(newMoon.sunColor) < 1e-6f && newMoon.ambient.g > .004f && newMoon.ambient.g < .009f,
                "new moon needs faint ambient visibility without direct moonlight");
        require(fullMoon.ambient.g > newMoon.ambient.g * 5 && fullMoon.sunDirection.y > .9f,
                "full moon must illuminate the night from above");
        require(fullMoon.celestial.y == 1 && fullMoon.atmosphereDensity > 0, "moonlight must feed the shaft pass");
        require(lighting(3, 19).ambient.g < fullMoon.ambient.g * .3f, "crescent moon was too bright");
        require(lighting(6, 19).ambient.g > lighting(3, 19).ambient.g, "quarter moon must outshine crescent");
        require(lighting(6, 3).sunColor.g < 1e-6f, "moon below horizon still illuminates terrain");
        for (auto weather : {WeatherKind::Rain, WeatherKind::Fog}) {
            auto dimmed = lighting(12, 0, weather, 220);
            require(dimmed.ambient.g < fullMoon.ambient.g * .2f && dimmed.sunColor.g < fullMoon.sunColor.g * .2f,
                    "weather must suppress both ambient and direct moonlight");
            auto dark = lighting(0, 0, weather, 220);
            require(dark.ambient.g < newMoon.ambient.g && dark.sky.g < newMoon.sky.g, "weather lit a moonless night");
        }
        auto noon = lighting(0, 12);
        require(noon.sunColor.r > 1 && noon.ambient.g > .1f, "daylight regressed");
        require(glm::length(lighting(12, 12).sunColor - noon.sunColor) < .001f, "moon phase altered midday light");
        auto dawn = lighting(0, 6.25f), dusk = lighting(0, 17.75f);
        for (const auto &warm : {dawn, dusk}) {
            require(warm.sunColor.r > warm.sunColor.g * 3 && warm.sunColor.g > warm.sunColor.b * 2,
                    "low sunlight must produce red-gold canopy shafts");
            require(warm.sunColor.r > .2f && warm.ambient.g > newMoon.ambient.g,
                    "sunrise and sunset must retain useful light");
        }
        require(dawn.sunDirection.x > .9f && dusk.sunDirection.x < -.9f, "sunrise and sunset directions must oppose");
        auto afterSunset = lighting(0, 18.25f);
        require(afterSunset.sky.g > newMoon.sky.g * 2 && afterSunset.ambient.g > newMoon.ambient.g * 1.5f &&
                    afterSunset.sunColor.r < .001f,
                "twilight must persist after direct sunlight ends");
        auto before = lighting(0, 17.999f), after = lighting(0, 18.001f);
        require(glm::length(before.sky - after.sky) < .003f && glm::length(before.ambient - after.ambient) < .001f,
                "lighting jumped at the horizon");
        auto crescentSunset = lighting(3, 17);
        require(crescentSunset.sunSky.y > 0 && crescentSunset.moonSky.y > 0 && crescentSunset.moonSky.w > 0,
                "visible crescent was lost when sunlight owns the shadows");
        require(lighting(6, 19).ambient.g > lighting(3, 19).ambient.g * 1.5f,
                "partial moon brightness differences are too small");
        world.updateLighting(16, 16, 2, 10, 0);
        auto torch = lighting(0, 0);
        require(!torch.lights.empty() && torch.lights[0].radius > 0 && torch.lights[0].color.r > .5f,
                "carried light must remain available on moonless nights");
        require(glm::length(torch.lights[0].color - glm::vec3(2, 1.3f, .6f)) < .001f &&
                    torch.lights[0].excludeLocalPlayer,
                "Carried light lost its doubled brightness or is blocked by its owner's body");
        world.setActiveItem(ItemType::Shovel, true);
        require(glm::length(lighting(0, 0).lights[0].color - torch.lights[0].color) < .001f,
                "Selecting another tool disabled carried illumination");
        world.setActiveItem(ItemType::Shovel, false);
        world.updateLighting(16, 16, 2, .25f, 0);
        require(glm::length(lighting(0, 0).lights[0].color - torch.lights[0].color * .5f) < .001f,
                "Carried light did not fade as its remaining fuel expired");
        world.updateLighting(16, 16, 2, 0, 0);
        require(lighting(0, 0).lights.empty(), "expired carried light remained on");
        for (int y = 12; y <= 20; ++y)
            for (int x = 12; x <= 20; ++x) {
                tree.id = 1000 + y * 64 + x;
                tree.tileX = x;
                tree.tileY = y;
                tree.stage = 0;
                world.spawnTree(tree);
            }
        auto forest = lighting(12, 0);
        require(forest.atmosphereDensity > fullMoon.atmosphereDensity * 5, "dense forest needs more suspended dust");
        camera.position.x = 64.001;
        require(std::abs(world.extract(camera).atmosphereDensity - forest.atmosphereDensity) < .0001f,
                "forest dust jumped at a tile edge");
        for (int y = 12; y <= 20; ++y)
            for (int x = 12; x <= 20; ++x) {
                tree.id = 1000 + y * 64 + x;
                tree.tileX = x;
                tree.tileY = y;
                tree.stage = 4;
                world.spawnTree(tree);
            }
        require(lighting(12, 0).atmosphereDensity < forest.atmosphereDensity * .2f, "stumps counted as canopy");
        Climate rollover;
        rollover.calendarDay = 23;
        rollover.timeOfDayMs = rollover.dayLengthMs - 100;
        world.applyClimate(rollover);
        world.tick(.2f);
        require(world.extract(camera).celestial.x == 0, "moon calendar did not roll over at midnight");
        require(world.climateCaption()=="1 Seed, 0 CE 0:00", "calendar caption did not use the fictional month/year");
        rollover.calendarDay=192;rollover.timeOfDayMs=0;
        world.applyClimate(rollover);world.extract(camera);
        require(world.climateCaption()=="1 Thaw, 1 CE 0:00", "calendar caption did not roll over the CE year");
        world.applySnapshot(snapshot);
        begin.revision = 100;
        begin.chunk.x = begin.chunk.y = 0;
        begin.chunk.corners.assign(33 * 33, {10, Material::Grass});
        world.beginChunk(begin);
        begin.chunk.x = 1;
        begin.revision = 101;
        world.beginChunk(begin);
        GroundItem supported;
        supported.id = 991111;
        supported.type = ItemType(77);
        supported.tileX = 31; supported.tileY = 16;
        RenderPart extension;
        extension.type = 77; extension.targetKind = 1;
        extension.targetX = 32; extension.targetY = 16;
        supported.renderParts = {extension};
        world.spawnItem(supported);
        auto settledAcrossBoundary = [&] {
            for (int i = 0; i < 4; ++i) world.tick(.016f);
            for (const auto &draw : world.extract(camera).draws)
                if (draw.flags == graphics::Terrain && draw.position.x == 128 && draw.terrain)
                    return (draw.terrain->words[graphics::terrainTileWord(0,16)] & 512u) != 0;
            throw std::runtime_error("settled terrain page missing");
        };
        require(settledAcrossBoundary(), "extended structure failed to settle ground across a chunk boundary");
        world.removeItem(supported.id);
        require(!settledAcrossBoundary(), "removed structure left its ground permanently flattened");
        // Footstep memory is bounded and follows grounded movement, not camera teleports.
        world.updateLighting(16, 16, world.terrainY(16, 16), 0, .016f);
        for (int i = 1; i <= 28; ++i) {
            float x = 16 + i * .15f;
            world.updateLighting(x, 16, world.terrainY(x, 16), 0, .016f);
        }
        camera.position = {80, 2, -64};
        auto marked = world.extract(camera);
        require(!marked.surfaceMarks.empty() && marked.surfaceMarks.size() <= graphics::surfaceMarkCapacity,
                "grounded movement did not produce bounded footprints");
        const auto markCount = marked.surfaceMarks.size();
        world.updateLighting(20.2f, 16, world.terrainY(20.2f, 16), 0, .016f);
        require(world.extract(camera).surfaceMarks.size() == markCount, "standing still emitted footprints");
        world.tick(91);
        require(world.extract(camera).surfaceMarks.empty(), "surface memory did not expire");
        Climate storm;
        storm.worldHeight = 64; // This fixture sits in a warm latitude and tests liquid rain.
        WeatherSystem wetWeather;
        wetWeather.x = wetWeather.y = 16;
        wetWeather.radius = 100;
        wetWeather.intensity = 255;
        storm.systems.push_back(wetWeather);
        world.applyClimate(storm);
        world.extract(camera);
        world.tick(30);
        float wet = world.extract(camera).surfaceWetness;
        require(wet > .7f, "rain did not accumulate surface wetness");
        storm.systems.clear();
        world.applyClimate(storm);
        world.extract(camera);
        world.tick(30);
        require(world.extract(camera).surfaceWetness > .1f && world.extract(camera).surfaceWetness < wet,
                "soil must dry gradually after rain stops");
        // Environmental revisions change movement without changing physical corners.
        Incoming environment; environment.chunk.x=0;environment.chunk.y=0;environment.revision=1;
        environment.ecology.resize(6144,0);
        const int iceCell=(16*32+16)*4;environment.ecology[iceCell+2]=0xb0;environment.ecology[iceCell+3]=0x04;
        const float physicalHeight=world.terrainY(16.5f,16.5f);
        world.applyEnvironment(environment);require(world.iceThickness(16.5f,16.5f)==120,"Ice snapshot lost thickness");
        environment.ecology[iceCell+2]=environment.ecology[iceCell+3]=0;
        world.applyEnvironment(environment);require(world.iceThickness(16.5f,16.5f)==120,"Duplicate environmental revision accepted");
        environment.revision=2;world.applyEnvironment(environment);
        require(world.iceThickness(16.5f,16.5f)==0 && world.terrainY(16.5f,16.5f)==physicalHeight,"Ice hole changed physical terrain");
        environment.baseRevision=2;environment.revision=3;environment.ecology={16,2,0,0,0xb0,4,0,128};
        require(!world.applyEnvironment(environment) && world.iceThickness(16.5f,16.5f)==120,"Environmental delta failed");
        environment.baseRevision=4;environment.revision=5;
        require(world.applyEnvironment(environment),"Missing environmental revision did not request recovery");
        require(!world.applyEnvironment(environment),"Environmental recovery requests were not coalesced");
        // Overview alone must cover the entire map, without any detailed pages.
        snapshot.width = 128; snapshot.height = 96; snapshot.waterHeight = 0;
        world.applySnapshot(snapshot);
        DistantTerrain far;
        far.stride = 16; far.samplesX = 9; far.samplesY = 7;
        far.corners.resize(63, {-100, Material::Sand});
        far.corners[4 * 9 + 6] = {1200, Material::Grass};
        world.applyDistant(far);
        camera.position = {16, 30, -16};
        {
            GroundItem fallen;fallen.id=200023;fallen.type=ItemType::FelledTree;
            fallen.tileX=fallen.tileY=8;
            RenderPart part;part.type=22;fallen.renderParts.push_back(part);
            world.spawnItem(fallen);
            auto placedHeight=[&]() {
                for(const auto& draw:world.extract(camera).draws)
                    if(draw.object==fallen.id)return draw.position.y;
                throw std::runtime_error("Missing fallen tree over distant terrain");
            };
            const double before=placedHeight();
            auto raised=far;
            for(auto& corner:raised.corners)corner.height+=20;
            world.applyDistant(raised);
            require(std::abs(placedHeight()-before-2)<.001,
                    "Overview update left felled-tree placement cached on old fallback heights");
            world.removeItem(fallen.id);world.applyDistant(far);
        }
        world.extract(camera); world.tick(.016f);
        double area = 0; float peak = 0;
        size_t inventedVertices = 0, terrainTriangles = 0;
        std::map<std::pair<float, float>, float> sharedHeights;
        auto overview = world.extract(camera);
        require(!overview.staticPages.empty(), "distant sectors bypassed the static shadow cache");
        require(world.extract(camera).staticPages == overview.staticPages,
                "stationary terrain rebuilt cached sectors");
        auto movedCamera = camera;
        movedCamera.position.x += 40;
        world.extract(movedCamera); world.tick(.016f);
        auto movedOverview = world.extract(movedCamera);
        size_t retained = 0;
        for (const auto& page : overview.staticPages)
            retained += std::find(movedOverview.staticPages.begin(), movedOverview.staticPages.end(), page) != movedOverview.staticPages.end();
        require(retained > 0, "LOD selection discarded unchanged cached terrain sectors");
        world.extract(camera); world.tick(.016f);
        for (const auto& draw : terrainDraws(overview)) if (draw.flags & graphics::DistantGround) {
            require(!draw.terrain && draw.mesh->material.terrainArray, "overview needs independent textured residency");
            for (const auto& v : draw.mesh->vertices) peak = std::max(peak, v.position.y);
            const auto& mesh = *draw.mesh;
            terrainTriangles += mesh.indices.size() / 3;
            for (const auto& v : mesh.vertices) {
                auto p = glm::vec3(draw.position) + v.position;
                float authoritative = world.terrainY(p.x / 4, -p.z / 4);
                if (authoritative <= 2) require(std::abs(p.y - authoritative) < .001,
                    "invented distant relief moved the shore or ocean floor");
                require(std::abs(p.y - authoritative) < 7.2f, "distant relief exceeded its height bound");
                inventedVertices += v.color.r > 0 && authoritative > 16;
                require(draw.mesh->distantRelief && (draw.flags & graphics::DistantRelief),
                        "distant surface did not opt into GPU displacement");
                auto inserted = sharedHeights.emplace(std::make_pair(p.x, p.z), p.y);
                require(inserted.second || std::abs(inserted.first->second - p.y) < .001,
                        "distant relief split a shared sector edge");
                require(std::isfinite(v.normal.x) && std::abs(glm::length(v.normal) - 1) < .001,
                        "distant relief generated an invalid surface normal");
            }
            for (size_t i = 0; i < mesh.indices.size(); i += 3) {
                auto a = mesh.vertices[mesh.indices[i]].position;
                auto b = mesh.vertices[mesh.indices[i+1]].position;
                auto c = mesh.vertices[mesh.indices[i+2]].position;
                area += glm::cross(b-a, c-a).y * .5;
            }
        }
        require(std::abs(area - 128 * 96 * 16) < .1 && peak > 100,
                "overview dropped map coverage or submerged the island");
        require(inventedVertices > 0 && terrainTriangles > 50 && terrainTriangles < 32768,
                "distant terrain lacks bounded displacement topology");
        require(std::abs(world.terrainY(96, 64) - 120) < .001,
                "visual distant relief changed authoritative terrain heights");
        ChunkData seam;
        seam.tileW = seam.tileH = 32;
        seam.corners.resize(33 * 33);
        for (int y = 0; y <= 32; ++y) for (int x = 0; x <= 32; ++x)
            seam.corners[y * 33 + x] = {300 + y, Material::Grass};
        world.applyChunk(seam); world.tick(.016f);
        size_t seamVertices = 0, distantBatches = 0;
        for (const auto& draw : terrainDraws(world.extract(camera))) if (draw.flags & graphics::DistantGround) {
            ++distantBatches;
            for (const auto& v : draw.mesh->vertices) {
                auto p = glm::dvec3(v.position) + draw.position;
                if (p.x == 128 && p.z <= 0 && p.z >= -128) {
                    require(std::abs(p.y - (30 - p.z * .025)) < .001,
                            "distant seam ignored the last resident detailed corner");
                    ++seamVertices;
                }
            }
        }
        require(seamVertices >= 33 && distantBatches <= 65, "overview lost seam vertices or exceeded its batch budget");
        auto beforeRevision = world.extract(camera);
        for (auto& corner : far.corners) corner.height += 10;
        world.applyDistant(far); world.tick(.016f);
        auto afterRevision = world.extract(camera);
        size_t replacedSectors = 0;
        for (const auto& page : beforeRevision.staticPages) {
            if (page->draws.empty() || !(page->draws.front().flags & graphics::DistantGround)) continue;
            for (const auto& updated : afterRevision.staticPages)
                replacedSectors += updated->id == page->id && updated != page &&
                    updated->draws.front().mesh != page->draws.front().mesh;
        }
        require(replacedSectors > 0, "Terrain replacements lost the sector identity needed for upload fallback");
        // A low wooded bank must remain above water before its detailed chunk
        // arrives. Metre-scale LOD error can erase it despite a correct height grid.
        snapshot.width = snapshot.height = 4096;
        snapshot.waterHeight = 70;
        world.applySnapshot(snapshot);
        far.samplesX = far.samplesY = 257;
        far.corners.assign(257 * 257, {65, Material::Sand});
        far.corners[23 * 257 + 27] = {80, Material::ForestFloor};
        world.applyDistant(far);
        for (double cameraX : {16., 56., 256.}) {
            camera.position = {cameraX, 10, -16};
            world.extract(camera); world.tick(.016f);
            bool bank = false;
            double coveredArea = 0;
            for (const auto& draw : terrainDraws(world.extract(camera))) if (draw.flags & graphics::DistantGround) {
                const auto& mesh = *draw.mesh;
                for (const auto& vertex : mesh.vertices) {
                    const auto p = glm::dvec3(vertex.position) + draw.position;
                    if (std::abs(p.x - 27 * 64) < .001 && std::abs(p.z + 23 * 64) < .001)
                        bank |= p.y > world.waterMetres() + .9f;
                }
                for (size_t i = 0; i < mesh.indices.size(); i += 3) {
                    const auto a = mesh.vertices[mesh.indices[i]].position;
                    const auto b = mesh.vertices[mesh.indices[i + 1]].position;
                    const auto c = mesh.vertices[mesh.indices[i + 2]].position;
                    coveredArea += glm::cross(b - a, c - a).y * .5;
                }
            }
            require(bank, "Distant LOD submerged the low bank before detailed terrain loaded");
            require(std::abs(coveredArea - 4096. * 4096 * 16) < .1,
                    "Shoreline refinement left a gap in terrain coverage");
        }
        // Last stride cell is shortened on non-power-of-two worlds.
        snapshot.waterHeight = 0;
        camera.position = {16, 30, -16};
        snapshot.width = 50; snapshot.height = 35;
        world.applySnapshot(snapshot);
        far.samplesX = 5; far.samplesY = 4; far.corners.resize(20);
        for (int y = 0; y < 4; ++y) for (int x = 0; x < 5; ++x)
            far.corners[y * 5 + x] = {std::min(x * 16, 50) * 10, Material::Grass};
        world.applyDistant(far);
        require(std::abs(world.terrainY(49, 30) - 49) < .001,
                "non-aligned map rim sampled the wrong coarse height");
        // Live movement can confirm an animal whose ID precedes a keyset page.
        snapshot.width = 64; snapshot.height = 32;
        world.applySnapshot(snapshot);
        begin.chunk.x = begin.chunk.y = 0; begin.revision = 10001;
        world.beginChunk(begin);
        GroundItem animal;
        animal.id = (uint64_t(5) << 56) | 991;
        animal.type = ItemType(152); animal.tileX = animal.tileY = 8;
        world.spawnItem(animal);
        begin.revision = 10002;
        world.beginChunk(begin);
        animal.ox = .7f;
        world.spawnItem(animal);
        Incoming finish;
        finish.revision = 10002; finish.pageLast = true;
        world.applyObjectPage(finish);
        bool retainedAnimal = false;
        for (const auto& draw : world.extract(camera).draws)
            retainedAnimal |= draw.object == animal.id;
        require(retainedAnimal, "snapshot completion removed an animal already confirmed by a live update");
        snapshot.width = 512; snapshot.height = 64;
        world.applySnapshot(snapshot);
        far.samplesX = 33; far.samplesY = 5;
        far.corners.assign(165, {100, Material::Grass});
        far.treeOccupancy.assign(165, 0);
        far.treeOccupancy[10] = 64;
        world.applyDistant(far);
        camera.position = {0, 20, 0};
        auto forestPages = [&](const graphics::Scene &scene) {
            std::vector<std::shared_ptr<const graphics::StaticPage>> pages;
            for (const auto &p : scene.staticPages)
                if (!p->draws.empty() && (p->draws.front().flags & graphics::DistantForest)) pages.push_back(p);
            return pages;
        };
        auto forestCanopies = forestPages(world.extract(camera));
        require(forestCanopies.size() == 1 && forestCanopies[0]->draws.size() == 8,
                "occupied overview cell has no bounded forest representation");
        require(world.treeCount() == 0, "approximate distant canopy became a gameplay tree");
        camera.position.x += 1;
        require(forestPages(world.extract(camera)) == forestCanopies, "small camera motion rebuilt distant forest instances");
        begin.chunk.x = 5; begin.chunk.y = 0; begin.revision = 11000;
        world.beginChunk(begin);
        auto arrivingCanopies = forestPages(world.extract(camera));
        require(arrivingCanopies.size() == forestCanopies.size() && arrivingCanopies[0]->draws.size() == 8,
                "terrain arrival hid forest before tree objects arrived");
        finish.chunk.x = 5; finish.chunk.y = 0; finish.revision = 11000;
        world.applyObjectPage(finish);
        require(forestPages(world.extract(camera)).empty(), "completed detail left duplicate approximate trees");
        world.unloadChunk(5, 0);
        require(forestPages(world.extract(camera)).size() == 1, "unloading detail left a hole in distant forest");
        far.treeOccupancy.assign(165, 0);
        world.applyDistant(far);
        require(forestPages(world.extract(camera)).empty(), "empty overview retained stale forest");
        snapshot.width = snapshot.height = 4096;
        world.applySnapshot(snapshot);
        far.samplesX = far.samplesY = 257;
        far.corners.assign(257 * 257, {100, Material::Grass});
        far.treeOccupancy.assign(257 * 257, 255);
        world.applyDistant(far);
        camera.position = {8192, 20, -8192};
        size_t forestCount = 0;
        for (const auto &p : forestPages(world.extract(camera))) forestCount += p->draws.size();
        require(forestCount > 10000 && forestCount <= 65536, "dense world exceeded the forest instance budget");
        // 128km-class worlds keep the same overview and resident working sets.
        // The far map boundary must survive paged transport and larger strides.
        snapshot.width = snapshot.height = 32768;
        world.applySnapshot(snapshot);
        constexpr size_t largeSamples = 513, largePoints = largeSamples * largeSamples;
        auto largePage = [largeSamples, largePoints](size_t offset, uint64_t revision) {
            Incoming page; page.revision = revision; page.pageOffset = uint32_t(offset);
            page.distant.stride = 64;
            page.distant.samplesX = page.distant.samplesY = largeSamples;
            const size_t count = std::min(size_t(1024), largePoints - offset);
            page.distant.corners.assign(count, {100, Material::Grass});
            page.distant.treeOccupancy.assign(count, 255);
            return page;
        };
        for (size_t offset = 0; offset < largePoints; offset += 1024)
            world.applyDistantPage(largePage(offset, 1));
        camera.position = {65536, 20, -65536};
        world.tick(.016f);
        require(std::abs(world.terrainY(32768, 32768) - 10) < .001f,
                "128km overview lost its last corner");
        forestCount = 0;
        for (const auto &p : forestPages(world.extract(camera))) forestCount += p->draws.size();
        require(forestCount > 10000 && forestCount <= 65536,
                "coarse overview lost forest density or exceeded the instance budget");
        auto firstLarge = largePage(0, 2), lastLarge = largePage(largePoints - 1, 2);
        firstLarge.distant.corners.front().height = 130;
        lastLarge.distant.corners.front().height = 170;
        world.applyDistantPage(firstLarge); world.applyDistantPage(lastLarge);
        require(std::abs(world.terrainY(0, 0) - 10) < .001f,
                "overview pages bypassed frame batching");
        world.tick(.016f);
        require(std::abs(world.terrainY(0, 0) - 13) < .001f &&
                std::abs(world.terrainY(32768, 32768) - 17) < .001f,
                "batched overview updates lost a revised page");
        ChunkData farChunk; farChunk.x = farChunk.y = 1023;
        farChunk.tileW = farChunk.tileH = 32;
        farChunk.corners.assign(33 * 33, {230, Material::Rock});
        world.applyChunk(farChunk); world.tick(.016f);
        require(world.loadedChunkCount() == 1 && world.terrainY(32760, 32760) == 23,
                "128km far-corner detail wrapped its coordinates or allocated unrelated chunks");
        world.unloadChunk(1023, 1023);
        require(world.loadedChunkCount() == 0, "128km far-corner detail was retained after unload");
        // Unrelated coastlines across a large world must not spend the whole
        // overview budget and flatten hills beneath the visible forest. Check
        // the emitted triangles, not just whether the source grid kept its peak.
        {
            snapshot.width = snapshot.height = 32768;
            snapshot.waterHeight = 0;
            world.applySnapshot(snapshot);
            DistantTerrain wooded;
            wooded.stride = 64;
            wooded.samplesX = wooded.samplesY = 513;
            wooded.corners.resize(513 * 513);
            wooded.treeOccupancy.assign(513 * 513, 0);
            for (int y = 0; y <= 512; ++y) for (int x = 0; x <= 512; ++x) {
                float metres = (x + y) % 2 ? 80.f : -80.f;
                if (std::abs(x - 256) <= 20 && std::abs(y - 256) <= 20) {
                    metres = 10 + 60 * std::max(0.f, 1 - std::abs(x - 252) / 3.f) +
                                  90 * std::max(0.f, 1 - std::abs(y - 260) / 3.f);
                    wooded.treeOccupancy[y * 513 + x] = 32;
                }
                wooded.corners[y * 513 + x] = {int(std::lround(metres * 10)), Material::ForestFloor};
            }
            world.applyDistant(wooded);
            camera.position = {256 * 256, 20, -256 * 256};
            world.extract(camera); world.tick(.016f);
            const auto hills = world.extract(camera);
            require(!forestPages(hills).empty(), "Large-world hill fixture has no distant forest");
            struct Triangle { glm::dvec3 a, b, c; };
            std::vector<Triangle> triangles;
            auto collectGround = [&](const graphics::Scene& scene) {
                triangles.clear();
                size_t sectors = 0;
                for (const auto& draw : terrainDraws(scene)) if (draw.flags & graphics::DistantGround) {
                    ++sectors;
                    const auto& mesh = *draw.mesh;
                    for (size_t i = 0; i < mesh.indices.size(); i += 3)
                        triangles.push_back({draw.position + glm::dvec3(mesh.vertices[mesh.indices[i]].position),
                                             draw.position + glm::dvec3(mesh.vertices[mesh.indices[i + 1]].position),
                                             draw.position + glm::dvec3(mesh.vertices[mesh.indices[i + 2]].position)});
                }
                require(sectors <= 64 && triangles.size() < 32768,
                        "Preserving wooded hills exceeded the overview geometry budget");
            };
            auto groundAt = [&](glm::dvec2 point) {
                for (const auto& t : triangles) {
                    if (point.x < std::min({t.a.x, t.b.x, t.c.x}) ||
                        point.x > std::max({t.a.x, t.b.x, t.c.x}) ||
                        point.y < std::min({t.a.z, t.b.z, t.c.z}) ||
                        point.y > std::max({t.a.z, t.b.z, t.c.z})) continue;
                    const double determinant = (t.b.z - t.c.z) * (t.a.x - t.c.x) +
                                               (t.c.x - t.b.x) * (t.a.z - t.c.z);
                    const double a = ((t.b.z - t.c.z) * (point.x - t.c.x) +
                                      (t.c.x - t.b.x) * (point.y - t.c.z)) / determinant;
                    const double b = ((t.c.z - t.a.z) * (point.x - t.c.x) +
                                      (t.a.x - t.c.x) * (point.y - t.c.z)) / determinant;
                    const double c = 1 - a - b;
                    if (std::min({a, b, c}) >= -.000001) return a * t.a.y + b * t.b.y + c * t.c.y;
                }
                throw std::runtime_error("Nearby wooded hill has no distant ground triangle");
            };
            collectGround(hills);
            double maximumHillError = 0;
            for (double y = 257.25; y <= 262.75; y += .5) for (double x = 249.25; x <= 254.75; x += .5)
                maximumHillError = std::max(maximumHillError,
                    std::abs(groundAt({x * 256, -y * 256}) - world.terrainY(float(x * 64), float(y * 64))));
            if (maximumHillError >= 2)
                std::cerr << "Maximum nearby hill error: " << maximumHillError << " m\n";
            require(maximumHillError < 2,
                    "Distant terrain flattened a nearby wooded hill under global shoreline pressure");
            // Even a single overview cell is bilinear while its triangles are
            // planar. Low coastal saddles disable cosmetic shader displacement,
            // letting this test measure the actual supporting surface directly.
            snapshot.width = snapshot.height = 2048;
            world.applySnapshot(snapshot);
            wooded.samplesX = wooded.samplesY = 33;
            wooded.corners.resize(33 * 33);
            wooded.treeOccupancy.assign(33 * 33, 0);
            for (int y = 0; y <= 32; ++y) for (int x = 0; x <= 32; ++x)
                wooded.corners[y * 33 + x] = {(x + y) % 2 ? 19 : 2, Material::ForestFloor};
            wooded.treeOccupancy[3 * 33 + 3] = 64;
            world.applyDistant(wooded);
            for (double cameraX : {0., 512., 0.}) {
                camera.position = {cameraX, 10, 0};
                world.extract(camera); world.tick(.016f);
                const auto forest = world.extract(camera);
                collectGround(forest);
                size_t rooted = 0;
                for (const auto& page : forestPages(forest)) for (const auto& draw : page->draws) {
                    const double ground = groundAt({draw.position.x, draw.position.z});
                    require(std::abs(draw.position.y + .75 - ground) < .005,
                            "Distant tree root detached from its emitted terrain triangle after a LOD change");
                    ++rooted;
                }
                require(rooted == 128, "Coarse saddle fixture lost its distant canopy representatives");
            }
        }
        // Rock replacement coverage extends well beyond the local effects,
        // on flat material tiles as well as exposed non-rock slopes.
        snapshot.width = 64; snapshot.height = 32; snapshot.waterHeight = -100;
        world.applySnapshot(snapshot);
        ChunkData rockChunk;
        rockChunk.tileW = rockChunk.tileH = 32;
        rockChunk.corners.assign(33*33, {100,Material::Grass});
        for (int x : {8,16,20}) rockChunk.corners[4*33+x].material = Material::Rock;
        rockChunk.corners[4*33+9].material = Material::LimestoneOutcrop;
        rockChunk.corners[4*33+10].material = Material::SlateOutcrop;
        rockChunk.corners[4*33+13].height = 180;
        world.applyChunk(rockChunk);
        for (int i = 0; i < 4; ++i) world.tick(.016f);
        camera.position = {2,11,-18};
        auto rockScene = world.extract(camera);
        auto hasRelief = [&](int x, int y) {
            for (const auto& d : rockScene.draws)
                if ((d.flags & graphics::TerrainRelief) && d.position.x == x*4 && d.position.z == -y*4)
                    return d.lodRange.y >= 68;
            return false;
        };
        require(hasRelief(8,4) && hasRelief(16,4), "flat rock replacement stopped at the old close range");
        require(hasRelief(9,4) && hasRelief(10,4), "limestone/slate coarse tiles were hidden without replacement geometry");
        require(hasRelief(12,4), "extended replacement omitted an exposed grass slope");
        require(!hasRelief(7,4) && !hasRelief(20,4), "rock range expanded ordinary ground or exceeded its bound");
        // Clutter must follow terrain edits, with a cutoff on the steepest part
        // of the bilinear tile rather than its averaged normal.
        camera.position = {50,11,-18};
        auto hasClutter = [&] {
            for (const auto& d : world.extract(camera).draws)
                if ((d.flags & graphics::GroundClutter) && d.position.x == 48 && d.position.z == -16)
                    return true;
            return false;
        };
        require(!hasClutter(), "clutter remains on a steep rock face");
        auto clutterHeights = [&](int a, int b, int c, int d) {
            rockChunk.corners[4*33+12] = {a, Material::Rock};
            rockChunk.corners[4*33+13].height = b;
            rockChunk.corners[5*33+12].height = c;
            rockChunk.corners[5*33+13].height = d;
            world.applyChunk(rockChunk);
            for (int i = 0; i < 4; ++i) world.tick(.016f);
        };
        clutterHeights(100,127,100,127);
        require(hasClutter(), "gentle rock lost its clutter below the slope cutoff");
        clutterHeights(100,129,100,129);
        require(!hasClutter(), "clutter survived just above the slope cutoff");
        clutterHeights(100,121,121,100);
        require(!hasClutter(), "averaged saddle slope incorrectly retained clutter");
        clutterHeights(100,100,100,100);
        require(hasClutter(), "flattening terrain did not restore clutter");
        // Four chunks meeting at a rock corner must cache exactly the same
        // displacement direction/coverage, even when their slopes differ.
        snapshot.width = snapshot.height = 64;
        world.applySnapshot(snapshot);
        for (int cy = 0; cy < 2; ++cy) for (int cx = 0; cx < 2; ++cx) {
            rockChunk.x = cx; rockChunk.y = cy;
            for (int y = 0; y <= 32; ++y) for (int x = 0; x <= 32; ++x) {
                const int wx = cx*32+x, wy = cy*32+y;
                rockChunk.corners[y*33+x] = {std::min(wx,32)*10+std::max(0,wx-32)*30+wy*20,Material::Rock};
            }
            world.applyChunk(rockChunk);
        }
        camera.position = {128,98,-128};
        auto sharedFrames = [&] {
            for (int i = 0; i < 4; ++i) world.tick(.016f);
            std::vector<glm::vec4> frames;
            const auto scene = world.extract(camera);
            for (const auto& draw : scene.draws) {
                if (!(draw.flags & graphics::TerrainRelief)) continue;
                const int x = int(draw.position.x/4), y = int(-draw.position.z/4);
                if ((x != 31 && x != 32) || (y != 31 && y != 32)) continue;
                const auto offset = graphics::terrainReliefWord(x == 31 ? 32 : 0, y == 31 ? 32 : 0);
                glm::vec4 frame;
                std::memcpy(&frame, &draw.terrain->words[offset], sizeof(frame));
                frames.push_back(frame);
            }
            return frames;
        };
        auto frames = sharedFrames();
        require(frames.size() == 4, "rock section omitted a shared chunk corner");
        for (const auto& frame : frames)
            require(frame == frames[0] && frame.w == 1 && frame.x < -.2f && frame.z > .2f,
                    "rock chunk borders disagreed on displacement direction or flattened their shared edge");
        world.setCorner(31,31,930,Material::Grass);
        frames = sharedFrames();
        require(frames.size() == 4, "material edit removed neighbouring rock tiles");
        for (const auto& frame : frames)
            require(frame == frames[0] && frame.w == 0,
                    "rock region boundary did not refresh across all four chunks");
        for(uint8_t type=189;type<=191;++type) {
            GroundItem hull; hull.id=9900+type; hull.type=ItemType(type);
            hull.tileX=hull.tileY=16; hull.floorZ=3;
            world.spawnItem(hull);
            VesselState ship; ship.id=hull.id; ship.type=type; ship.flags=5;
            ship.x=ship.y=64; ship.helm=0;
            const float deck=type==189?1.85f:type==190?2.1f:2.2f;
            ship.passengers.push_back({9999,1,-1,deck});
            world.vesselState(ship);
            world.vesselInput(9999,0,1,0,true);
            float previousY=16-.25f;
            for(int frame=0;frame<60;++frame) {
                if(frame && frame%6==0) {
                    ship.passengers[0].y=-1+frame/30.f;
                    world.vesselState(ship);
                }
                world.tickVessels(1/60.f);
                const auto pose=world.vesselPassengerPose(9999);
                require(pose.has_value(),"Deck passenger pose missing");
                require(pose->y>=previousY-.00001f,"Deck correction moved a walking player backwards");
                require((pose->y-previousY)*4<.09f,"Deck movement jumped between snapshots");
                require(std::abs(pose->z-(3+deck))<.001f,"Player feet sank below deck or ignored grounded hull height");
                previousY=pose->y;
            }
            require((previousY-(16-.25f))*4>1.6f,"Deck prediction stalled between snapshots");
            world.removeItem(hull.id);
        }
        // Delayed world-space updates must never move a passenger off a turning
        // hull or turn an idle passenger into a swimming/walking actor.
        GroundItem boat;boat.id=9800;boat.type=ItemType(189);boat.floorZ=3;
        world.spawnItem(boat);
        PlayerState passenger;passenger.id=9801;passenger.name="deck observer";
        world.addPlayer(passenger,false);
        VesselState moving;moving.id=boat.id;moving.type=189;moving.flags=4;
        moving.x=moving.y=64;moving.speed=2;moving.helm=9802;
        moving.passengers.push_back({passenger.id,.4f,-5.7f,3.2f});
        world.vesselInput(0,0,0,0,true);world.vesselState(moving);
        for(int frame=0;frame<180;++frame) {
            if(frame%6==0) {
                moving.x+=.2f;moving.yaw+=.02f;
                world.vesselState(moving);
            }
            world.movePlayer(passenger.id,0,0,-10,0); // stale ordinary pose
            world.tickVessels(1/60.f);world.tick(1/60.f);
            require(std::string(world.playerAnimation(passenger.id))=="idle","Hull motion selected a locomotion animation");
            const auto pose=world.vesselPassengerPose(passenger.id);
            require(pose && std::abs(pose->z-(world.waterMetres()+3.2f))<.001f && pose->x>15,"Ordinary pose detached passenger from hull");
        }
        // A real deck walk uses walking, then returns to idle at rest.
        moving.passengers[0].y+=.2f;world.vesselState(moving);
        world.tickVessels(.02f);world.tick(.02f);
        require(std::string(world.playerAnimation(passenger.id))=="walk","Deck movement did not select walking");
        world.tickVessels(.2f);world.tick(.2f);
        for(const auto& draw:world.extract(camera).draws)if(draw.object==passenger.id && draw.pose) {
            require(std::abs(draw.position.y-(world.waterMetres()+3.2f))<.001,
                    "Deck avatar incorrectly subtracts terrain footing clearance");
            const auto clip=std::find_if(draw.mesh->animations.begin(),draw.mesh->animations.end(),
                [](const auto& clip){return clip.name=="walk";});
            require(clip!=draw.mesh->animations.end(),"Deck fixture has no walk clip");
            const auto expected=graphics::animate(*draw.mesh,"walk",.2f/1.50f*clip->duration);
            for(size_t bone=0;bone<expected.size();++bone)for(int column=0;column<4;++column)
                require(glm::length((*draw.pose)[bone][column]-expected[bone][column])<.0005f,
                        "Deck gait used hull translation or tile units instead of deck metres");
            break;
        }
        world.tickVessels(.02f);world.tick(.02f);
        require(std::string(world.playerAnimation(passenger.id))=="idle","Stationary deck actor kept walking");
        // The local walker replays input continuously despite uneven snapshots.
        moving.speed=0;moving.flags=5;moving.yaw=0;world.vesselState(moving);
        world.tickVessels(.2f);
        world.vesselInput(passenger.id,0,1,0,true);
        float previousLocalY=-5.5f;
        for(int frame=0;frame<180;++frame) {
            if(frame && (frame%11==0 || frame%17==0)) {
                moving.passengers[0].y=-5.5f+frame/30.f;
                world.vesselState(moving);
            }
            world.tickVessels(1/60.f);
            const auto pose=world.vesselPassengerPose(passenger.id);
            require(pose.has_value(),"Local passenger lost during delayed updates");
            const float localY=pose->y*4-moving.y;
            require(localY>=previousLocalY-.0001f && localY-previousLocalY<.1f,"Uneven deck snapshots caused drift or a snap");
            previousLocalY=localY;
        }
        require(previousLocalY>0 && std::abs(world.vesselPassengerPose(passenger.id)->z-(world.waterMetres()+1.85f))<.001f,
                "Predicted walker could not reach caravel lower deck");
        // Membership removal immediately restores ordinary position updates.
        moving.passengers.clear();world.vesselState(moving);
        world.movePlayer(passenger.id,1,1,0,0);world.tickVessels(.02f);
        require(!world.vesselPassengerPose(passenger.id),"Disembarked actor retained attachment");
        world.removeItem(boat.id);world.removePlayer(passenger.id);
        snapshot.width=snapshot.height=32;snapshot.waterHeight=0;
        world.applySnapshot(snapshot);
        ChunkData sea;sea.tileW=sea.tileH=32;sea.corners.resize(33*33,{-30,Material::Sand});
        world.applyChunk(sea);
        GroundItem rocking;rocking.id=99001;rocking.type=ItemType(187);rocking.tileX=rocking.tileY=16;
        RenderPart hullPart;hullPart.type=187;rocking.renderParts.push_back(hullPart);
        world.spawnItem(rocking);
        VesselState afloat;afloat.id=rocking.id;afloat.type=187;afloat.x=afloat.y=64;afloat.flags=1;
        afloat.passengers.push_back({99002,.3f,.6f,.35f});world.vesselState(afloat);
        graphics::Camera boatCamera;boatCamera.position={64,3,-58};
        glm::dvec3 previousHull{};bool moved=false;
        for(int frame=0;frame<8;++frame) {
            world.tickVessels(.1f);
            const auto scene=world.extract(boatCamera);
            auto hull=std::find_if(scene.draws.begin(),scene.draws.end(),[&](const auto& d){return d.object==rocking.id;});
            require(hull!=scene.draws.end(),"Floating hull missing");
            auto feet=hull->position+glm::dvec3(hull->rotation*glm::vec3(.3f,.35f,-.6f));
            auto pose=world.vesselPassengerPose(99002);
            require(pose && glm::length(feet-glm::dvec3(pose->x*4,pose->z,-pose->y*4))<.0001,
                    "Passenger feet separated from rocking hull");
            require(std::abs(hull->rotation.x)+std::abs(hull->rotation.z)>.0001,"Floating boat did not rock");
            if(frame && glm::length(hull->position-previousHull)>.00001)moved=true;
            previousHull=hull->position;
        }
        require(moved,"Floating boat did not bob");
        rocking.floorZ=2;world.spawnItem(rocking);world.tickVessels(.1f);
        require(std::abs(world.vesselPassengerPose(99002)->z-2.35f)<.0001,"Grounded boat kept rocking");
        world.shutdown();
        std::cout << "PASS world streaming, stale epochs, terrain edits, building plans, partial walls, paving and "
                     "stump picking\n";
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
