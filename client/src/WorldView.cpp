#include "../../shared/Climate.h"
#include <filesystem>
#include <fstream>
#include "WorldView.h"
#include "Diving.h"
#include "AvatarSwimming.h"
#include "UnderwaterLife.h"
#include "CartMotion.h"
#include "GoldsmithingVisuals.h"
#include "VesselPrediction.h"
#include "VesselMotion.h"
#include "AmbientFish.h"
#include "Paths.h"
#include "render/Groundcover.h"
#include "ItemMeshes.h"
#include "ImportedModels.h"
#include "ExpansionVisuals.h"
#include "TerrainFooting.h"
#include "TerrainLocomotion.h"
#include "TerrainInspection.h"
#include "TerrainQuadtree.h"
#include "MiningGeometry.h"
#include "ConstructionGeometry.h"
#include "WoodcuttingGeometry.h"
#include "TreeImpostor.h"
#include "LightSources.h"
#include <algorithm>
#include <cmath>
#include <sstream>
#include <set>
#include <iostream>
#include <chrono>
#include <cstring>
#include <cstdlib>
#include <limits>
namespace yonder {
using namespace graphics;
namespace {
float gaitDuration(const Mesh& mesh,const char* name) {
    for(const auto& clip:mesh.animations)if(clip.name==name && clip.duration>0 && std::isfinite(clip.duration))return clip.duration;
    for(const auto& clip:mesh.animations)if(clip.name=="move" && clip.duration>0 && std::isfinite(clip.duration))return clip.duration;
    return 1;
}
void blendActorJoints(std::vector<JointPose>& pose,const std::vector<JointPose>& target,float weight) {
    if(pose.size()!=target.size() || weight<=0)return;
    for(size_t joint=0;joint<pose.size();++joint) {
        pose[joint].position=glm::mix(pose[joint].position,target[joint].position,weight);
        pose[joint].rotation=glm::slerp(pose[joint].rotation,target[joint].rotation,weight);
        pose[joint].scale=glm::mix(pose[joint].scale,target[joint].scale,weight);
    }
}
std::vector<JointPose> actorLocomotionPose(const Mesh& mesh,const ActorLocomotion& motion,bool blendRun=false) {
    std::vector<JointPose> walking;
    if(motion.weight>0) {
        walking=sampleAnimationPose(mesh,blendRun && motion.runWeight>=1?"run":"walk",
            motion.phase*gaitDuration(mesh,blendRun && motion.runWeight>=1?"run":"walk"));
        if(blendRun && motion.runWeight>0 && motion.runWeight<1) {
            const auto running=sampleAnimationPose(mesh,"run",motion.phase*gaitDuration(mesh,"run"));
            blendActorJoints(walking,running,motion.runWeight);
        }
        if(motion.weight>=1)return walking;
    }
    auto pose=sampleAnimationPose(mesh,"idle",float(std::fmod(motion.idleSeconds,gaitDuration(mesh,"idle"))));
    blendActorJoints(pose,walking,motion.weight);
    return pose;
}
// Actions keep their full authored recovery, then settle back into the gait.
// Only local rigid transforms are blended: blending skin matrices would shrink
// bent joints and make fitted armour detach from the body.
std::vector<JointPose> actorActionPose(const Mesh& mesh,const ActorLocomotion& motion,
        float attack,float seconds,float recovery,const std::vector<JointPose>& source,bool blendRun=false) {
    auto pose=actorLocomotionPose(mesh,motion,blendRun);
    if(attack>0) {
        const auto target=sampleAnimationPose(mesh,"attack",seconds,false);
        if(source.size()==target.size())pose=source;
        blendActorJoints(pose,target,glm::smoothstep(0.f,.10f,seconds));
    } else if(recovery>0) {
        const auto target=sampleAnimationPose(mesh,"attack",seconds,false);
        blendActorJoints(pose,target,glm::smoothstep(0.f,.14f,recovery));
    }
    return pose;
}
bool actorPoseBlending(const ActorLocomotion& motion,float attack,float seconds,float recovery,bool blendRun) {
    if(attack>0)return seconds<.10f;
    if(recovery>0)return true;
    return motion.weight>0 && (motion.weight<1 || (blendRun && motion.runWeight>0 && motion.runWeight<1));
}
void advanceActorAttack(float dt,float& attack,float& recovery) {
    if(dt<=0)return;
    if(attack>0) {
        const float remaining=attack-dt;
        attack=std::max(0.f,remaining);
        if(remaining<=0)recovery=std::max(0.f,.14f+remaining);
    } else recovery=std::max(0.f,recovery-dt);
}
int timberSpecies(ItemMaterial material) {
    return material==ItemMaterial::Willow?1:material==ItemMaterial::DatePalm?2:material==ItemMaterial::Kapok?3:0;
}
bool groundClutterTile(const TerrainPage& page, int x, int y) {
    const auto corner = y * 33 + x;
    const float h00 = glm::uintBitsToFloat(page.words[corner]), h10 = glm::uintBitsToFloat(page.words[corner+1]),
                h01 = glm::uintBitsToFloat(page.words[corner+33]), h11 = glm::uintBitsToFloat(page.words[corner+34]);
    // The bilinear gradient reaches its maximum at a corner. Checking the
    // steepest X and Z edges covers all four, including saddle-shaped tiles.
    // Above 35 degrees the embedded clumps intersect displaced rock visibly.
    constexpr float maxRise = 4.f * .700207538f; // 4 m tile * tan(35 degrees)
    const float dx = std::max(std::abs(h10-h00), std::abs(h11-h01)),
                dz = std::max(std::abs(h01-h00), std::abs(h11-h10));
    return dx*dx + dz*dz <= maxRise*maxRise;
}
// Keep eligibility and radius in sync with terrain_relief.slang/vertex.slang.
// Read the resident GPU page so a streamed neighbour or edit cannot make the
// CPU replacement selection disagree with coarse-terrain rejection.
bool rockReliefTile(const TerrainPage& page, int x, int y) {
    const uint32_t mask = page.words[terrainTileWord(x,y)];
    if (mask & 1792u) return false;
    if (exposedTerrainRock(mask & 255u)) return true;
    const auto corner = y * 33 + x;
    float h00 = glm::uintBitsToFloat(page.words[corner]), h10 = glm::uintBitsToFloat(page.words[corner+1]),
          h01 = glm::uintBitsToFloat(page.words[corner+33]), h11 = glm::uintBitsToFloat(page.words[corner+34]);
    float dx = std::max(std::abs(h10-h00),std::abs(h11-h01)),
          dz = std::max(std::abs(h01-h00),std::abs(h11-h10));
    return dx*dx+dz*dz > 18;
}
float landNoise(float x, float y) {
    int ix = int(std::floor(x)), iy = int(std::floor(y));
    float u = x - ix, v = y - iy;
    // Linear interpolation gives ridge crests a broken, geological profile.
    auto hash = [](int x, int y) {
        uint32_t h = uint32_t(x) * 1597334677u ^ uint32_t(y) * 3812015801u;
        h = (h ^ (h >> 16)) * 2246822519u;
        return float((h ^ (h >> 13)) >> 8) / 8388607.5f - 1.f;
    };
    return glm::mix(glm::mix(hash(ix, iy), hash(ix + 1, iy), u),
                    glm::mix(hash(ix, iy + 1), hash(ix + 1, iy + 1), u), v);
}
glm::dvec3 position(float x, float y, float z) { return {double(x) * 4, z, -double(y) * 4}; }
glm::quat yaw(float angle) { return glm::angleAxis(-angle, glm::vec3(0, 1, 0)); }
void quad(Mesh &mesh, glm::vec3 a, glm::vec3 b, glm::vec3 c, glm::vec3 d, glm::vec4 color = {1, 1, 1, 1}) {
    auto cross = glm::cross(b - a, c - a);
    if (glm::length(cross) < 1e-7f)
        cross = glm::cross(c - a, d - a);
    if (glm::length(cross) < 1e-7f)
        return;
    auto n = glm::normalize(cross);
    uint32_t start = uint32_t(mesh.vertices.size());
    glm::vec3 p[]{a, b, c, d};
    for (int i = 0; i < 4; ++i) {
        Vertex v;
        v.position = p[i];
        v.normal = n;
        v.uv = {i == 1 || i == 2 ? 1.f : 0.f, i >= 2 ? 1.f : 0.f};
        v.color = color;
        mesh.vertices.push_back(v);
    }
    mesh.indices.insert(mesh.indices.end(), {start, start + 1, start + 2, start, start + 2, start + 3});
}
int groundSurface(uint16_t type) {
    switch (type) {
    case 90:
    case 91:
        return 0;
    case 92:
    case 368:
        return 1;
    case 93:
    case 369:
        return 2;
    case 94:
    case 97:
    case 100:
    case 103:
    case 106:
    case 109:
    case 112:
    case 115:
    case 118:
    case 240:
        return 3;
    default:
        return -1;
    }
}
int pavingLayer(const GroundItem& item) {
    if (item.mineCell || item.pileCount) return -1;
    switch (uint16_t(item.type)) {
    case 90: case 91: return int(terrainMaterialCount);
    case 92: return int(terrainMaterialCount)+1;
    case 93: return int(terrainMaterialCount)+2;
    case 368: return 10; // Gravel uses the existing gravel ground maps.
    case 369: return 13; // Slate uses the existing slate ground maps.
    default: return -1;
    }
}
std::vector<float> packed(const Mesh &mesh) {
    std::vector<float> out;
    out.reserve(mesh.vertices.size() * 8);
    for (const auto &v : mesh.vertices)
        out.insert(out.end(),
                   {v.position.x, v.position.y, v.position.z, v.normal.x, v.normal.y, v.normal.z, v.uv.x, v.uv.y});
    return out;
}
std::shared_ptr<Mesh> unpack(const ConstructionMesh &source, const SurfaceMaterial &material) {
    auto mesh = std::make_shared<Mesh>();
    mesh->material = material;
    mesh->indices = source.indices;
    for (size_t i = 0; i < source.packed.size(); i += 8) {
        const auto *p = source.packed.data() + i;
        Vertex v;
        v.position = {p[0], p[1], p[2]};
        v.normal = {p[3], p[4], p[5]};
        v.uv = {p[6], p[7]};
        mesh->vertices.push_back(v);
    }
    mesh->bounds();
    return mesh;
}

} // namespace
WorldView::~WorldView() { shutdown(); }
void WorldView::init() {
    fallback_ = boxMesh({.25, .25, .25});
    mirrorSurface_=std::make_shared<Mesh>();
    quad(*mirrorSurface_,{-.38f,.18f,.045f},{.38f,.18f,.045f},{.38f,1.9f,.045f},{-.38f,1.9f,.045f});
    mirrorSurface_->material.metallic=1;mirrorSurface_->material.roughness=.03f;mirrorSurface_->bounds();
    ornateMirrorSurface_=std::make_shared<Mesh>();
    // Follow the arched opening and its central frame ornament.
    const float topX[]={-.342f,-.025f,0,.025f,.342f};
    const float topY[]={1.62f,1.657f,1.61f,1.657f,1.62f};
    for(int i=0;i<4;++i)quad(*ornateMirrorSurface_,{topX[i],.273f,.029f},{topX[i+1],.273f,.029f},
        {topX[i+1],topY[i+1],.029f},{topX[i],topY[i],.029f});
    ornateMirrorSurface_->material=mirrorSurface_->material;ornateMirrorSurface_->bounds();
    mirrorFrame_=std::make_shared<Mesh>();
    auto timber=[&](glm::vec3 size,glm::vec3 position) {
        auto box=boxMesh(size);uint32_t first=uint32_t(mirrorFrame_->vertices.size());
        for(auto v:box->vertices) {v.position+=position;v.color={.32f,.18f,.08f,1};mirrorFrame_->vertices.push_back(v);}
        for(auto i:box->indices)mirrorFrame_->indices.push_back(first+i);
    };
    timber({.08f,2,.09f},{-.42f,0,0});timber({.08f,2,.09f},{.42f,0,0});
    timber({.84f,.1f,.09f},{0,.08f,0});timber({.84f,.1f,.09f},{0,1.9f,0});
    timber({.14f,.08f,.55f},{-.36f,0,0});timber({.14f,.08f,.55f},{.36f,0,0});
    mirrorFrame_->bounds();
    for (int i = 0; i < 2; ++i) {
        const auto path = assetDir() + (i ? "/mine_timber" : "/mine_stone");
        auto &material = mineMaterials_[i];
        material.albedo = readTexture(path + "_albedo.png");
        material.normal = readTexture(path + "_normal.png", false);
        material.orm = readTexture(path + "_orm.png", false);
        material.roughness = 1;
        material.barkDepthMetres = i ? .009f : .065f;
    }
    stump_.reset();
    SurfaceMaterial plants;
    plants.albedo = readTexture(assetDir() + "/groundcover_albedo.png");
    plants.normal = readTexture(assetDir() + "/groundcover_normal.png", false);
    plants.orm = readTexture(assetDir() + "/groundcover_orm.png", false);
    plants.roughness = 1;
    for (int level = 0; level < 2; ++level)
        for (int kind = 0; kind < groundcoverKindCount; ++kind)
            groundcover_[level][kind] = groundcoverMesh(kind, level == 0, plants);
    skyMesh_ = boxMesh({1, 1, 1});
    for (auto &vertex : skyMesh_->vertices)
        vertex.position.y -= .5f;
    skyMesh_->bounds();
    rainMesh_ = rainVolumeMesh();
    flameMesh_ = std::make_shared<Mesh>();
    quad(*flameMesh_, {-.5f, 0, 0}, {.5f, 0, 0}, {.5f, 1, 0}, {-.5f, 1, 0});
    flameMesh_->bounds();
    const std::string root = assetDir();
    assetFuture_ = std::async(std::launch::async, [root] {
        std::map<std::string, std::shared_ptr<Mesh>> out;
        std::array<std::vector<glm::vec3>,4> felledSupport;
        auto load = [&](const std::string &name, const char *normal = nullptr, const char *orm = nullptr) {
            try {
                auto m = readYms(root + "/" + name + ".yms");
                if (normal)
                    m->material.normal = readTexture(root + "/" + normal, false);
                if (orm)
                    m->material.orm = readTexture(root + "/" + orm, false);
                out[name] = std::move(m);
            } catch (const std::exception &e) {
                std::cerr << "Asset " << name << ": " << e.what() << '\n';
            }
        };
        load("player", "player_normal.png", "player_orm.png");
        load("player_dead", "player_normal.png", "player_orm.png");
        for(const auto* name : {"player", "player_dead"}) if(out.count(name)) {
            out[name]->material.metallic=1;
            out[name]->material.roughness=1;
        }
        for (int type=242;type<292;++type) {
            const auto key="worn_"+std::to_string(type);
            if(std::filesystem::exists(root+"/"+key+".yms")) {
                load(key,(key+"_normal.png").c_str(),(key+"_orm.png").c_str());
                if(out.count(key)) {out[key]->material.metallic=1;out[key]->material.roughness=1;}
                const auto ground="dropped_"+std::to_string(type);
                if(std::filesystem::exists(root+"/"+ground+".yms")) {
                    load(ground,(key+"_normal.png").c_str(),(key+"_orm.png").c_str());
                    if(out.count(ground)) {out[ground]->material.metallic=1;out[ground]->material.roughness=1;}
                }
            }
        }
        load("wooden-fence");
        load("crude-knife");
        if(std::filesystem::exists(root+"/item_pile.yms")) {
            load("item_pile","item_pile_normal.png","item_pile_orm.png");
            if(out.count("item_pile")) {
                out["item_pile"]->material.metallic=1;
                out["item_pile"]->material.roughness=1;
            }
        }
        for (int i = 0; i < 3; ++i)
            load("pine_lod" + std::to_string(i), "pine_normal.png");
        for (const auto &def : kImportedModels) {
            auto name = std::string("model_") + def.key;
            load(name, def.normal, def.orm);
            if (out.count(name)) {
                auto &m = out[name]->material;
                m.metallic = def.metallic;
                m.roughness = def.roughness;
                m.normalScale = def.normalScale;
                m.petalTint = (def.type >= 198 && def.type <= 207) || def.type == 214 || (def.type >= 229 && def.type <= 231);
            }
        }
        for (int lod = 1; lod < 3; ++lod)
            if (out.count("pine_lod0") && out.count("pine_lod" + std::to_string(lod)))
                out.at("pine_lod" + std::to_string(lod))->material.albedo = out.at("pine_lod0")->material.albedo;
        if (out.count("pine_lod0")) {
            auto pine = out["pine_lod0"];
            for (int lod = 0; lod < 3; ++lod)
                if (out.count("pine_lod" + std::to_string(lod)))
                    out.at("pine_lod" + std::to_string(lod))->optimizeCache = true;
            if (!std::getenv("YONDER_NO_BARK_RELIEF"))
                pine->material.barkDepthMetres = .015f;
            auto card = std::make_shared<Mesh>();
            const float radius = std::max({std::abs(pine->minimum.x), std::abs(pine->maximum.x),
                                           std::abs(pine->minimum.z), std::abs(pine->maximum.z)});
            const float height = pine->maximum.y - pine->minimum.y;
            quad(*card, {-radius, 0, 0}, {radius, 0, 0}, {radius, height, 0}, {-radius, height, 0});
            for (auto &v : card->vertices)
                v.uv.y = 1 - v.uv.y;
            card->material.albedo = readTexture(root + "/pine-card.png");
            cutoutMipmaps(*card->material.albedo);
            card->bounds();
            out["pine_impostor"] = card;
            auto cuts = woodcuttingMeshes(packed(*pine), pine->indices);
            auto stump = unpack(cuts.stump.bark, pine->material);
            auto cap = unpack(cuts.stump.cut, {});
            for (auto &v : cap->vertices)
                v.color = {.64, .43, .22, 1};
            out["stump_cut"] = cap;
            out["stump"] = stump;
            // Match the standing tree without paying for its 55k-triangle close
            // crown. LOD1 keeps the branches and needles at about 7.6k triangles.
            auto fallenSource=out.count("pine_lod1")?out.at("pine_lod1"):pine;
            auto fallen=woodcuttingMeshes(packed(*fallenSource),fallenSource->indices);
            auto bark=unpack(fallen.felled.bark,pine->material);
            auto leavesMaterial=pine->material;
            leavesMaterial.barkDepthMetres=0;
            auto leaves=unpack(fallen.felled.leaves,leavesMaterial);
            auto end=unpack(fallen.felled.cut,{});
            bark->optimizeCache=leaves->optimizeCache=end->optimizeCache=true;
            out["felled_bark"]=std::move(bark);
            out["felled_leaves"]=std::move(leaves);
            out["felled_cut"]=std::move(end);
            for(const auto& p:fallen.felledSupport)felledSupport[0].emplace_back(p[0],p[1],p[2]);
            // Separate canopy and bark so leaf pixels never pay for parallax loops.
            for (int part = 0; part < 2; ++part) {
                auto mesh = std::make_shared<Mesh>();
                mesh->material = pine->material;
                mesh->optimizeCache = true;
                if (part)
                    mesh->material.barkDepthMetres = 0;
                std::vector<uint32_t> remap(pine->vertices.size(), UINT32_MAX);
                for (size_t triangle = 0; triangle < pine->indices.size(); triangle += 3) {
                    float u = 0;
                    for (int corner = 0; corner < 3; ++corner)
                        u += pine->vertices[pine->indices[triangle + corner]].uv.x;
                    if (int(u / 3 >= .5f) != part)
                        continue;
                    for (int corner = 0; corner < 3; ++corner) {
                        auto index = pine->indices[triangle + corner];
                        if (remap[index] == UINT32_MAX) {
                            remap[index] = uint32_t(mesh->vertices.size());
                            mesh->vertices.push_back(pine->vertices[index]);
                        }
                        mesh->indices.push_back(remap[index]);
                    }
                }
                mesh->bounds();
                if (!part) mesh->crawlPaths = wildlife::trunkPaths(*mesh);
                out[part ? "pine_leaves" : "pine_bark"] = std::move(mesh);
            }
        }
        for(int species=1;species<=3;++species) {
            const auto suffix="_"+std::to_string(species),name="biome_tree"+suffix;
            auto tree=biomeTreeMesh(uint8_t(species)),low=biomeTreeMesh(uint8_t(species),1);
            // Kapok buttresses overlap near the ground. The exposed trunk
            // above them gives continuous, unobstructed attachment strips.
            tree->crawlPaths=wildlife::trunkPaths(*tree,species==3?1.8f:.65f);
            out[name]=tree;out[name+"_lod1"]=low;out[name+"_impostor"]=treeImpostor(*tree);
            const auto cuts=woodcuttingMeshes(packed(*low),low->indices);
            out["stump"+suffix]=unpack(cuts.stump.bark,tree->material);
            out["stump_cut"+suffix]=unpack(cuts.stump.cut,{});
            out["felled_bark"+suffix]=unpack(cuts.felled.bark,tree->material);
            out["felled_leaves"+suffix]=unpack(cuts.felled.leaves,tree->material);
            out["felled_cut"+suffix]=unpack(cuts.felled.cut,{});
            for(const auto& p:cuts.felledSupport)felledSupport[species].emplace_back(p[0],p[1],p[2]);
        }
        for (uint32_t type = 0; type < kItemTypeCount; ++type)
            if (type==229 || type==459 || std::none_of(std::begin(kImportedModels), std::end(kImportedModels),
                             [&](const auto &model) { return model.type == type; }))
                out["primitive_" + std::to_string(type)] = primitiveItemMesh(uint16_t(type));
        return LoadedAssets{std::move(out),std::move(felledSupport)};
    });
    try {
        auto sheet = readTexture(root + "/ground-surfaces.png");
        const int cells[]{0, 2, 3, 4};
        for (int i = 0; i < 4; ++i) {
            auto texture = std::make_shared<Texture>();
            texture->width = sheet->width / 3;
            texture->height = sheet->height / 2;
            texture->rgba.resize(size_t(texture->width) * texture->height * 4);
            for (int y = 0; y < texture->height; ++y)
                std::copy_n(sheet->rgba.data() +
                                ((cells[i] / 3 * texture->height + y) * sheet->width + cells[i] % 3 * texture->width) *
                                    4,
                            texture->width * 4, texture->rgba.data() + y * texture->width * 4);
            surfaceTextures_[i] = texture;
        }
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
    }
    for (size_t i = 0; i < terrainTextures_.size(); ++i)
        try {
            terrainTextures_[i] = readTexture(root + "/" + terrainTraits[i].texture + ".jpg");
            if (i>=19) { // Retain source detail, with distinct biome colour palettes.
                auto& pixels=terrainTextures_[i]->rgba;
                const glm::vec3 tint=i==19?glm::vec3(1.05f,1.03f,.85f):i==20?glm::vec3(1.15f,.94f,.67f):glm::vec3(.58f,.86f,.55f);
                for(size_t p=0;p<pixels.size();p+=4)for(int c=0;c<3;++c)
                    pixels[p+c]=uint8_t(std::min(255.f,pixels[p+c]*tint[c]));
            }
        } catch (const std::exception &e) {
            std::cerr << e.what() << '\n';
        }
    auto array = std::make_shared<Texture>();
    array->width = array->height = 620;
    array->layers = terrainTextures_.size()+3;
    array->array = true;
    array->rgba.clear();
    for (const auto &texture : terrainTextures_) {
        if (!texture || texture->width != 620 || texture->height != 620)
            throw std::runtime_error("Terrain textures must be 620 by 620");
        array->rgba.insert(array->rgba.end(), texture->rgba.begin(), texture->rgba.end());
    }
    // Install the authored packed-dirt/cobble/slab textures in the ground array.
    // Resample the atlas cells once, instead of drawing a second tile mesh.
    for (int i=0;i<3;++i) {
        const auto& texture=surfaceTextures_[i];
        if (!texture) throw std::runtime_error("Missing paved ground texture");
        for (uint32_t y=0;y<array->height;++y) for (uint32_t x=0;x<array->width;++x) {
            const float u=(x+.5f)*texture->width/array->width-.5f;
            const float v=(y+.5f)*texture->height/array->height-.5f;
            const int ix=int(std::floor(u)),iy=int(std::floor(v));
            const float fx=u-ix,fy=v-iy;
            auto sample=[&](int sx,int sy,int c) {
                sx=std::clamp(sx,0,int(texture->width)-1);sy=std::clamp(sy,0,int(texture->height)-1);
                return float(texture->rgba[(sy*texture->width+sx)*4+c]);
            };
            for (int c=0;c<4;++c)
                array->rgba.push_back(uint8_t(std::lround(glm::mix(
                    glm::mix(sample(ix,iy,c),sample(ix+1,iy,c),fx),
                    glm::mix(sample(ix,iy+1,c),sample(ix+1,iy+1,c),fx),fy))));
        }
    }
    terrainGrid_ = std::make_shared<Mesh>();
    terrainGrid_->material.terrainArray = array;
    auto detail = std::make_shared<Texture>();
    detail->width = detail->height = 620;
    detail->layers = array->layers;
    detail->array = true;
    detail->srgb = false;
    detail->rgba.clear();
    for (const auto &trait : terrainTraits) {
        auto map = readTexture(root + "/" + trait.texture + "_detail.png", false);
        if (map->width != 620 || map->height != 620)
            throw std::runtime_error("Terrain detail textures must be 620 by 620");
        detail->rgba.insert(detail->rgba.end(), map->rgba.begin(), map->rgba.end());
    }
    for (size_t i=0;i<3*size_t(detail->width)*detail->height;++i)
        detail->rgba.insert(detail->rgba.end(),{128,128,230,128});
    terrainGrid_->material.terrainDetail = detail;
    for (uint32_t y = 0; y < 32; ++y)
        for (uint32_t x = 0; x < 32; ++x)
            for (int sy = 0; sy < 2; ++sy)
                for (int sx = 0; sx < 2; ++sx) {
                    float xx = x + sx * .5f, yy = y + sy * .5f;
                    size_t first = terrainGrid_->vertices.size();
                    quad(*terrainGrid_, {xx * 4, 0, -yy * 4}, {(xx + .5f) * 4, 0, -yy * 4},
                         {(xx + .5f) * 4, 0, -(yy + .5f) * 4}, {xx * 4, 0, -(yy + .5f) * 4});
                    for (size_t i = first; i < terrainGrid_->vertices.size(); ++i) {
                        auto &v = terrainGrid_->vertices[i];
                        v.uv = {v.position.x * .5f, -v.position.z * .5f};
                        v.joints = {x, y, 0, 0};
                    }
                }
    terrainGrid_->bounds();
    terrainRelief_ = terrainReliefMesh(terrainGrid_->material);
    for (uint32_t i = 0; i < groundClutter_.size(); ++i) {
        groundClutter_[i] = groundClutterMesh(i, terrainGrid_->material);
        for (const auto& vertex : groundClutter_[i]->vertices)
            if (vertex.color.a == 2 && !clutterStones_[i].count(clutterRoot(vertex))) {
                const auto root = clutterRoot(vertex);
                clutterStones_[i][root] = clutterSubset(*groundClutter_[i], [root](const auto& v) {
                    return v.color.a == 2 && clutterRoot(v) == root;
                });
            }
    }
    grassVolume_ = grassVolumeMesh();
    groundDust_ = groundDustMesh();
}
void WorldView::shutdown() {
    if (assetFuture_.valid())
        assetFuture_.wait();
}
void WorldView::applySnapshot(const ZoneSnapshot &snap) {
    environment_.clear();
    width_ = snap.width;
    height_ = snap.height;
    chunkSize_ = snap.chunkSize ? snap.chunkSize : 32;
    waterHeight_ = snap.waterHeight;
    ++revision_;
    corners_.reset(width_, height_);
    streams_.clear();
    distantPages_.reset();
    distantPagesPending_ = false;
    distant_ = {};
    distantMaterials_.reset();
    distantErrors_ = {};
    chunks_.clear();
    decorationKicks_.clear();
    kickedClutter_.clear();
    footprints_.clear();
    footInitialized_ = false;
    wetness_ = rainTarget_ = 0;
    trees_.clear();
    vegetation_.clear();
    vegetationTrees_.clear();
    dirtyVegetation_.clear();
    items_.clear();
    itemPiles_.clear();
    vessels_.clear();
    vesselPassengerShips_.clear();
    vesselPassengerPoses_.clear();
    vesselClock_=0;
    players_.clear(); equipment_.clear();resting_.clear();avatarReviewClip_.clear();avatarReviewTime_=-1;
    walls_.clear();
    treeAt_.clear();
    movementSections_.clear();
    roofHeights_.clear();
    shelters_.clear();
    lockedEdges_.clear();
    animalRefresh_.clear();
    fishSchools_.clear();
    invalidateWildlife();
    wildlifeClockReady_ = false;
    wildlifeAge_ = 0;
    dirtyChunks_.clear();
    dirtySurfaces_.clear();
    distantPatches_.clear();
    distantForestGround_.clear();
    distantForest_.clear();
    forestCamera_ = glm::ivec2(-1);
    forestDirty_ = true;
    waterMesh_.reset();
    distantDirty_ = false;
    clearHighlight();
    for (const auto &p : snap.players)
        addPlayer(p, false);
    if (width_ && height_) {
        waterMesh_ = std::make_shared<Mesh>();
        // Quarter-metre cells beside the camera, then half/one-metre cells
        // toward the skirts. Shared rows prevent cracks between resolutions.
        auto waterCoordinate = [](int vertex) {
            int i = std::abs(vertex - 128);
            float distance = i <= 64 ? i * .25f : i <= 96 ? 16 + (i - 64) * .5f : 32 + (i - 96);
            return vertex < 128 ? -distance : distance;
        };
        for (int y = 0; y <= 256; ++y)
            for (int x = 0; x <= 256; ++x) {
                Vertex vertex;
                vertex.position = {waterCoordinate(x), 0, waterCoordinate(y)};
                waterMesh_->vertices.push_back(vertex);
            }
        for (uint32_t y = 0; y < 256; ++y)
            for (uint32_t x = 0; x < 256; ++x) {
                uint32_t a = y * 257 + x;
                waterMesh_->indices.insert(waterMesh_->indices.end(), {a, a + 257, a + 1, a + 1, a + 257, a + 258});
            }
        // Displacement fades to zero at this boundary; distant skirts share a flat edge.
        for (int side = 0; side < 4; ++side) {
            auto rotate = [side](glm::vec3 p) {
                for (int i = 0; i < side; ++i)
                    p = {p.z, p.y, -p.x};
                return p;
            };
            quad(*waterMesh_, rotate({-64, 0, -64}), rotate({64, 0, -64}), rotate({12000, 0, -12000}),
                 rotate({-12000, 0, -12000}));
        }
        waterMesh_->minimum = {-12000, -.36f, -12000};
        waterMesh_->maximum = {12000, .36f, 12000};
    }
}
bool WorldView::contains(const Chunk &c, uint16_t x, uint16_t y) const {
    return x >= c.x * chunkSize_ && x < c.x * chunkSize_ + c.w && y >= c.y * chunkSize_ && y < c.y * chunkSize_ + c.h;
}
bool WorldView::tileLoaded(int x, int y) const {
    return x >= 0 && y >= 0 && x < width_ && y < height_ &&
           chunks_.count(key(uint16_t(x / chunkSize_), uint16_t(y / chunkSize_)));
}
bool WorldView::initialViewReady(float tileX, float tileY) const {
    if (!std::isfinite(tileX) || !std::isfinite(tileY) ||
        tileX < 0 || tileY < 0 || tileX >= width_ || tileY >= height_)
        return false;
    // Include ground across a nearby chunk boundary. A terrain header alone
    // is insufficient: its scenery pages and prepared render page must exist.
    const int x = int(tileX), y = int(tileY);
    for (int ty = std::max(0, y - 2); ty <= std::min(int(height_) - 1, y + 2); ++ty)
        for (int tx = std::max(0, x - 2); tx <= std::min(int(width_) - 1, x + 2); ++tx) {
            auto chunk = chunks_.find(key(uint16_t(tx / chunkSize_), uint16_t(ty / chunkSize_)));
            if (chunk == chunks_.end() || !chunk->second.objectsComplete || !chunk->second.page)
                return false;
        }
    return true;
}
void WorldView::applyLockEdges(const std::vector<Wall>& edges, bool reset) {
    if (reset) lockedEdges_.clear();
    for (const auto& edge:edges) lockedEdges_.insert(movementEdge(edge.kind==EdgeKind::Vertical,edge.x,edge.y));
}
bool WorldView::applyEcology(const Incoming& m) {
    const auto k=key(m.chunk.x,m.chunk.y);auto it=chunks_.find(k);
    if(it==chunks_.end()) return false;
    const auto previous=it->second.ecology.cells;
    const auto oldSprings=it->second.ecology.springs;
    const auto result=it->second.ecology.apply(m.ecology);
    if(result==EcologySurface::Result::Applied) {
        // Only affected material borders need preparation. Physical corners,
        // collision, object streams and tree geometry remain resident.
        std::array<bool,9> affected{};
        if(oldSprings!=it->second.ecology.springs)affected[4]=true;
        for(unsigned i=0;i<previous.size();++i) if(previous[i]!=it->second.ecology.cells[i]) {
            const int x=i%32,y=i/32;
            for(int dy=(y==0 ? -1 : 0);dy<=(y==31 ? 1 : 0);++dy)
                for(int dx=(x==0 ? -1 : 0);dx<=(x==31 ? 1 : 0);++dx)
                    affected[(dy+1)*3+dx+1]=true;
        }
        for (int dy=-1;dy<=1;++dy) for (int dx=-1;dx<=1;++dx) {
            const int x=int(m.chunk.x)+dx,y=int(m.chunk.y)+dy;
            if(affected[(dy+1)*3+dx+1] && x>=0 && y>=0) {
                const auto neighbour=key(uint16_t(x),uint16_t(y));
                if(chunks_.count(neighbour)) dirtySurfaces_.insert(neighbour);
            }
        }
    }
    return result==EcologySurface::Result::Recover;
}
uint8_t WorldView::ecologicalSurface(float x,float y) const {
    if(x<0 || y<0 || x>=width_ || y>=height_) return 0;
    auto it=chunks_.find(key(uint16_t(x)/32,uint16_t(y)/32));
    return effectiveTerrainSurface(corners_,width_,height_,x,y,
        it==chunks_.end() ? nullptr : &it->second.ecology);
}

void WorldView::applyChunk(const ChunkData &chunk) {
    uint32_t ox = uint32_t(chunk.x) * chunkSize_, oy = uint32_t(chunk.y) * chunkSize_;
    if (ox >= width_ || oy >= height_ || chunkSize_ != 32 || chunk.tileW != std::min<uint32_t>(32, width_ - ox) ||
        chunk.tileH != std::min<uint32_t>(32, height_ - oy))
        return;
    if (!corners_.apply(uint16_t(ox), uint16_t(oy), chunk.tileW, chunk.tileH, chunk.corners))
        return;
    invalidateWildlife();
    auto &c = chunks_[key(chunk.x, chunk.y)];
    c.x = chunk.x;
    c.y = chunk.y;
    c.habitat = chunk.habitat;
    c.w = chunk.tileW;
    c.h = chunk.tileH;
    c.revision = ++revision_;
    c.objectsComplete = true;
    invalidateDistantForest(chunk.x, chunk.y);
    // Shared border corners can also affect trees in adjacent chunks.
    for (int x = int(chunk.x) - 1; x <= int(chunk.x) + 1; ++x)
        for (int y = int(chunk.y) - 1; y <= int(chunk.y) + 1; ++y)
            if (x >= 0 && y >= 0)
                dirtyVegetation_.insert(key(uint16_t(x), uint16_t(y)));
    for (int dx = -1; dx <= 1; ++dx)
        for (int dy = -1; dy <= 1; ++dy) {
            auto neighbor = chunks_.find(key(uint16_t(int(c.x) + dx), uint16_t(int(c.y) + dy)));
            if (neighbor != chunks_.end()) {
                neighbor->second.revision = ++revision_;
                dirtyChunks_.insert(neighbor->first);
            }
        }
    for (const auto &w : chunk.walls)
        addWall(w);
    for (const auto &item : chunk.items)
        spawnItem(item);
    for (const auto &tree : chunk.trees)
        spawnTree(tree);
    // A streamed neighbour supplies the outside bank's height/material at a
    // chunk-edge entrance, which may have been built before that page arrived.
    for (auto& [id,item] : items_)
        if (item.def.mine.entrance && int(item.def.tileX)>=int(ox)-1 && item.def.tileX<=ox+c.w &&
            int(item.def.tileY)>=int(oy)-1 && item.def.tileY<=oy+c.h)
            buildItem(item);
    distantDirty_ = true;
}
void WorldView::beginChunk(const Incoming &m) {
    auto k = key(m.chunk.x, m.chunk.y);
    if (!streams_.canBegin(k, m.revision))
        return;
    std::vector<Item> retained;
    for (auto it = items_.begin(); it != items_.end();) {
        if ((it->first >> 56) == 5 && it->second.def.tileX / chunkSize_ == m.chunk.x &&
            it->second.def.tileY / chunkSize_ == m.chunk.y) {
            retained.push_back(std::move(it->second));
            it = items_.erase(it);
        } else
            ++it;
    }
    unloadChunk(m.chunk.x, m.chunk.y);
    for (auto &item : retained) {
        animalRefresh_[k].insert(item.def.id);
        items_[item.def.id] = std::move(item);
    }
    applyChunk(m.chunk);
    if (chunks_.count(k)) {
        chunks_.at(k).objectsComplete = false;
        streams_.begin(k, m.revision);
    }
}
void WorldView::applyObjectPage(const Incoming &m) {
    auto k = key(m.chunk.x, m.chunk.y);
    if (!streams_.page(k, m.revision, m.pageOffset,
                       uint32_t(m.chunk.walls.size() + m.chunk.items.size() + m.chunk.trees.size()), m.pageLast))
        return;
    auto chunk = chunks_.find(k);
    if (chunk == chunks_.end())
        return;
    for (const auto &w : m.chunk.walls) {
        const auto &c = chunk->second;
        uint32_t ox = c.x * chunkSize_, oy = c.y * chunkSize_;
        if (w.kind == EdgeKind::Horizontal ? w.x >= ox && w.x < ox + c.w && w.y >= oy && w.y <= oy + c.h
                                           : w.x >= ox && w.x <= ox + c.w && w.y >= oy && w.y < oy + c.h)
            addWall(w);
    }
    for (const auto &item : m.chunk.items) {
        if (contains(chunk->second, item.tileX, item.tileY)) {
            spawnItem(item);
            animalRefresh_[k].erase(item.id);
        }
    }
    for (const auto &tree : m.chunk.trees)
        if (contains(chunk->second, tree.tileX, tree.tileY))
            spawnTree(tree);
    if (m.pageLast) {
        chunk->second.objectsComplete = true;
        invalidateWildlife();
        forestDirty_ = true;
        auto pending = animalRefresh_.find(k);
        if (pending != animalRefresh_.end()) {
            for (auto id : pending->second) {
                auto i = items_.find(id);
                if (i != items_.end() && contains(chunk->second, i->second.def.tileX, i->second.def.tileY))
                    removeItem(id);
            }
            animalRefresh_.erase(pending);
        }
    }
}
void WorldView::unloadChunk(uint16_t x, uint16_t y) {
    environment_.erase({x,y});
    invalidateWildlife();
    auto k = key(x, y);
    auto found = chunks_.find(k);
    streams_.unload(k);
    invalidateDistantForest(x, y);
    animalRefresh_.erase(k);
    if (found == chunks_.end())
        return;
    auto c = found->second;
    std::vector<EntityId> remove;
    for (auto &[id, item] : items_)
        if (contains(c, item.def.tileX, item.def.tileY))
            remove.push_back(id);
    for (auto id : remove)
        removeItem(id);
    remove.clear();
    auto indexed = vegetationTrees_.find(k);
    if (indexed != vegetationTrees_.end())
        remove.assign(indexed->second.begin(), indexed->second.end());
    for (auto id : remove)
        removeTree(id);
    for(auto it=fishSchools_.begin();it!=fishSchools_.end();) {
        auto tx=int(it->first&65535),ty=int(it->first>>16);
        if(tx/32==x && ty/32==y)it=fishSchools_.erase(it);else ++it;
    }
    chunks_.erase(k);
    corners_.unload(x * chunkSize_, y * chunkSize_);
    dirtyChunks_.erase(k);
    dirtySurfaces_.erase(k);
    for (int dx = -1; dx <= 1; ++dx)
        for (int dy = -1; dy <= 1; ++dy) {
            auto neighbor = chunks_.find(key(uint16_t(int(x) + dx), uint16_t(int(y) + dy)));
            if (neighbor != chunks_.end()) {
                neighbor->second.revision = ++revision_;
                dirtyChunks_.insert(neighbor->first);
            }
        }
    for (auto it = walls_.begin(); it != walls_.end();) {
        const auto &w = it->second;
        bool covered = false;
        for (const auto &[ck, chunk] : chunks_) {
            uint32_t ox = chunk.x * chunkSize_, oy = chunk.y * chunkSize_;
            covered |= w.kind == EdgeKind::Horizontal
                           ? w.x >= ox && w.x < ox + chunk.w && w.y >= oy && w.y <= oy + chunk.h
                           : w.x >= ox && w.x <= ox + chunk.w && w.y >= oy && w.y < oy + chunk.h;
        }
        if (!covered)
            it = walls_.erase(it);
        else
            ++it;
    }
    distantDirty_ = true;
}
void WorldView::markTerrain(uint16_t x, uint16_t y) {
    invalidateWildlife();
    for(int cx=std::max(0,int(x)-1)/32;cx<=x/32;++cx)for(int cy=std::max(0,int(y)-1)/32;cy<=y/32;++cy)
        if(auto it=environment_.find({cx,cy});it!=environment_.end()){it->second.snow.reset();it->second.ice.reset();}
    invalidateDistantForest(x / chunkSize_, y / chunkSize_);
    for (int tx = std::max(0, int(x) - 1); tx <= x; ++tx)
        for (int ty = std::max(0, int(y) - 1); ty <= y; ++ty)
            dirtyVegetation_.insert(key(uint16_t(tx / chunkSize_), uint16_t(ty / chunkSize_)));
    for (auto &[k, c] : chunks_) {
        int ox = c.x * chunkSize_, oy = c.y * chunkSize_;
        if (int(x) >= ox - 1 && int(x) <= ox + c.w + 1 && int(y) >= oy - 1 && int(y) <= oy + c.h + 1) {
            c.revision = ++revision_;
            dirtyChunks_.insert(k);
        }
    }
}
void WorldView::setCorner(uint16_t x, uint16_t y, int32_t h, Material m) {
    if (!corners_.edit(x, y, {h, m}))
        return;
    markTerrain(x, y);
    distantDirty_ = !distant_.corners.empty();
    for (auto &[id, item] : items_) {
        const float ox = item.def.tileX + item.def.ox, oy = item.def.tileY + item.def.oy;
        bool affected = std::abs(ox - x) <= 1 && std::abs(oy - y) <= 1;
        for (const auto &part : item.parts) {
            if (affected)
                break;
            const auto mesh = model(part.type);
            const float radius = (std::max(std::abs(mesh->minimum.x), std::abs(mesh->maximum.x)) * std::abs(part.sx) +
                                  std::max(std::abs(mesh->minimum.z), std::abs(mesh->maximum.z)) * std::abs(part.sz)) /
                                     4.f +
                                 1.f;
            affected = std::abs(ox + part.x / 4.f - x) <= radius && std::abs(oy + part.z / 4.f - y) <= radius;
        }
        if (affected)
            buildItem(item);
    }
}
void WorldView::addWall(const Wall &w) {
    walls_[movementEdge(w.kind == EdgeKind::Vertical, w.x, w.y)] = w;
    markTerrain(w.x, w.y);
}
void WorldView::removeWall(const Wall &w) {
    walls_.erase(movementEdge(w.kind == EdgeKind::Vertical, w.x, w.y));
    markTerrain(w.x, w.y);
}
bool WorldView::shelteredAt(float tileX, float tileY, float z) const {
    const auto roof = roofHeights_.find(key(uint16_t(tileX), uint16_t(tileY)));
    if (roof != roofHeights_.end() && z < roof->second) return true;
    for (const auto id : shelters_) {
        const auto found = items_.find(id);
        if (found == items_.end()) continue;
        const auto &d = found->second.def;
        const float angle = d.renderParts.empty() ? 0.f : d.renderParts.front().yaw;
        const float dx = (tileX - d.tileX - d.ox) * 4, dy = (tileY - d.tileY - d.oy) * 4;
        const float c = std::cos(angle), s = std::sin(angle);
        const float x = c * dx - s * dy, localZ = -s * dx - c * dy;
        if (std::abs(x) <= 1.45f && std::abs(localZ) <= 1.25f &&
            z < terrainY(d.tileX + d.ox, d.tileY + d.oy) + 1.95f + .60f * localZ)
            return true;
    }
    return false;
}
void WorldView::indexSections(const GroundItem &item, bool add) {
    if (uint16_t(item.type) == 512) {
        if (add && !item.mineCell && item.damage < 100) shelters_.insert(item.id);
        else shelters_.erase(item.id);
    }
    for(const auto& part:item.renderParts)if((part.type==86 || part.type==87 || part.type==415) && part.sx>=.999f && !item.mineCell) {
        const auto k=key(part.targetX,part.targetY);
        if(add)roofHeights_[k]=terrainY(item.tileX+item.ox,item.tileY+item.oy)+part.y+.15f;
        else roofHeights_.erase(k);
        if(auto it=environment_.find({part.targetX/32,part.targetY/32});it!=environment_.end()){it->second.snow.reset();it->second.ice.reset();}
    }
    for (const auto &part : item.renderParts)
        if (auto edge = movementSection(part)) {
            if (add)
                ++movementSections_[*edge];
            else {
                auto it = movementSections_.find(*edge);
                if (it != movementSections_.end() && !--it->second)
                    movementSections_.erase(it);
            }
        }
}
void WorldView::spawnItem(const GroundItem &value) {
    if ((value.id >> 56) != 5) invalidateWildlife();
    // A reliable live animal update also confirms membership during a paged
    // refresh; its ID may precede the server's current object-key cursor.
    if ((value.id >> 56) == 5)
        for (auto& [chunk, pending] : animalRefresh_) pending.erase(value.id);
    auto old = items_.find(value.id);
    bool fresh = old == items_.end();
    bool movedTile = !fresh && (old->second.def.tileX != value.tileX || old->second.def.tileY != value.tileY);
    const bool pavingChanged=!fresh && pavingLayer(old->second.def)!=pavingLayer(value);
    auto &item = items_[value.id];
    if ((value.id >> 56) != 5) {
        auto containsTarget = [](const auto &parts, const RenderPart &target) {
            return std::any_of(parts.begin(), parts.end(), [&](const auto &part) {
                return part.targetKind == target.targetKind && part.targetX == target.targetX &&
                       part.targetY == target.targetY && part.targetEdge == target.targetEdge;
            });
        };
        for (const auto &part : value.renderParts)
            if ((part.targetKind == 1 || part.targetKind == 2) && (fresh || !containsTarget(item.def.renderParts, part)))
                markTerrain(part.targetX, part.targetY);
        if (!fresh)
            for (const auto &part : item.def.renderParts)
                if ((part.targetKind == 1 || part.targetKind == 2) && !containsTarget(value.renderParts, part))
                    markTerrain(part.targetX, part.targetY);
    }
    if (!fresh) {
        itemPiles_.remove(item.def);
        indexSections(item.def, false);
        if ((value.id >> 56) != 5 && (item.def.tileX != value.tileX || item.def.tileY != value.tileY))
            markTerrain(item.def.tileX, item.def.tileY);
    }
    float x = value.tileX + value.ox, y = value.tileY + value.oy;
    const float angle = value.renderParts.empty() ? 0.f : value.renderParts.front().yaw;
    const bool animal = (value.id >> 56) == 5;
    if (fresh || (animal && (item.def.type != value.type || item.def.mineCell != value.mineCell ||
                            std::hypot(item.visual.x - x, item.visual.y - y) > 8.f))) {
        item.visual = item.previous = {x, y, angle};
        item.age = item.motion = 0;
        item.locomotion.reset(value.id);
        item.attack=item.attackRecovery=item.animation=0;item.attackSource.clear();
    } else if (animal) {
        const float oldAngle = item.def.renderParts.empty() ? 0.f : item.def.renderParts.front().yaw;
        if (x != item.def.tileX + item.def.ox || y != item.def.tileY + item.def.oy || angle != oldAngle) {
            // AI poses normally arrive every 250 ms. Spread each segment over
            // that cadence instead of accelerating and easing to a stop after
            // every packet. Start at the displayed pose when arrivals overlap.
            if (item.age >= .05f && item.age <= .5f)
                item.interpolationDuration = item.age;
            item.previous = item.visual;
            item.age = 0;
        }
    } else if (std::hypot(item.visual.x - x, item.visual.y - y) > .001f)
        item.motion = .75f;
    item.def = value;
    itemPiles_.add(value);
    if((value.pileCount || value.pileEligible) && !itemPileMesh_) itemPileMesh_=itemPileMesh();
    indexSections(value, true);
    buildItem(item);
    if (value.mine.present || ((fresh || movedTile || pavingChanged) && (value.id >> 56) != 5))
        markTerrain(value.tileX, value.tileY);
}
void WorldView::removeItem(EntityId id) {
    vessels_.erase(id);
    for(auto it=vesselPassengerShips_.begin();it!=vesselPassengerShips_.end();) {
        if(it->second==id) {vesselPassengerPoses_.erase(it->first);it=vesselPassengerShips_.erase(it);}else ++it;
    }
    auto i = items_.find(id);
    if (i == items_.end())
        return;
    auto old = i->second.def;
    itemPiles_.remove(old);
    indexSections(old, false);
    items_.erase(i);
    if (old.mine.present || (old.id >> 56) != 5) {
        markTerrain(old.tileX, old.tileY);
        for (const auto &part : old.renderParts)
            if (part.targetKind == 1 || part.targetKind == 2) markTerrain(part.targetX, part.targetY);
    }
}
void WorldView::spawnTree(const WorldTree &tree) {
    auto existing = trees_.find(tree.id);
    if (existing != trees_.end()) {
        const auto &old = existing->second;
        if (old.type == tree.type && old.stage == tree.stage && old.tileX == tree.tileX && old.tileY == tree.tileY &&
            old.ox == tree.ox && old.oy == tree.oy && old.yaw == tree.yaw && old.scale == tree.scale)
            return;
    }
    invalidateWildlife();
    removeTree(tree.id);
    const auto chunk = key(tree.tileX / chunkSize_, tree.tileY / chunkSize_);
    vegetationTrees_[chunk].insert(tree.id);
    dirtyVegetation_.insert(chunk);
    trees_[tree.id] = tree;
    treeAt_[key(tree.tileX, tree.tileY)] = tree.id;
}
void WorldView::removeTree(EntityId id) {
    invalidateWildlife();
    auto i = trees_.find(id);
    if (i != trees_.end()) {
        treeAt_.erase(key(i->second.tileX, i->second.tileY));
        const auto chunk = key(i->second.tileX / chunkSize_, i->second.tileY / chunkSize_);
        auto indexed = vegetationTrees_.find(chunk);
        if (indexed != vegetationTrees_.end()) {
            indexed->second.erase(id);
            if (indexed->second.empty())
                vegetationTrees_.erase(indexed);
        }
        trees_.erase(i);
        dirtyVegetation_.insert(chunk);
    }
}
void WorldView::addPlayer(const PlayerState &p, bool local) {
    auto &player = players_[p.id];
    player.def = p;
    player.local = local;
    player.presentedLocally = false;
    player.visual = {p.x, p.y, p.z, p.yaw};
    player.previous=glm::vec3(player.visual);player.poseAge=0;player.poseDuration=.1f;
    player.locomotion.reset(p.id);
    player.motion=player.attack=player.attackRecovery=player.animation=0;player.attackSource.clear();
    if(const auto rest=restState(p.id);rest && rest->mode) {
        player.def.yaw=rest->yaw;player.visual.w=rest->yaw;
    }
}
void WorldView::removePlayer(EntityId id) { players_.erase(id); equipment_.erase(id); resting_.erase(id); }
void WorldView::movePlayer(EntityId id, float x, float y, float z, float angle) {
    auto found = players_.find(id);
    if (found == players_.end())
        return;
    auto &p = found->second;
    // The vessel snapshot owns an attached actor's position. Ordinary pose
    // packets only supply facing, and may arrive on a different timeline.
    if (vesselPassengerShips_.count(id)) {p.def.yaw=angle;return;}
    if(!p.presentedLocally && (x!=p.def.x || y!=p.def.y || z!=p.def.z)) {
        if(p.poseAge>=.025f && p.poseAge<=.5f)p.poseDuration=std::clamp(p.poseAge,.05f,.25f);
        p.previous=glm::vec3(p.visual);p.poseAge=0;
    }
    const auto rest=restState(id);
    if ((!rest || !rest->mode) && std::hypot(p.def.x - x, p.def.y - y) > .001f)
        p.motion = .35f;
    p.def.x = x;
    p.def.y = y;
    p.def.z = z;
    // Retain the newest ordinary facing even while the rest anchor controls
    // presentation: the server sends this pose before a standing transition.
    p.def.yaw = angle;
}
void WorldView::updateLocalPlayerPose(EntityId id, float x, float y, float z, float angle) {
    const auto found = players_.find(id);
    if (found == players_.end() || !found->second.local)
        return;
    auto &p = found->second;
    const auto rest = restState(id);
    // Vessel walking is measured on the deck, so hull motion cannot start a walk.
    if (!vesselPassengerShips_.count(id)) {
        const float distance=std::hypot(x-p.visual.x,y-p.visual.y);
        if(distance>8.f) p.locomotion.reset(id);
        else if(!rest || !rest->mode) p.locomotion.travel(distance*kTileMetres);
        p.motion=(!rest || !rest->mode) && distance>.000001f && distance<=8.f ? .35f:0;
    }
    p.visual = {x, y, z, rest && rest->mode ? rest->yaw : angle};
    p.presentedLocally = true;
}
bool WorldView::setRestState(const RestState& state) {
    if(!state.actor || state.mode>2 || !std::isfinite(state.surfaceHeight) ||
       !std::isfinite(state.yaw) || state.surfaceHeight<0 || state.surfaceHeight>3 ||
       (state.mode && !state.support))return false;
    auto found=resting_.find(state.actor);
    if(found!=resting_.end() && (state.life<found->second.state.life ||
       (state.life==found->second.state.life && state.revision<=found->second.state.revision)))return false;
    auto& rest=resting_[state.actor];
    if(state.life>rest.state.life)rest={};
    rest.state=state;
    if(state.mode) {rest.poseMode=state.mode;rest.surface=state.surfaceHeight;}
    if(auto player=players_.find(state.actor);player!=players_.end()) {
        player->second.motion=0;player->second.attack=0;player->second.attackRecovery=0;
        player->second.locomotion.pendingMetres=0;
        if(state.mode)player->second.def.yaw=state.yaw;
    }
    return true;
}
std::optional<RestState> WorldView::restState(EntityId id) const {
    const auto found=resting_.find(id);
    return found==resting_.end()?std::nullopt:std::optional<RestState>(found->second.state);
}
bool WorldView::restViewActive(EntityId id) const {
    const auto found=resting_.find(id);
    return found!=resting_.end() && (found->second.state.mode || found->second.blend>0);
}
const AvatarRestPose& WorldView::restPose(const RestVisual& rest) const {
    const auto key=std::make_pair(rest.poseMode,int(std::lround(rest.surface*1000)));
    auto found=restPoses_.find(key);
    if(found==restPoses_.end()) {
        if(restPoses_.size()>=64)restPoses_.clear();
        found=restPoses_.emplace(key,makeAvatarRestPose(*asset("player"),key.first,key.second*.001f)).first;
    }
    return found->second;
}
glm::vec3 WorldView::playerEyeOffset(EntityId id) const {
    if(mountedHorse(id)) {
        const auto player=players_.find(id);
        const float angle=player==players_.end()?0.f:player->second.visual.w;
        return yaw(angle-3.14159265f)*ridingPose(id).eye;
    }
    const auto found=resting_.find(id);
    if(found==resting_.end() || !restViewActive(id))return {0,1.52f,0};
    const auto& rest=found->second;
    const auto player=players_.find(id);
    const float angle=player==players_.end()?rest.state.yaw:player->second.visual.w;
    const auto eye=yaw(angle-3.14159265f)*restPose(rest).eye;
    return glm::mix(glm::vec3(0,1.52f,0),eye,rest.blend);
}
const char* WorldView::playerAnimation(EntityId id) const {
    if(!avatarReviewClip_.empty())return avatarReviewClip_.c_str();
    const auto it=players_.find(id);
    if(it==players_.end())return "idle";
    const auto& p=it->second;
    if(mountedHorse(id))return "ride";
    if(const auto rest=restState(id);rest && rest->mode)return rest->mode==1?"sit":"sleep";
    if(!vesselPassengerShips_.count(id) && !undergroundAt(p.visual.x,p.visual.y,p.visual.z) && inWater(p.visual.x,p.visual.y))
        return p.motion>0 || p.visual.z<waterMetres()-.3f ? "swim":"swim_idle";
    if(p.attack>0)return "attack";
    return p.motion>0 ? (p.locomotion.runWeight>.5f ? "run":"walk"):"idle";
}
void WorldView::playAttack(EntityId id) {
    auto p = players_.find(id);
    if (p != players_.end()) {
        if(const auto mesh=asset("player"))
            p->second.attackSource=actorActionPose(*mesh,p->second.locomotion,p->second.attack,
                p->second.animation,p->second.attackRecovery,p->second.attackSource,true);
        p->second.attackRecovery=0;
        p->second.attack = .7f;
        // The replacement avatar's attack is longer than the legacy timer.
        // Keep its recovery visible; retain the fallback while assets load.
        if (const auto mesh = asset("player"))
            for (const auto &clip : mesh->animations)
                if (clip.name == "attack") {
                    p->second.attack = clip.duration;
                    break;
                }
        p->second.animation = 0;
    }
}
void WorldView::setHeldItem(ItemType t, bool present, ItemMaterial) {
    held_ = t;
    hasHeld_ = present;
}
bool WorldView::setEquipment(const EquipmentState& e) {
    auto old=equipment_.find(e.actor);
    if(old==equipment_.end() || e.life>old->second.life || (e.life==old->second.life && e.revision>old->second.revision)) {equipment_[e.actor]=e;return true;}
    return false;
}
EntityId WorldView::mountedHorse(EntityId player) const {
    const auto found=equipment_.find(player);
    return found==equipment_.end()?0:found->second.mount;
}
const WorldView::Player* WorldView::mountRider(EntityId horse) const {
    for(const auto& [actor,equipment]:equipment_)if(equipment.mount==horse) {
        const auto player=players_.find(actor);
        if(player!=players_.end())return &player->second;
    }
    return nullptr;
}
const AvatarRestPose& WorldView::ridingPose(EntityId player) const {
    // The authored horse's back is 1.37m above its feet. Match the animal's
    // render scale while retaining a human-sized rider.
    float scale=1.f;
    float surface=1.37f;
    const auto horse=items_.find(mountedHorse(player));
    if(horse!=items_.end() && !horse->second.def.renderParts.empty()) {
        scale=horse->second.def.renderParts.front().sy;
        for(const auto& part:horse->second.def.renderParts) {
            if(part.type==541)surface+=.22f;
            if(part.type==543)surface+=.04f;
        }
    }
    RestVisual seat;seat.poseMode=3;seat.surface=surface*scale;
    return restPose(seat);
}
void WorldView::setCombatView(const CombatState &c) { combat_ = c; }
void WorldView::combatPhase(const CombatState &c) {
    if (c.actorKind == 0) {
        auto it = players_.find(c.actor);
        if (it == players_.end())
            return;
        auto &p = it->second;
        if (c.life < p.life || (c.life == p.life && c.sequence < p.sequence))
            return;
        p.life = c.life;
        p.sequence = c.sequence;
        if (c.phase == 2)
            playAttack(c.actor);
    } else if (c.actorKind == 1) {
        auto it = items_.find(c.actor);
        if (it != items_.end() && c.sequence >= it->second.sequence) {
            it->second.sequence = c.sequence;
            if (c.phase == 2) {
                const auto mesh=model(uint16_t(it->second.def.type));
                it->second.attackSource=actorActionPose(*mesh,it->second.locomotion,it->second.attack,
                    it->second.animation,it->second.attackRecovery,it->second.attackSource,actorRunStrideMetres(uint16_t(it->second.def.type))>0);
                it->second.attackRecovery=0;
                it->second.attack = .7f;
                for(const auto& clip:mesh->animations)
                    if(clip.name=="attack") {it->second.attack=clip.duration;break;}
                it->second.animation = 0;
            }
        }
    }
}
std::string WorldView::combatTargetName(EntityId id) const {
    auto i = items_.find(id);
    if (i != items_.end())
        return itemDisplayName(i->second.def);
    auto p = players_.find(id);
    return p == players_.end() ? "Animal" : p->second.def.name;
}
float WorldView::waterMetres() const { return heightToMetres(waterHeight_); }
float WorldView::terrainY(float x, float y) const {
    x = std::clamp(x, 0.f, std::max(0.f, float(width_) - .001f));
    y = std::clamp(y, 0.f, std::max(0.f, float(height_) - .001f));
    int tx = int(x), ty = int(y);
    float u = x - tx, v = y - ty;
    if (corners_.contains(tx, ty) && corners_.contains(tx + 1, ty + 1))
        return (heightToMetres(corners_.at(tx, ty).height) * (1 - u) +
                heightToMetres(corners_.at(tx + 1, ty).height) * u) *
                   (1 - v) +
               (heightToMetres(corners_.at(tx, ty + 1).height) * (1 - u) +
                heightToMetres(corners_.at(tx + 1, ty + 1).height) * u) *
                   v;
    if (distant_.corners.empty() || distant_.samplesX < 2 || distant_.samplesY < 2)
        return 0;
    float gx = x / distant_.stride, gy = y / distant_.stride;
    int ix = std::min(int(gx), int(distant_.samplesX) - 2), iy = std::min(int(gy), int(distant_.samplesY) - 2);
    u = std::clamp((x - ix * distant_.stride) / std::min(float(distant_.stride), float(width_ - ix * distant_.stride)), 0.f, 1.f);
    v = std::clamp((y - iy * distant_.stride) / std::min(float(distant_.stride), float(height_ - iy * distant_.stride)), 0.f, 1.f);
    auto h = [&](int xx, int yy) {
        return heightToMetres(distant_.corners[size_t(yy) * distant_.samplesX + xx].height);
    };
    return glm::mix(glm::mix(h(ix, iy), h(ix + 1, iy), u), glm::mix(h(ix, iy + 1), h(ix + 1, iy + 1), u), v);
}
float WorldView::iceThickness(float x,float y) const {
    if(x<0 || y<0)return 0;
    auto it=environment_.find({int(x)/32,int(y)/32});if(it==environment_.end())return 0;
    const auto& b=it->second.cells;const int offset=((int(y)%32)*32+int(x)%32)*4+2;
    return (unsigned(b[offset])+(unsigned(b[offset+1])<<8))*.1f;
}
bool WorldView::applyEnvironment(const Incoming& message) {
    if(!chunks_.count(key(message.chunk.x,message.chunk.y)) ||
       (environment_.size()>=2048 && !environment_.count({message.chunk.x,message.chunk.y})))return false;
    auto& p=environment_[{message.chunk.x,message.chunk.y}];
    if(message.revision<=p.revision)return false;
    if(message.baseRevision) {
        if(message.baseRevision!=p.revision || p.cells.size()!=6144) {
            bool request=!p.recovery;p.recovery=true;return request;
        }
        if(message.ecology.size()%8)return false;
        for(size_t n=0;n<message.ecology.size();n+=8) {
            const auto* bytes=message.ecology.data()+n;const unsigned i=bytes[0]+(unsigned(bytes[1])<<8);
            if(i>=1024)return true;
            std::copy_n(bytes+2,4,p.cells.begin()+i*4);
            std::copy_n(bytes+6,2,p.cells.begin()+4096+i*2);
        }
    } else {
        if(message.ecology.size()!=6144)return false;
        p.cells=message.ecology;
    }
    p.revision=message.revision;p.recovery=false;p.snow.reset();p.ice.reset();
    for(int dy=-1;dy<=1;++dy)for(int dx=-1;dx<=1;++dx)
        dirtySurfaces_.insert(key(message.chunk.x+dx,message.chunk.y+dy));
    return false;
}
void WorldView::environmentMeshes(int x,int y,EnvironmentPage& page) {
    if(page.snow || !corners_.contains(x*32,y*32))return;
    page.snow=std::make_shared<Mesh>();page.ice=std::make_shared<Mesh>();
    page.ice->material.roughness=.2f;
    for(int dy=0;dy<32 && y*32+dy<height_;++dy)for(int dx=0;dx<32 && x*32+dx<width_;++dx) {
        const int i=(dy*32+dx)*4;const float snow=(page.cells[i]+(unsigned(page.cells[i+1])<<8))*.0001f;
        const float ice=(page.cells[i+2]+(unsigned(page.cells[i+3])<<8))*.1f;
        const int tx=x*32+dx,ty=y*32+dy;
        if(!corners_.contains(tx+1,ty+1))continue;
        const auto roof=roofHeights_.find(key(tx,ty));
        const bool water=roof==roofHeights_.end() && terrainY(tx+.5f,ty+.5f)<waterMetres();
        if(water?ice<1:snow<.001f)continue;
        auto& mesh=water?*page.ice:*page.snow;
        const uint32_t base=uint32_t(mesh.vertices.size());
        for(auto [ox,oy]:{std::pair{0,0},{1,0},{1,1},{0,1}}) {
            graphics::Vertex v;
            v.position={float((dx+ox)*4),water?waterMetres()+.012f:(roof==roofHeights_.end()?terrainY(tx+ox,ty+oy):roof->second)+std::min(.12f,snow)+.01f,float(-(dy+oy)*4)};
            v.uv={float(ox),float(oy)};v.color=water?glm::vec4(.65f,.82f,.9f,std::clamp(.30f+ice/170.f,.30f,1.f)):glm::vec4(.91f,.95f,1.f,1.f);
            mesh.vertices.push_back(v);
        }
        mesh.indices.insert(mesh.indices.end(),{base,base+1,base+2,base,base+2,base+3});
    }
    page.snow->bounds();page.ice->bounds();
}
float WorldView::standY(float x, float y) const {
    float h = terrainY(x, y);
    return ((waterMetres()-h>=kSwimDepth || (h<waterMetres() && iceThickness(x,y)>=20)) ? waterMetres() : h) + .05f;
}
bool WorldView::inWater(float x, float y) const { return iceThickness(x,y)<20 && waterMetres() - terrainY(x, y) >= kSwimDepth; }
Material WorldView::faceMaterial(uint16_t x, uint16_t y) const { return corners_.at(x, y).material; }
bool WorldView::undergroundAt(float x, float y, float z) const {
    for (const auto &[id, i] : items_) {
        const auto &d = i.def;
        if (d.mine.present && d.mine.status && int(x) == d.tileX && int(y) == d.tileY) {
            float floor = mineFloor(d.mine, x - d.tileX - .5f, -(y - d.tileY - .5f));
            if (z >= floor - .3f && z < floor + 3)
                return true;
        }
    }
    return false;
}
bool WorldView::mineOpening(int x, int y) const {
    for (const auto &[id, i] : items_)
        if (i.def.mine.present && i.def.mine.entrance && i.def.mine.status && i.def.tileX == x && i.def.tileY == y)
            return true;
    return false;
}
float WorldView::groundedPlayerZ(float x, float y, float z) const {
    if(!undergroundAt(x,y,z) && iceThickness(x,y)>=20 && terrainY(x,y)<waterMetres())return waterMetres()+.05f;
    if(!undergroundAt(x,y,z) && inWater(x,y) && z<waterMetres()+.04f) return swimFloor(z,terrainY(x,y),waterMetres());
    return terrainFooting(corners_, width_, height_, x, y, waterMetres(), z, undergroundAt(x, y, z));
}
MovePosition WorldView::predictMove(MovePosition old, MovePosition next, float z, const LocomotionState& locomotion, bool cart, float cartYaw, bool applySpeed, bool mounted) const {
    if (!width_ || !height_ || undergroundAt(old.x, old.y, z))
        return old;
    next.x = std::clamp(next.x, .05f, float(width_) - .05f);
    next.y = std::clamp(next.y, .05f, float(height_) - .05f);
    if (!tileLoaded(int(old.x), int(old.y)) || !tileLoaded(int(next.x), int(next.y)))
        return old;
    // Entrance transitions use the server's mine navigation. Do not predict
    // climbing on the uncut heightfield while awaiting that floor change.
    for (const auto &[id, item] : items_) {
        const auto &d = item.def;
        if (d.mine.present && d.mine.entrance && d.mine.status == 1 &&
            int(next.x) == d.tileX && int(next.y) == d.tileY &&
            std::abs(mineFloor(d.mine, next.x-d.tileX-.5f, -(next.y-d.tileY-.5f)) - (z-.05f)) < .5f)
            return old;
    }
    const float dx=next.x-old.x,dy=next.y-old.y;
    auto gradient=[&](float x,float y) {auto g=terrainGradient(corners_,width_,height_,x,y);
        if(iceThickness(x,y)>=20 && g.ground<waterMetres()) {g.x=g.y=0;g.ground=waterMetres();}return g;};
    if(mounted) {
        // Sample the whole segment so a fast horse cannot cross a narrow
        // water channel, steep face or mine entrance between valid endpoints.
        const int steps=std::max(1,int(std::ceil(std::hypot(dx,dy)/.05f)));
        for(int n=0;n<=steps;++n) {
            const float t=float(n)/steps,x=old.x+dx*t,y=old.y+dy*t;
            const auto g=gradient(x,y);
            if(!tileLoaded(int(x),int(y)) || !g.available || g.ground<waterMetres() ||
               g.x*g.x+g.y*g.y>.25f || mineOpening(int(x),int(y)))return old;
        }
    }
    const float scale=applySpeed ? std::min(
        slopeMovementScale(gradient(old.x,old.y),dx,dy,locomotion,waterMetres(),ecologicalSurface(old.x,old.y)),
        slopeMovementScale(gradient(next.x,next.y),dx,dy,locomotion,waterMetres(),ecologicalSurface(next.x,next.y))) : 1.f;
    next={old.x+dx*scale,old.y+dy*scale,next.z};
    next = sweepMovement(old, next, [&](bool vertical, int x, int y) {
        auto e = movementEdge(vertical, x, y);
        return walls_.count(e) || movementSections_.count(e) || lockedEdges_.count(e);
    });
    for (int x = int(next.x) - 1; x <= int(next.x) + 1; ++x)
        for (int y = int(next.y) - 1; y <= int(next.y) + 1; ++y) {
            auto t = treeAt_.find(key(uint16_t(x), uint16_t(y)));
            if (t != treeAt_.end()) {
                const auto &tree = trees_.at(t->second);
                if (movementTreeBlocks(old, next, tree.tileX + tree.ox, tree.tileY + tree.oy,
                                       tree.stage == 4 ? tree.scale * .55f : tree.scale))
                    return old;
            }
        }
    if(inWater(old.x,old.y) && old.z<waterMetres()-.15f && terrainY(next.x,next.y)+.05f>old.z+.20f) {
        next.x=old.x; next.y=old.y;
    }
    next.z = inWater(next.x,next.y) ? swimFloor(next.z,terrainY(next.x,next.y),waterMetres()) : groundedPlayerZ(next.x,next.y,z);
    return next;
}
AimedEdge WorldView::aimedEdge(float x, float y, float angle) const {
    float xx = x + std::sin(angle) * .6f, yy = y + std::cos(angle) * .6f;
    int tx = std::clamp(int(xx), 0, std::max(0, int(width_) - 1)),
        ty = std::clamp(int(yy), 0, std::max(0, int(height_) - 1));
    float fx = xx - tx, fy = yy - ty;
    if (std::min(fx, 1 - fx) < std::min(fy, 1 - fy))
        return {EdgeKind::Vertical, uint16_t(tx + (fx > .5f)), uint16_t(ty)};
    return {EdgeKind::Horizontal, uint16_t(tx), uint16_t(ty + (fy > .5f))};
}
void WorldView::queueTerrain() {
    std::set<uint32_t> settled,recoverable,covered;
    std::map<uint32_t,int> paving;
    if (!dirtyChunks_.empty()) {
        for (const auto &[id, item] : items_)
            if ((id >> 56) != 5) {
                settled.insert(key(item.def.tileX, item.def.tileY));
                const auto type=uint16_t(item.def.type);
                if (const int layer=pavingLayer(item.def);layer>=0)
                    paving[key(item.def.tileX,item.def.tileY)]=layer;
                if((type>=90 && type<=94) || type==368 || type==369)
                    recoverable.insert(key(item.def.tileX,item.def.tileY));
                else covered.insert(key(item.def.tileX,item.def.tileY));
                for (const auto &part : item.def.renderParts)
                    if (part.targetKind == 1 || part.targetKind == 2) { settled.insert(key(part.targetX, part.targetY));covered.insert(key(part.targetX,part.targetY)); }
            }
        for (const auto &[id, wall] : walls_)
            for (int dy = -1; dy <= 0; ++dy)
                for (int dx = -1; dx <= 0; ++dx)
                    if (int(wall.x) + dx >= 0 && int(wall.y) + dy >= 0)
                        { settled.insert(key(wall.x + dx, wall.y + dy));covered.insert(key(wall.x+dx,wall.y+dy)); }
    }
    // Preparation is bounded to two small immutable pages per tick. Network I/O and
    // asset decoding remain asynchronous; the renderer stages only changed words.
    for (int prepared = 0; prepared < 2 && !dirtyChunks_.empty(); ++prepared) {
        auto dirty = dirtyChunks_.begin();
        auto k = *dirty;
        dirtyChunks_.erase(dirty);
        auto found = chunks_.find(k);
        if (found == chunks_.end())
            continue;
        auto &c = found->second;
        auto page = std::make_shared<TerrainPage>();
        if (c.page)
            page->id = c.page->id;
        page->revision = c.revision;
        page->width = c.w;
        page->height = c.h;
        page->minimum = std::numeric_limits<float>::max();
        page->maximum = -page->minimum;
        int ox = c.x * chunkSize_, oy = c.y * chunkSize_;
        for (uint32_t y = 0; y < 33; ++y)
            for (uint32_t x = 0; x < 33; ++x) {
                float h = heightToMetres(
                    corners_.at(ox + std::min<uint32_t>(x, c.w), oy + std::min<uint32_t>(y, c.h)).height);
                std::memcpy(&page->words[y * 33 + x], &h, 4);
                page->minimum = std::min(page->minimum, h);
                page->maximum = std::max(page->maximum, h);
            }
        // One tile of material border lets the shader blend across chunk seams.
        for (int y = -1; y <= 32; ++y)
            for (int x = -1; x <= 32; ++x) {
                int tx = std::clamp(ox + x, 0, int(width_) - 1), ty = std::clamp(oy + y, 0, int(height_) - 1);
                if (!tileLoaded(tx, ty)) {
                    tx = ox + std::clamp(x, 0, int(c.w) - 1);
                    ty = oy + std::clamp(y, 0, int(c.h) - 1);
                }
                const bool opening = mineOpening(tx, ty);
                const auto installed=paving.find(key(tx,ty));
                // Padding is hidden geometry, but still samples real neighbouring
                // ground. Keep actual holes distinct for relief settlement.
                page->words[terrainTileWord(x, y)] =
                    uint32_t(faceMaterial(tx, ty)) | (settled.count(key(tx, ty)) ? 512u : 0u) |
                    terrainPaving(installed==paving.end() ? -1 : installed->second) |
                    (recoverable.count(key(tx,ty)) && !covered.count(key(tx,ty)) ? 16384u : 0u) |
                    (opening ? 1024u : 0u) |
                    ((x < 0 || y < 0 || x >= c.w || y >= c.h || opening) ? 256u : 0u);
            }
        // Cache a canonical displacement frame at each shared terrain corner.
        // Every page uses the same four incident world tiles, including across
        // chunk seams. This work runs only when residency/terrain changes.
        for (int y = 0; y <= 32; ++y) for (int x = 0; x <= 32; ++x) {
            const int cx = ox + std::min(x, int(c.w)), cy = oy + std::min(y, int(c.h));
            glm::vec3 sum(0); float coverage = 1;
            for (int dy = -1; dy <= 0; ++dy) for (int dx = -1; dx <= 0; ++dx) {
                const int tx = cx + dx, ty = cy + dy;
                if (tx < 0 || ty < 0 || tx >= int(width_) || ty >= int(height_) || !tileLoaded(tx,ty)) {
                    coverage = 0;
                    continue;
                }
                auto h = [&](int i, int j) { return heightToMetres(corners_.at(i,j).height); };
                const float hu = h(tx+1,cy)-h(tx,cy), hv = h(cx,ty+1)-h(cx,ty);
                const glm::vec3 n = glm::normalize(glm::vec3(-hu*.25f,1,hv*.25f));
                sum += n;
                const bool blocked = settled.count(key(tx,ty)) || mineOpening(tx,ty);
                const float exposure = exposedTerrainRock(uint8_t(faceMaterial(tx,ty))) ? 1.f :
                    1.f-glm::smoothstep(.35f,.68f,n.y);
                coverage = std::min(coverage, blocked ? 0.f : exposure);
            }
            const glm::vec4 frame(glm::length(sum) > 0 ? glm::normalize(sum) : glm::vec3(0,1,0), coverage);
            std::memcpy(&page->words[terrainReliefWord(x,y)], &frame, sizeof(frame));
        }
        c.page = std::move(page);
        dirtySurfaces_.insert(k);
    }
}
void WorldView::queueSurfaces() {
    // Match terrain preparation's two-page budget. Coalescing by resident chunk
    // keeps delayed deltas bounded; geometry awaiting preparation wins first.
    for (int prepared=0;prepared<2 && !dirtySurfaces_.empty();++prepared) {
        const auto k=*dirtySurfaces_.begin();
        dirtySurfaces_.erase(k);
        auto found=chunks_.find(k);
        if(found==chunks_.end() || !found->second.page) continue;
        auto &c=found->second;
        if(dirtyChunks_.count(k)) continue; // queueTerrain will enqueue it again
        const auto previous=c.surfacePage;
        std::shared_ptr<TerrainPage> overlay;
        const int ox=c.x*chunkSize_,oy=c.y*chunkSize_;
        for(int y=-1;y<=32;++y) for(int x=-1;x<=32;++x) {
            int tx=std::clamp(ox+x,0,int(width_)-1),ty=std::clamp(oy+y,0,int(height_)-1);
            if(!tileLoaded(tx,ty)) {
                tx=ox+std::clamp(x,0,int(c.w)-1);
                ty=oy+std::clamp(y,0,int(c.h)-1);
            }
            const auto word=terrainTileWord(x,y),physical=c.page->words[word];
            const auto ecology=ecologicalSurface(float(tx),float(ty));
            const auto surface=ecology&31u;
            const auto material=physical&255u;
            const bool obscured=(physical&1024u) || ((physical&512u) && !(physical&16384u));
            const int springCell=std::clamp(y,0,31)*32+std::clamp(x,0,31);
            const bool spring=c.ecology.springs[springCell/8]&(1u<<(springCell%8));
            uint32_t dryness=0;
            if(auto env=environment_.find({tx/32,ty/32});env!=environment_.end()) {
                const int offset=4096+((ty%32)*32+tx%32)*2;
                const auto& bytes=env->second.cells;
                const int wet=bytes[offset]+(unsigned(bytes[offset+1])<<8);
                dryness=uint32_t(std::clamp((32768-wet)/128,0,255));
            }
            const auto visual=(physical&~(255u|0xff0000u))|(dryness<<16)|(obscured || exposedTerrainRock(material) ? material : surface)|
                (spring ? 8192u : 0u)|
                (obscured || (surface!=1 && surface!=7 && surface!=9 && !(ecology&128)) ? 0u : uint32_t((ecology>>5)&3)<<11);
            if(visual!=physical) {
                if(!overlay) overlay=std::make_shared<TerrainPage>(*c.page);
                overlay->words[word]=visual;
            }
        }
        auto next=overlay ? overlay : c.page;
        if(previous && previous->words==next->words && previous->width==next->width && previous->height==next->height)
            continue;
        if(overlay) overlay->revision=++revision_;
        else if(previous && previous!=c.page) {
            // Returning to physical cover still needs a fresh GPU revision.
            next=std::make_shared<TerrainPage>(*c.page);
            next->revision=++revision_;
        }
        bool plantsChanged=!previous || previous->width!=next->width || previous->height!=next->height ||
            !std::equal(previous->words.begin(),previous->words.begin()+terrainHeightWords,next->words.begin());
        for(int y=0;!plantsChanged && y<c.h;++y) for(int x=0;x<c.w;++x)
            if(previous->words[terrainTileWord(x,y)]!=next->words[terrainTileWord(x,y)]) {
                plantsChanged=true;break;
            }
        bool banksChanged=!previous ||
            !std::equal(previous->words.begin(),previous->words.begin()+terrainHeightWords,next->words.begin()) ||
            !std::equal(previous->words.begin()+terrainReliefWords,previous->words.end(),
                        next->words.begin()+terrainReliefWords);
        for (int y=-1; !banksChanged && y<=32; ++y) for (int x=-1; x<=32; ++x)
            if ((previous->words[terrainTileWord(x,y)]&255u)!=(next->words[terrainTileWord(x,y)]&255u)) {
                banksChanged=true; break;
            }
        c.surfacePage=std::move(next);
        if (banksChanged) for (auto& [id,item] : items_)
            if (item.def.mine.entrance && int(item.def.tileX)>=ox-1 && item.def.tileX<=ox+c.w &&
                int(item.def.tileY)>=oy-1 && item.def.tileY<=oy+c.h)
                buildItem(item);
        if(plantsChanged) buildGroundcover(c);
    }
}
void WorldView::buildGroundcover(Chunk &c) {
    const auto k=key(c.x,c.y);
    const int ox=c.x*chunkSize_,oy=c.y*chunkSize_;
    auto plants = std::make_shared<StaticPage>();
    c.decorationTiles.clear();
    c.kickedGroundcover.reset();
    decorationKicks_.erase(std::remove_if(decorationKicks_.begin(), decorationKicks_.end(), [&](const auto& kick) {
        if (kick.target.x/chunkSize_ != c.x || kick.target.y/chunkSize_ != c.y) return false;
        kickedClutter_.erase(key(kick.target.x,kick.target.y));
        return true;
    }), decorationKicks_.end());
    c.springs.clear();
    c.crawlerPlants.clear();
    crawlerCells_.clear();
    uint32_t seed = k ^ 0x9e3779b9u;
    auto random = [&] {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        return float(seed & 65535u) / 65536.f;
    };
    for (uint32_t y = 0; y < c.h; ++y)
        for (uint32_t x = 0; x < c.w; ++x) {
            const auto word=c.surfacePage->words[terrainTileWord(x,y)];
            const auto cover=Material(word&255u);
            if((word&1024u) || ((word&512u) && !(word&16384u)))continue;
            if(word&8192u) {
                // Immutable seep locations survive cover changes. The narrow
                // ribbon follows existing heights; it creates no collision or
                // new water plane and needs no server-side flowing entities.
                const float tx=float(ox+x),ty=float(oy+y);
                auto gradient=terrainGradient(corners_,width_,height_,tx+.5f,ty+.5f);
                glm::vec2 flow(-gradient.x,-gradient.y);
                flow=glm::length(flow)>.001f ? glm::normalize(flow) : glm::vec2(.8f,.6f);
                const glm::vec2 side(-flow.y,flow.x);
                auto mesh=std::make_shared<Mesh>();
                mesh->material.roughness=.12f;mesh->material.metallic=.08f;
                auto point=[&](float t,float width) {
                    const auto p=glm::vec2(.5f)+flow*(t-.5f)*.66f+
                        side*(std::sin(t*10.f)*.018f+width);
                    return glm::vec3(p.x*4,terrainY(tx+p.x,ty+p.y)+.018f,-p.y*4);
                };
                for(int segment=0;segment<12;++segment) {
                    const float t=segment/12.f,next=(segment+1)/12.f;
                    const float width=.002f+.018f*std::sin(t*3.14159265f),nextWidth=.002f+.018f*std::sin(next*3.14159265f);
                    quad(*mesh,point(t,width),point(t,-width),point(next,-nextWidth),point(next,nextWidth),
                        glm::vec4(.045f,.09f,.075f,.32f));
                    if(segment%3==1)
                        quad(*mesh,point(t,.001f),point(t,-.001f),point(next,-.001f),point(next,.001f),
                            glm::vec4(.3f,.37f,.34f,.10f));
                }
                mesh->minimum=glm::vec3(1e9f);mesh->maximum=glm::vec3(-1e9f);
                for(const auto &v:mesh->vertices) {
                    mesh->minimum=glm::min(mesh->minimum,v.position);mesh->maximum=glm::max(mesh->maximum,v.position);
                }
                Draw trickle;trickle.mesh=mesh;trickle.position=position(tx,ty,0);
                trickle.flags=Transparent|NoShadowCast;trickle.lodRange={0,80};
                c.springs.push_back(std::move(trickle));
            }
            const bool habitat=cover==Material::ForestFloor || cover==Material::ReedBeds ||
                cover==Material::WildflowerMeadow || cover==Material::HeatherMoor || cover==Material::MossyGround ||
                cover==Material::Tundra || cover==Material::Rainforest;
            const auto ecology=ecologicalSurface(float(ox+x),float(oy+y));
            const unsigned density=(ecology>>5)&3;
            const bool weeds=(cover==Material::Dirt || (ecology&128)) && density>0;
            if(cover!=Material::Grass && !habitat && !weeds)continue;
            const bool recovers=cover==Material::ReedBeds || cover==Material::HeatherMoor || weeds;
            const int tufts=recovers ? 1+2*int(density) : 5;
            for (int tuft = 0; tuft < tufts; ++tuft) {
                // A tile edit cannot move every later plant in the chunk.
                seed = wildlife::seed(ox+x, oy+y, 0x9e3779b9u ^ uint32_t(tuft)*0x85ebca6bu);
                float px = ox + x + random(), py = oy + y + random(), h = terrainY(px, py);
                if (h < waterMetres() + (cover==Material::ReedBeds ? -.65f : .08f))
                    continue;
                Draw plant;
                float species = random();
                int kind = species < .72f ? 0 : species < .91f ? 1 : species < .97f ? 2 : species < .985f ? 3 : 4;
                if(cover==Material::ReedBeds)kind=density==0 ? 0 : 5;
                else if(cover==Material::HeatherMoor)kind=6;
                else if(cover==Material::WildflowerMeadow)kind=species<.6f?4:0;
                else if(cover==Material::ForestFloor)kind=species<.3f?3:1;
                else if(cover==Material::MossyGround || cover==Material::Rainforest)kind=species<.15f?3:0;
                else if(cover==Material::Tundra)kind=6;
                if (kind == 4) {
                    // Nearby flowers favour one species, with others scattered
                    // through it. Separate hashes keep placement and LOD stable.
                    const auto patch = wildlife::seed((ox+x)/3, (oy+y)/3, 0xb5297a4du);
                    const auto mix = wildlife::seed(ox+x, oy+y, 0x68e31da4u ^ unsigned(tuft));
                    const auto variety = mix % 5 < 3 ? patch : mix / 5;
                    kind = wildflowerKinds[variety % wildflowerKinds.size()];
                }
                plant.mesh = groundcover_[0][kind];
                plant.position = position(px, py, h - .025f);
                plant.rotation = yaw(random() * 6.283185f);
                plant.scale = glm::vec3(.65f + random() * .65f);
                float palette = random();
                plant.color = kind >= 3        ? glm::vec4(1)
                              : palette < .10f ? glm::vec4(.82, .62, .36, 1)
                              : palette < .45f
                                  ? glm::vec4(.72, .86, .76, 1)
                                  : glm::mix(glm::vec4(.86, .95, .78, 1), glm::vec4(1.12, 1.04, .82, 1), random());
                if(cover==Material::MossyGround && kind==0)plant.scale*=glm::vec3(1.7f,.15f,1.7f);
                if(recovers)plant.scale.y*=density==0 ? .18f : density==1 ? .55f : 1.f;
                plant.color*=glm::vec4(glm::mix(glm::vec3(1),glm::vec3(1.20f,.82f,.48f),float((word>>16)&255u)/255.f),1);
                plant.flags = Groundcover | TreeLod;
                plant.ambientKey = (uint64_t(key(ox+x,oy+y)) << 3) | unsigned(tuft);
                if (!plant.mesh->crawlPaths.empty()) {
                    const auto cell = key((ox+x)/2,(oy+y)/2);
                    const auto rank = wildlife::seed(ox+x,oy+y,0x146ba93du ^ unsigned(tuft));
                    auto &chosen = c.crawlerPlants[cell];
                    chosen.push_back({plant,rank});
                    std::sort(chosen.begin(),chosen.end(),[](const CrawlPlant &a,const CrawlPlant &b) {
                        return a.rank != b.rank ? a.rank < b.rank : a.draw.ambientKey < b.draw.ambientKey;
                    });
                    if (chosen.size() > 2) chosen.resize(2);
                }
                plant.lodRange = {0, 12};
                c.decorationTiles[key(ox+x,oy+y)].push_back(uint32_t(plants->draws.size()));
                plants->draws.push_back(plant);
                plant.mesh = groundcover_[1][kind];
                plant.lodRange = {12, 42};
                plants->draws.push_back(std::move(plant));
            }
        }
    c.groundcover = std::move(plants);

}

void WorldView::applyDistantPage(const Incoming &page) {
    if (distantPages_.apply(page.distant, page.pageOffset, page.revision) == DistantPages::Result::Ready)
        distantPagesPending_ = true;
}
void WorldView::applyDistant(const DistantTerrain &d) {
    if (!d.stride || d.samplesX < 2 || d.samplesY < 2 || d.corners.size() != size_t(d.samplesX) * d.samplesY)
        return;
    distantPagesPending_ = false;
    distant_ = d;
    // Fallen crowns can cross into an unloaded chunk and use this height grid.
    for (auto& [id, item] : items_) item.felledDraws.clear();
    distantForestGround_.clear();
    distantForest_.clear();
    forestDirty_ = true;
    distantMaterials_ = std::make_shared<Texture>();
    distantMaterials_->width = d.samplesX; distantMaterials_->height = d.samplesY;
    distantMaterials_->srgb = false; distantMaterials_->rgba.clear();
    distantMaterials_->rgba.reserve(d.corners.size() * 4);
    for (const auto& corner : d.corners)
        distantMaterials_->rgba.insert(distantMaterials_->rgba.end(), {uint8_t(corner.material), 0, 0, 255});
    std::vector<float> heights;
    heights.reserve(d.corners.size());
    for (const auto& corner : d.corners) heights.push_back(heightToMetres(corner.height));
    distantErrors_.build(d.samplesX - 1, d.samplesY - 1, heights, d.stride * kTileMetres, waterMetres());
    distantDirty_ = true;
}
void WorldView::updateDistantForest(const Camera &camera) {
    const glm::ivec2 cell{int(std::floor(camera.position.x / 128)), int(std::floor(-camera.position.z / 128))};
    if (!forestDirty_ && cell == forestCamera_) return;
    auto card = asset("pine_impostor");
    if (card == fallback_) return;
    forestDirty_ = false;
    forestCamera_ = cell;
    if (distant_.treeOccupancy.size() != distant_.corners.size() || distant_.stride < 16 || distant_.stride % 16 ||
        distant_.corners.empty() || std::getenv("YONDER_NO_DISTANT_FOREST")) {
        distantForest_.clear();
        return;
    }
    // Reuse immutable pages while travelling; only the entering/exiting ring changes.
    // Eight canopy representatives per 64 m cell cap this layer below 65,536 cards.
    std::map<uint32_t, std::shared_ptr<const StaticPage>> next;
    size_t total = 0;
    const glm::vec2 center = glm::vec2(cell) * 128.f + 64.f;
    for (int cy = std::max(0, cell.y - 25); cy <= std::min((int(height_) - 1) / 32, cell.y + 25); ++cy)
        for (int cx = std::max(0, cell.x - 25); cx <= std::min((int(width_) - 1) / 32, cell.x + 25); ++cx) {
            auto k = key(uint16_t(cx), uint16_t(cy));
            auto detail = chunks_.find(k);
            if (detail != chunks_.end() && detail->second.objectsComplete) continue;
            if (glm::length(glm::vec2(cx * 128 + 64, cy * 128 + 64) - center) > 3200) continue;
            auto old = distantForest_.find(k);
            if (old != distantForest_.end()) {
                if (total + old->second->draws.size() <= 65536) {
                    total += old->second->draws.size(); next.emplace(k, old->second);
                }
                continue;
            }
            auto page = std::make_shared<StaticPage>();
            for (int oy = 0; oy < 2; ++oy) for (int ox = 0; ox < 2; ++ox) {
                const int x = cx * 2 + ox, y = cy * 2 + oy;
                const int sampleX = x * 16 / distant_.stride, sampleY = y * 16 / distant_.stride;
                if (sampleX >= distant_.samplesX - 1 || sampleY >= distant_.samplesY - 1) continue;
                // Large worlds use a coarser overview. Occupancy still describes
                // a representative 16x16-tile block, so retain the same local
                // canopy density and instance budget at every overview stride.
                const auto sample=size_t(sampleY)*distant_.samplesX+sampleX;
                const unsigned count = distant_.treeOccupancy[sample];
                const auto cover=distant_.corners[sample].material;
                const int species=cover==Material::Rainforest?3:cover==Material::Desert?2:cover==Material::Tundra?1:0;
                const auto speciesCard=species?asset("biome_tree_"+std::to_string(species)+"_impostor"):card;
                const unsigned representatives = std::min(8u, count);
                uint32_t seed = uint32_t(x) * 73856093u ^ uint32_t(y) * 19349663u ^ 0x957ac1u;
                auto random = [&] {
                    seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5;
                    return float(seed >> 8) / 16777216.f;
                };
                for (unsigned i = 0; i < representatives && total < 65536; ++i) {
                    // Stratification avoids a grid silhouette; the overview preserves
                    // occupied cells and density; the overview biome selects its species.
                    const float tx = x * 16 + ((i % 4) + .15f + random() * .70f) * 4;
                    const float ty = y * 16 + ((i / 4) + .15f + random() * .70f) * 8;
                    if (tx >= width_ || ty >= height_) continue;
                    const float height = terrainY(tx, ty);
                    if (height <= waterMetres() + .1f) continue;
                    Draw draw;
                    draw.mesh = speciesCard;
                    draw.flags = Billboard | TreeLod | NoShadowCast | DistantForest;
                    draw.position = position(tx, ty, distantVisualHeight(tx, ty) - .75f);
                    const float scale = .75f + random() * .65f;
                    const float canopy = std::clamp(std::sqrt(float(count) / representatives), 1.f, 2.7f);
                    draw.scale = {scale * canopy, scale, 1};
                    draw.color = {glm::vec3(.78f + random() * .22f), 1};
                    draw.lodRange = {320, 3000};
                    page->draws.push_back(std::move(draw));
                    ++total;
                }
            }
            if (!page->draws.empty()) next.emplace(k, std::move(page));
        }
    distantForest_ = std::move(next);
}
void WorldView::invalidateDistantForest(int x, int y) {
    forestDirty_ = true;
    // Only neighbouring canopy pages depend on this chunk's 32 m seam blend.
    for (int cy = std::max(0, y - 1); cy <= y + 1; ++cy)
        for (int cx = std::max(0, x - 1); cx <= x + 1; ++cx)
            distantForest_.erase(key(uint16_t(cx), uint16_t(cy)));
}
float WorldView::distantVisualHeight(float x, float y) const {
    x = std::clamp(x, 0.f, float(width_));
    y = std::clamp(y, 0.f, float(height_));
    const bool exact = x == std::floor(x) && y == std::floor(y) &&
                       corners_.contains(uint16_t(x), uint16_t(y));
    float h = exact ? heightToMetres(corners_.at(uint16_t(x), uint16_t(y)).height) : terrainY(x, y);
    float edgeWeight = 0, slope = 0;
    bool supported = false;
    // Canopy cards follow the selected triangle surface, which can differ
    // from the overview's bilinear height even at its finest lattice spacing.
    auto ground = distantForestGround_.find(key(uint16_t(x / 32), uint16_t(y / 32)));
    if (ground != distantForestGround_.end()) {
        const glm::vec2 p{x * 4, -y * 4};
        for (const auto& triangle : ground->second) {
            const auto& points = triangle.positions;
            const glm::vec2 a{points[0].x, points[0].z}, b{points[1].x, points[1].z},
                            c{points[2].x, points[2].z};
            const float det = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y);
            if (std::abs(det) < .0001f) continue;
            const float u = ((b.y - c.y) * (p.x - c.x) + (c.x - b.x) * (p.y - c.y)) / det;
            const float v = ((c.y - a.y) * (p.x - c.x) + (a.x - c.x) * (p.y - c.y)) / det;
            const float w = 1 - u - v;
            if (std::min({u, v, w}) < -.00001f) continue;
            h = points[0].y * u + points[1].y * v + points[2].y * w;
            edgeWeight = glm::dot(triangle.relief, glm::vec3(u, v, w));
            const auto n = glm::normalize(triangle.normals[0] * u + triangle.normals[1] * v + triangle.normals[2] * w);
            slope = glm::length(glm::vec2(n.x, n.z)) / std::max(.02f, std::abs(n.y));
            supported = true;
            break;
        }
    }
    if (!supported) {
        edgeWeight = distantReliefWeight(x, y);
        slope = std::hypot(terrainY(x + 1, y) - terrainY(x - 1, y),
                           terrainY(x, y + 1) - terrainY(x, y - 1)) / 8;
    }
    if (h <= waterMetres() + 2) return h;
    if (edgeWeight == 0) return h;
    const float exposure = std::min(1.f, slope);
    // Absolute map coordinates keep invented detail fixed through origin/LOD
    // changes. Height enters the field weakly to break up tall cliff faces too.
    float px = x * 4 + y * 2, py = y * 4 - x * 2 + h * .15f;
    float broad = landNoise(px / 64, py / 64);
    float ridge = 1 - 2 * std::abs(landNoise(px / 16 + 17, py / 16 + 9));
    float chips = landNoise(px / 4 + 31, py / 4 + 47);
    float weight = edgeWeight * glm::smoothstep(2.f, 16.f, h - waterMetres());
    return h + (broad * 2.5f + ridge * 1.7f + chips * .7f) * (.65f + exposure * .8f) * weight;
}
float WorldView::distantReliefWeight(float x, float y) const {
    float edge = 8;
    const int cx = int(x / chunkSize_), cy = int(y / chunkSize_);
    for (int j = std::max(0, cy - 1); j <= cy + 1; ++j)
        for (int i = std::max(0, cx - 1); i <= cx + 1; ++i) {
            auto found = chunks_.find(key(uint16_t(i), uint16_t(j)));
            if (found == chunks_.end()) continue;
            const auto& c = found->second;
            float dx = std::max({c.x * float(chunkSize_) - x, 0.f, x - (c.x * chunkSize_ + c.w)});
            float dy = std::max({c.y * float(chunkSize_) - y, 0.f, y - (c.y * chunkSize_ + c.h)});
            edge = std::min(edge, std::hypot(dx, dy));
        }
    return glm::smoothstep(0.f, 8.f, edge);
}
void WorldView::rebuildDistant() {
    distantDirty_ = false;
    std::map<uint64_t, DistantPatch> previous;
    for (auto& patch : distantPatches_) previous.emplace(patch.key, std::move(patch));
    distantPatches_.clear();
    if (distant_.corners.empty()) {
        distantForestGround_.clear();
        return;
    }
    const auto leaves =
        TerrainQuadtree::select(distant_.samplesX - 1, distant_.samplesY - 1, coarseCamera_.x / distant_.stride,
                                coarseCamera_.y / distant_.stride, {}, &distantErrors_);
    struct Rect {
        float x0, y0, x1, y1;
        uint32_t chunk = UINT32_MAX;
    };
    std::vector<Rect> patches;
    for (const auto &leaf : leaves) {
        const float x0 = leaf.x * distant_.stride, y0 = leaf.y * distant_.stride,
                    x1 = std::min(float(width_), float((leaf.x + leaf.w) * distant_.stride)),
                    y1 = std::min(float(height_), float((leaf.y + leaf.h) * distant_.stride));
        if (x1 <= x0 || y1 <= y0)
            continue;
        std::vector<Rect> parts{{x0, y0, x1, y1}};
        // Split only where resident detail intersects a coarse node. Distant nodes stay coarse.
        for (const auto &[key, c] : chunks_) {
            std::vector<Rect> next;
            float cx = c.x * chunkSize_, cy = c.y * chunkSize_;
            for (const auto &r : parts) {
                float ax = std::max(r.x0, cx), ay = std::max(r.y0, cy), bx = std::min(r.x1, cx + c.w),
                      by = std::min(r.y1, cy + c.h);
                if (r.chunk != UINT32_MAX || ax >= bx || ay >= by) {
                    next.push_back(r);
                    continue;
                }
                if (r.x0 < ax)
                    next.push_back({r.x0, r.y0, ax, r.y1});
                if (bx < r.x1)
                    next.push_back({bx, r.y0, r.x1, r.y1});
                if (r.y0 < ay)
                    next.push_back({ax, r.y0, bx, ay});
                if (by < r.y1)
                    next.push_back({ax, by, bx, r.y1});
                next.push_back({ax, ay, bx, by, key});
            }
            parts = std::move(next);
        }
        patches.insert(patches.end(), parts.begin(), parts.end());
    }
    // Every shared edge uses the union of its neighbours' vertices. This keeps
    // different LODs watertight, including the full-resolution streamed boundary.
    std::map<float, std::set<float>> horizontal, vertical;
    for (const auto& r : patches) {
        for (float y : {r.y0, r.y1}) horizontal[y].insert({r.x0, r.x1});
        for (float x : {r.x0, r.x1}) vertical[x].insert({r.y0, r.y1});
    }
    for (const auto& [key, c] : chunks_) {
        float x = c.x * chunkSize_, y = c.y * chunkSize_;
        for (int i = 0; i <= c.w; ++i) {
            horizontal[y].insert(x + i); horizontal[y + c.h].insert(x + i);
        }
        for (int i = 0; i <= c.h; ++i) {
            vertical[x].insert(y + i); vertical[x + c.w].insert(y + i);
        }
    }
    std::map<std::pair<float, float>, Vertex> samples;
    auto sample = [&](glm::vec2 p) {
        auto key = std::make_pair(p.x, p.y);
        auto cached = samples.find(key);
        if (cached != samples.end()) return cached->second;
        Vertex v;
        // The outermost detailed corner exists without the next tile's four
        // interpolation samples. Use it directly instead of falling back to
        // the coarser height at exactly the seam.
        bool exact = p.x == std::floor(p.x) && p.y == std::floor(p.y) && corners_.contains(uint16_t(p.x), uint16_t(p.y));
        float h = exact ? heightToMetres(corners_.at(uint16_t(p.x), uint16_t(p.y)).height) : terrainY(p.x, p.y);
        v.position = {p.x * 4, h, -p.y * 4};
        v.normal = glm::normalize(glm::vec3(terrainY(p.x - 1, p.y) - terrainY(p.x + 1, p.y),
                                             8, terrainY(p.x, p.y + 1) - terrainY(p.x, p.y - 1)));
        v.uv = p * 2.f;
        v.joints.x = distant_.stride;
        v.color = {distantReliefWeight(p.x, p.y), 0, 0, 1};
        samples.emplace(key, v);
        return v;
    };
    // Bound draw/descriptor work as well as triangles: at most 64 overview
    // sectors plus one independently switchable fallback per detailed chunk.
    std::map<uint64_t, DistantPatch> batches;
    std::map<uint64_t, std::map<std::pair<float, float>, uint32_t>> vertexIndices;
    // Index only the bounded canopy window. Each card visits a handful of
    // supporting triangles, without a map-sized spatial index or mesh scan.
    std::map<uint32_t, std::vector<DistantSurfaceTriangle>> forestGround;
    const int forestX = int(coarseCamera_.x / 32), forestY = int(coarseCamera_.y / 32);
    for (const auto& r : patches) {
        uint64_t key = r.chunk;
        if (r.chunk == UINT32_MAX) {
            uint32_t sx = std::min(7u, uint32_t((r.x0 + r.x1) * 4 / width_));
            uint32_t sy = std::min(7u, uint32_t((r.y0 + r.y1) * 4 / height_));
            key = (uint64_t(1) << 32) | (sy * 8 + sx);
        }
        auto& batch = batches[key];
        if (!batch.mesh) {
            batch.key = key;
            batch.mesh = std::make_shared<Mesh>();
            batch.mesh->distantRelief = true;
            batch.mesh->material = terrainGrid_->material;
            batch.mesh->material.albedo = distantMaterials_;
            batch.position = position(r.x0, r.y0, 0);
            batch.chunk = r.chunk;
        }
        auto& mesh = batch.mesh;
        std::vector<glm::vec2> edge;
        auto along = [&](const std::set<float>& points, float start, float end, float fixed, bool verticalEdge, bool reverse) {
            std::vector<glm::vec2> side;
            for (auto i = points.lower_bound(start); i != points.end() && *i <= end; ++i)
                side.push_back(verticalEdge ? glm::vec2(fixed, *i) : glm::vec2(*i, fixed));
            if (reverse) std::reverse(side.begin(), side.end());
            // Omit the final corner; the following side owns it.
            edge.insert(edge.end(), side.begin(), side.end() - 1);
        };
        along(horizontal[r.y0], r.x0, r.x1, r.y0, false, false);
        along(vertical[r.x1], r.y0, r.y1, r.x1, true, false);
        along(horizontal[r.y1], r.x0, r.x1, r.y1, false, true);
        along(vertical[r.x0], r.y0, r.y1, r.x0, true, true);
        auto& indices = vertexIndices[key];
        auto vertex = [&](glm::vec2 p) {
            auto point = std::make_pair(p.x, p.y);
            auto found = indices.find(point);
            if (found != indices.end()) return found->second;
            auto v = sample(p);
            v.position -= glm::vec3(batch.position);
            uint32_t index = uint32_t(mesh->vertices.size());
            mesh->vertices.push_back(v); indices.emplace(point, index);
            return index;
        };
        auto center = vertex({(r.x0 + r.x1) * .5f, (r.y0 + r.y1) * .5f});
        for (size_t i = 0; i < edge.size(); ++i) {
            mesh->indices.insert(mesh->indices.end(), {center, vertex(edge[i]), vertex(edge[(i + 1) % edge.size()])});
            DistantSurfaceTriangle triangle;
            const std::array<glm::vec2, 3> points{{{(r.x0 + r.x1) * .5f, (r.y0 + r.y1) * .5f},
                                                 edge[i], edge[(i + 1) % edge.size()]}};
            for (int j = 0; j < 3; ++j) {
                const auto v = sample(points[j]);
                triangle.positions[j] = v.position;
                triangle.normals[j] = v.normal;
                triangle.relief[j] = v.color.r;
            }
            const int x0 = std::max({0, forestX - 26, int(std::min({points[0].x, points[1].x, points[2].x}) / 32)});
            const int y0 = std::max({0, forestY - 26, int(std::min({points[0].y, points[1].y, points[2].y}) / 32)});
            const int x1 = std::min(forestX + 26, int(std::max({points[0].x, points[1].x, points[2].x}) / 32));
            const int y1 = std::min(forestY + 26, int(std::max({points[0].y, points[1].y, points[2].y}) / 32));
            for (int cy = y0; cy <= y1; ++cy) for (int cx = x0; cx <= x1; ++cx)
                forestGround[this->key(uint16_t(cx), uint16_t(cy))].push_back(triangle);
        }
    }
    for (auto& [cell, triangles] : forestGround) {
        // Selection priority can change traversal order without changing the
        // surface. Canonical ordering preserves those cached canopy pages.
        std::sort(triangles.begin(), triangles.end(), [](const auto& a, const auto& b) {
            for (int i = 0; i < 3; ++i) for (int j = 0; j < 3; ++j) {
                if (a.positions[i][j] != b.positions[i][j]) return a.positions[i][j] < b.positions[i][j];
            }
            return false;
        });
        auto old = distantForestGround_.find(cell);
        if (old == distantForestGround_.end() || old->second != triangles) {
            distantForest_.erase(cell);
            forestDirty_ = true;
        }
    }
    for (const auto& [cell, triangles] : distantForestGround_)
        if (!forestGround.count(cell) && distantForest_.erase(cell)) forestDirty_ = true;
    distantForestGround_ = std::move(forestGround);
    for (auto& [key, batch] : batches) {
        // LOD selection may change one sector while the rest of the landscape
        // stays identical. Retain those meshes/pages and their cached shadows.
        auto old = previous.find(key);
        if (old != previous.end() && old->second.position == batch.position) {
            const auto& a = *old->second.mesh;
            const auto& b = *batch.mesh;
            if (a.material.albedo == b.material.albedo && a.material.terrainArray == b.material.terrainArray &&
                a.material.terrainDetail == b.material.terrainDetail && a.indices == b.indices &&
                a.vertices.size() == b.vertices.size() &&
                std::equal(a.vertices.begin(), a.vertices.end(), b.vertices.begin(), [](const Vertex& x, const Vertex& y) {
                    return x.position == y.position && x.normal == y.normal && x.uv == y.uv &&
                           x.joints == y.joints && x.color == y.color;
                })) {
                distantPatches_.push_back(std::move(old->second));
                continue;
            }
        }
        batch.mesh->bounds();
        // GPU displacement must participate in conservative culling/shadows.
        batch.mesh->minimum.y -= 8; batch.mesh->maximum.y += 8;
        if (batch.chunk == UINT32_MAX) {
            auto page = std::make_shared<StaticPage>();
            // Keep the sector identity through LOD changes. The renderer can
            // retain its previous ground until replacement resources upload.
            if (old != previous.end() && old->second.page) page->id = old->second.page->id;
            Draw draw;
            draw.mesh = batch.mesh;
            draw.position = batch.position;
            draw.flags = DistantGround | DistantRelief;
            page->draws.push_back(std::move(draw));
            batch.page = std::move(page);
        }
        distantPatches_.push_back(std::move(batch));
    }
}
bool WorldView::frameReviewAvatar(graphics::Camera& camera,EntityId id) const {
    if(avatarReviewClip_.empty() || !assetsReady() || !players_.count(id))return false;
    // Preview only: include actual posed vertices so root-motion clips cannot
    // swim through the camera or put wrists outside the inspection frame.
    std::vector<glm::dvec3> points;
    for(const auto& draw:playerDraws(id)) {
        if(!draw.pose || draw.pose->empty())continue;
        for(const auto index:draw.mesh->indices) {
            const auto& vertex=draw.mesh->vertices[index];glm::vec4 point{0};
            for(int j=0;j<4;++j)if(vertex.weights[j]>0)
                point+=(*draw.pose)[vertex.joints[j]]*glm::vec4(vertex.position,1)*vertex.weights[j];
            points.push_back(draw.position+glm::dvec3(draw.rotation*glm::vec3(point)));
        }
    }
    if(points.empty())return false;
    auto low=points.front(),high=low;
    for(const auto& p:points) {low=glm::min(low,p);high=glm::max(high,p);}
    const auto centre=(low+high)*.5;
    const auto forward=glm::normalize(glm::dvec3(-.35,-.1,1));
    const auto right=glm::normalize(glm::cross(forward,glm::dvec3(0,1,0)));
    const auto up=glm::cross(right,forward);const double tangent=std::tan(camera.fov*.5);
    double distance=.5;
    for(const auto& p:points) {
        const auto v=p-centre;const double depth=glm::dot(v,forward);
        distance=std::max(distance,std::max(std::abs(glm::dot(v,up))/tangent,
            std::abs(glm::dot(v,right))/(tangent*camera.aspect))*1.12-depth);
    }
    camera.position=centre-forward*(distance+.08);
    camera.yaw=float(std::atan2(forward.x,-forward.z));camera.pitch=float(std::asin(forward.y));
    return true;
}
std::vector<graphics::Draw> WorldView::playerDraws(EntityId id) const {
    const auto& p=players_.at(id);
    Draw draw;draw.mesh=asset("player");
    // Terrain footing includes 5cm clearance; vessel snapshots already carry
    // the actual deck height. The authored sole is grounded in either frame.
    const float footingOffset=vesselPassengerShips_.count(id)?0.f:.05f;
    draw.position=position(p.visual.x,p.visual.y,p.visual.z-footingOffset);
    draw.rotation=yaw(p.visual.w-3.14159265f);draw.object=id;
    if(undergroundAt(p.visual.x,p.visual.y,p.visual.z))draw.flags|=Underground;
    const auto rest=resting_.find(id);
    const std::string clip=playerAnimation(id);
    if(avatarReviewClip_.empty()) {
        auto pose=clip=="ride" ? ridingPose(id).joints : (clip=="swim" || clip=="swim_idle") ? sampleAnimationPose(*draw.mesh,clip,p.animation,true) :
            actorActionPose(*draw.mesh,p.locomotion,p.attack,p.animation,p.attackRecovery,p.attackSource,true);
        if(clip!="ride" && rest!=resting_.end() && (rest->second.state.mode || rest->second.blend>0))
            blendActorJoints(pose,restPose(rest->second).joints,rest->second.blend);
        draw.bones=animate(*draw.mesh,"idle",0,true,&pose,1);
        if(clip!="ride" && clip!="swim" && clip!="swim_idle" &&
            (rest==resting_.end() || (!rest->second.state.mode && rest->second.blend==0)) &&
            actorPoseBlending(p.locomotion,p.attack,p.animation,p.attackRecovery,true))
            liftPenetratingPose(*draw.mesh,draw.bones);
    } else draw.bones=animate(*draw.mesh,clip,avatarReviewTime_>=0?avatarReviewTime_:p.animation,avatarReviewTime_<0 && p.attack<=0);
    if(avatarReviewClip_.empty() && (clip=="swim" || clip=="swim_idle")) anchorSwimmingPose(*draw.mesh,draw.bones);
    auto equipment=equipment_.find(id);
    auto worn=avatars_.assemble(draw,equipment==equipment_.end()?nullptr:&equipment->second);
    if(equipment!=equipment_.end())appendAccessories(worn,draw,equipment->second,[this](uint16_t t){return model(t);});
    return worn;
}

std::shared_ptr<WorldView::Mesh> WorldView::asset(const std::string &name) const {
    auto found = assets_.find(name);
    return found == assets_.end() ? fallback_ : found->second;
}
std::shared_ptr<WorldView::Mesh> WorldView::model(uint16_t type) const {
    if(type==uint16_t(ItemType::FelledTree) && assets_.count("felled_bark"))return assets_.at("felled_bark");
    const bool floral=type==229 || type==459;
    if(floral && floralFallbackReview_)return asset("primitive_"+std::to_string(type));
    const auto dropped="dropped_"+std::to_string(type);
    if(assets_.count(dropped))return assets_.at(dropped);
    if (type == 89)
        type = 88;
    for (const auto &d : kImportedModels)
        if (d.type == type) {
            const auto imported=asset(std::string("model_") + d.key);
            return floral && imported==fallback_ ? asset("primitive_"+std::to_string(type)) : imported;
        }
    if (type == uint16_t(ItemType::CrudeKnife))
        return asset("crude-knife");
    if (type == uint16_t(ItemType::Corpse) || type == uint16_t(ItemType::Skeleton))
        return asset("player_dead");
    return asset("primitive_" + std::to_string(type));
}
void WorldView::buildItem(Item &item) {
    item.ropeVisual.reset();
    item.felledDraws.clear();
    item.towerFoundation.reset();
    item.meshes.clear();
    item.parts.clear();
    item.surface.reset();
    const auto &d = item.def;
    if (d.pileCount) return;
    const int surface = groundSurface(uint16_t(d.type));
    if (surface >= 0 && !d.mineCell && pavingLayer(d)<0) {
        auto mesh = std::make_shared<Mesh>();
        mesh->material.albedo = surfaceTextures_[surface];
        for (int y = 0; y < 4; ++y)
            for (int x = 0; x < 4; ++x) {
                auto p = [&](float xx, float yy) {
                    return glm::vec3(xx * 4, terrainY(d.tileX + xx, d.tileY + yy) + .012f, -yy * 4);
                };
                float u = x * .25f, v = y * .25f;
                auto first = mesh->vertices.size();
                quad(*mesh, p(u, v), p(u + .25f, v), p(u + .25f, v + .25f), p(u, v + .25f));
                for (size_t i = first; i < mesh->vertices.size(); ++i)
                    mesh->vertices[i].uv = {mesh->vertices[i].position.x / 4, -mesh->vertices[i].position.z / 4};
            }
        mesh->bounds();
        item.surface = mesh;
    }
    for (const auto &part : d.renderParts) {
        // Older servers sent a doubled orange candle as a fire marker.
        // Ignore only that exact marker, preserving authored furnishing parts.
        if (d.renderParts.size() > 1 && &part == &d.renderParts.back() && part.type == 133 &&
            part.x == 0 && part.y == .3f && part.z == 0 && part.sx == 2 && part.sy == 2 && part.sz == 2 &&
            part.r == 1 && part.g == .5f && part.b == .1f)
            continue;
        if (part.type != 88) {
            item.parts.push_back(part);
            if ((part.type == 86 || part.type == 87) &&
                std::any_of(std::begin(kImportedModels), std::end(kImportedModels),
                            [&](const auto &m) { return m.type == part.type; })) {
                // Keep the server's legacy wall-to-roof placement contract.
                // Imported roofs are already horizontal 4 x .1 x 4 m panels.
                item.parts.back().sy *= 20.f;
                item.parts.back().sz *= .04f;
            }
            continue;
        }
        for (auto direction : {glm::vec3(0, 0, -1), glm::vec3(0, 0, 1), glm::vec3(-1, 0, 0), glm::vec3(1, 0, 0)}) {
            auto offset = yaw(part.yaw) * (direction * glm::vec3(part.sx, 1, part.sz) * 2.f);
            bool shared = std::any_of(d.renderParts.begin(), d.renderParts.end(), [&](const auto &other) {
                return other.type == 88 && std::abs(other.x - part.x - 2 * offset.x) < .001f &&
                       std::abs(other.z - part.z + 2 * offset.z) < .001f;
            });
            if (shared)
                continue;
            auto edge = part;
            edge.x += offset.x;
            edge.z -= offset.z;
            if (direction.x != 0) {
                edge.yaw += 1.570796327f;
                std::swap(edge.sx, edge.sz);
            }
            bool occupied = std::any_of(d.renderParts.begin(), d.renderParts.end(), [&](const auto &other) {
                return (other.type == 89 || constructionWall(other.type)) && std::abs(other.x - edge.x) < .01f &&
                       std::abs(other.z - edge.z) < .01f && std::abs(std::sin(other.yaw - edge.yaw)) < .01f;
            });
            if (!occupied)
                item.parts.push_back(edge);
        }
    }
    if (d.mine.present) {
        std::array<std::shared_ptr<Mesh>, 2> meshes{std::make_shared<Mesh>(), std::make_shared<Mesh>()};
        for (int i = 0; i < 2; ++i) meshes[i]->material = mineMaterials_[i];
        auto surfaceHeight = [&](float x, float z) {
            return terrainY(d.tileX + .5f + x / 4, d.tileY + .5f - z / 4) - d.mine.floor;
        };
        auto quads = d.mine.entrance ? miningEntranceQuads(d.mine, surfaceHeight, unsigned(d.id % 97)) : miningQuads(d.mine);
        if (d.mine.entrance) {
            meshes[0]->material.terrainArray = terrainGrid_->material.terrainArray;
            meshes[0]->material.terrainDetail = terrainGrid_->material.terrainDetail;
        }
        std::array<glm::vec3,4> bankNormals;
        if (d.mine.entrance) for (int corner=0; corner<4; ++corner) {
            const int cx=int(d.tileX)+corner%2,cy=int(d.tileY)+corner/2;
            glm::vec3 sum(0);
            // Same shared-corner frame as the terrain page, including the
            // outside neighbour. The cut's top edge must share its lighting.
            for (int y=cy-1; y<=cy; ++y) for (int x=cx-1; x<=cx; ++x) {
                if (!tileLoaded(x,y)) continue;
                const float hu=terrainY(x+1,cy)-terrainY(x,cy);
                const float hv=terrainY(cx,y+1)-terrainY(cx,y);
                sum+=glm::normalize(glm::vec3(-hu*.25f,1,hv*.25f));
            }
            bankNormals[corner]=glm::length(sum)>0?glm::normalize(sum):glm::vec3(0,1,0);
        }
        // Small, real facets break the perfectly planar excavated walls and
        // ceiling. Boundaries stay exact, and floors retain authoritative slopes.
        // Ordinary rock stays coarse; mineral faces need finer facets for visible seams.
        std::vector<MineQuad> dressed;
        for (const auto &q : quads) {
            const auto normal = mineQuadNormal(q);
            const glm::vec3 raw{normal.x, normal.y, normal.z};
            auto point = [&](int i) { const auto &p = q.vertices[i]; return glm::vec3(p.x, p.y, p.z); };
            if (q.timber || q.face == 5 || glm::length(raw) < .25f || glm::length(point(2) - point(3)) < .001f || glm::normalize(raw).y > .5f) {
                dressed.push_back(q);
                continue;
            }
            const auto n = glm::normalize(raw);
            const float reliefScale = std::min(1.f, std::min(glm::length(point(3) - point(0)),
                                                            glm::length(point(1) - point(0))) / .75f);
            const bool deposit = q.face < 4 && d.mine.faceMinerals[q.face] != 4;
            const float spacing = deposit ? .18f : .65f;
            const int limit = deposit ? 24 : 8;
            const int across = std::clamp(int(std::ceil(glm::length(point(3) - point(0)) / spacing)), 2, limit);
            const int up = std::clamp(int(std::ceil(glm::length(point(1) - point(0)) / spacing)), 1, limit);
            auto sample = [&](int x, int y) {
                const float u = float(x) / across, v = float(y) / up;
                auto p = glm::mix(glm::mix(point(0), point(3), u), glm::mix(point(1), point(2), u), v);
                if (x > 0 && x < across && y > 0 && y < up) {
                    const float phase = float(d.id % 127) + p.x * 5.7f + p.y * 7.3f + p.z * 4.9f;
                    // Excavate most relief into the rock. The server keeps the
                    // eye only 16 cm from closed faces; inward bulges must leave
                    // room for the 8 cm near plane when the player hugs a wall.
                    float relief = (-.10f + .11f * std::sin(phase) + .04f * std::sin(phase * 2.13f)) *
                                   std::sin(u * 3.14159265f) * std::sin(v * 3.14159265f);
                    if (d.mine.entrance) relief = std::min(0.f, relief);
                    p += n * relief * reliefScale;
                }
                return MineVertex{p.x, p.y, p.z};
            };
            for (int y = 0; y < up; ++y) for (int x = 0; x < across; ++x) {
                const auto a = sample(x, y), b = sample(x, y+1), c = sample(x+1, y+1), e = sample(x+1, y);
                // Triangles have their own geometric normal, including in shadow/picking passes.
                dressed.push_back({{a, b, c, c}, q.face, false, q.entranceBank});
                dressed.push_back({{a, c, e, e}, q.face, false, q.entranceBank});
            }
        }
        for (const auto &q : dressed) {
            auto &mesh = *meshes[q.timber ? 1 : 0];
            auto p = [&](int i) {
                const auto &v = q.vertices[i];
                return glm::vec3(v.x, v.y, v.z);
            };
            const auto start = mesh.vertices.size();
            quad(mesh, p(0), p(1), p(2), p(3), q.face == 5 ? glm::vec4(.16, .12, .09, 1) : glm::vec4(1));
            mesh.pickFaces.resize(mesh.indices.size() / 3, q.face < 4 ? q.face : 4);
            // Metre-scaled planar UVs avoid stretching a whole texture across
            // tall entrance banks. Tile offsets are exact texture periods.
            const bool beam = q.timber && std::all_of(q.vertices.begin(), q.vertices.end(),
                [&](const auto &v) { return v.y >= d.mine.rise * .5f + 2.64f; });
            for (size_t i = start; i < mesh.vertices.size(); ++i) {
                auto &v = mesh.vertices[i];
                const auto a = glm::abs(v.normal);
                if(!q.timber && q.face<4) {
                    const float along=q.face%2 ? d.tileY*4-v.position.z : d.tileX*4+v.position.x;
                    const auto tint=mineMineralTint(d.mine.faceMinerals[q.face],along,v.position.y+d.mine.floor);
                    v.color=glm::vec4(tint[0],tint[1],tint[2],1);
                }
                if (q.entranceBank) {
                    constexpr int dx[] = {0, 1, 0, -1}, dy[] = {1, 0, -1, 0};
                    // Match the material just outside this cut, including across
                    // chunk boundaries. Alpha remains ordinary opaque coverage.
                    int tx = std::clamp(int(d.tileX) + dx[q.face], 0, int(width_) - 1);
                    int ty = std::clamp(int(d.tileY) + dy[q.face], 0, int(height_) - 1);
                    if (!tileLoaded(tx,ty)) { tx=d.tileX; ty=d.tileY; }
                    auto material=uint32_t(faceMaterial(tx,ty));
                    if (const auto page=visibleTerrainPage(key(uint16_t(tx/32),uint16_t(ty/32))))
                        material=page->words[terrainTileWord(tx%32,ty%32)]&255u;
                    v.joints.x = material + 1;
                    const float depth = surfaceHeight(v.position.x, v.position.z) - v.position.y;
                    // An exposed-rock cut belongs to the same formation all
                    // the way down. Soil/turf rolls over only the shallow lip.
                    v.weights.x = exposedTerrainRock(uint8_t(material)) ? 1.f :
                        1 - glm::smoothstep(0.f, .8f, std::max(0.f, depth));
                    v.color=glm::vec4(glm::mix(glm::vec3(1),glm::vec3(v.color),
                        glm::smoothstep(.1f,.8f,std::max(0.f,depth))),1);
                    const auto uv=glm::clamp(glm::vec2(v.position.x,-v.position.z)*.25f+.5f,0.f,1.f);
                    const auto normal=glm::normalize(glm::mix(glm::mix(bankNormals[0],bankNormals[1],uv.x),
                        glm::mix(bankNormals[2],bankNormals[3],uv.x),uv.y));
                    v.normal=glm::normalize(glm::mix(v.normal,normal,1-glm::smoothstep(0.f,.22f,std::max(0.f,depth))));
                }
                auto p = v.position;
                // Preserve the vertical phase between neighbouring sloped cells.
                p.y += std::fmod(d.mine.floor, 2.f);
                v.uv = a.y >= a.x && a.y >= a.z ? glm::vec2(p.x, p.z) :
                       a.x > a.z ? glm::vec2(p.z, p.y) : glm::vec2(p.x, p.y);
                v.uv *= .5f;
                if (q.timber) {
                    if (beam) {
                        const bool alongZ = d.mine.dir % 2;
                        const float along = alongZ ? p.z : p.x, across = alongZ ? p.x : p.z;
                        const float endNormal = alongZ ? a.z : a.x;
                        v.uv = endNormal > .5f ? glm::vec2(across * 2, p.y * 2) :
                            glm::vec2((a.y > .5f ? across : p.y) * 2, along * .5f);
                    }
                    else v.uv.x *= 4;
                }
            }
        }
        for (auto &mesh : meshes) {
            mesh->bounds();
            item.meshes.push_back(mesh);
        }
    }
    for (const auto &part : item.parts) {
        const bool hedge = part.type>=212 && part.type<=214;
        const bool wall = constructionWall(part.type) || hedge, plan = part.type == 88 || part.type == 89;
        if (!wall && !plan) {
            item.meshes.push_back(nullptr);
            continue;
        }
        auto source = model(plan ? 88 : part.type);
        auto vertices = packed(*source);
        auto indices = source->indices;
        float bottom = source->minimum.y, fullHeight = std::max(.001f, source->maximum.y - bottom);
        if (wall) {
            auto visual = expansionVisual(part.type);
            float originX = d.tileX + d.ox, originY = d.tileY + d.oy,
                  originHeight = d.mineCell ? d.floorZ : terrainY(originX, originY), low = originHeight + part.y;
            float halfWidth = std::max(std::abs(source->minimum.x), std::abs(source->maximum.x));
            for (int i = 0; i <= 32; ++i)
                for (int side : {-1, 0, 1}) {
                    auto offset = yaw(part.yaw) * glm::vec3((2.f * i / 32 - 1) * halfWidth * part.sx, 0,
                                                            side * visual.z * part.sz * .5f) +
                                  glm::vec3(part.x, 0, -part.z);
                    low =
                        std::min(low, d.mineCell ? d.floorZ : terrainY(originX + offset.x / 4, originY - offset.z / 4));
                }
            vertices = groundConstructionMesh(vertices, indices, bottom, fullHeight,
                                              bottom + (low - originHeight - part.y - .04f) * fullHeight / visual.y);
            if (part.sy < 1 && !hedge) {
                auto clipped =
                    clipConstructionMesh(vertices, indices, bottom + fullHeight * std::clamp(part.sy, 0.f, 1.f));
                vertices = std::move(clipped.packed);
                indices = std::move(clipped.indices);
            }
        } else {
            float halfWidth = std::max(std::abs(source->minimum.x), std::abs(source->maximum.x)),
                  halfDepth = std::max(std::abs(source->minimum.z), std::abs(source->maximum.z));
            for (size_t i = 0; i < vertices.size(); i += 8) {
                float inner = halfWidth * .675f, outer = halfWidth - .12f, ax = std::abs(vertices[i]),
                      stretch =
                          ax <= inner ? outer / std::max(.001f, inner) : .12f / std::max(.001f, halfWidth - inner);
                vertices[i] = std::copysign(ax <= inner ? ax * stretch : outer + (ax - inner) * stretch, vertices[i]);
                float sy = 1.1f / fullHeight, sz = .05f / std::max(.001f, halfDepth);
                vertices[i + 1] = (vertices[i + 1] - bottom) * sy;
                vertices[i + 2] *= sz;
                auto n =
                    glm::normalize(glm::vec3(vertices[i + 3] / stretch, vertices[i + 4] / sy, vertices[i + 5] / sz));
                vertices[i + 3] = n.x;
                vertices[i + 4] = n.y;
                vertices[i + 5] = n.z;
            }
        }
        item.meshes.push_back(unpack({vertices, indices}, source->material));
    }
}
Draw WorldView::itemPileDraw(const GroundItem& item) const {
    Draw draw;
    const auto imported=assets_.find("item_pile");
    draw.mesh=imported==assets_.end()?itemPileMesh_:imported->second;
    const float x=item.tileX+.5f,y=item.tileY+.5f;
    draw.position=position(x,y,item.mineCell?item.floorZ:terrainY(x,y));
    // Keep each tile's silhouette stable when its representative item changes.
    const uint32_t seed=uint32_t(item.tileX)*73856093u ^ uint32_t(item.tileY)*19349663u;
    draw.rotation=yaw(float(seed%1024)*6.28318531f/1024);
    draw.object=item.id;
    if(item.mineCell) draw.flags|=Underground;
    return draw;
}
Draw WorldView::itemDraw(const Item &item, const RenderPart *part) const {
    const auto &d = item.def;
    uint16_t type = part ? part->type : uint16_t(d.type);
    Draw draw;
    draw.mesh = type==304 ? mirrorFrame_ : model(type);
    if(d.type==ItemType::FelledTree && timberSpecies(d.material))
        draw.mesh=asset("felled_bark_"+std::to_string(timberSpecies(d.material)));
    draw.object = d.id;
    float x = (d.id >> 56) == 5 ? item.visual.x : d.tileX + d.ox,
          y = (d.id >> 56) == 5 ? item.visual.y : d.tileY + d.oy;
    const auto rider=(d.id>>56)==5?mountRider(d.id):nullptr;
    if(rider) {x=rider->visual.x;y=rider->visual.y;}
    float height = uint16_t(d.type)>=187 && uint16_t(d.type)<=196 ? d.floorZ : d.mine.present ? d.mine.floor : d.mineCell ? d.floorZ : terrainY(x, y);
    if(rider)height=rider->visual.z-.05f;
    draw.position = position(x, y, height);
    if (d.mineCell)
        draw.flags |= Underground;
    draw.rotation = yaw(part ? part->yaw : 0);
    if (part) {
        draw.position += glm::dvec3(part->x, part->y, -part->z);
        draw.scale = {part->sx, part->sy, part->sz};
        draw.color = {part->r, part->g, part->b, 1};
        if (type == 539) {
            // Rope descriptors encode endpoint deltas, not mesh dimensions:
            // +Z horizontal travel and -Y drop before the cardinal yaw.
            // Stretch only along the strand so long drops keep a rope's width.
            draw.rotation *= glm::angleAxis(std::atan2(part->sz, -part->sy), glm::vec3(1,0,0));
            draw.scale = {part->sx, std::hypot(part->sy, part->sz), part->sx};
        }
        if (constructionWall(type)) {
            const auto visual = expansionVisual(type);
            draw.scale.y = visual.y / std::max(.001f, draw.mesh->maximum.y - draw.mesh->minimum.y);
            draw.scale.z *= visual.z / std::max(.001f, draw.mesh->maximum.z - draw.mesh->minimum.z);
            // A door is a leaf inside the doorway, not a four-metre wall panel.
            if(type==83) {
                draw.scale.x *= .24f;
                draw.scale.y *= .805f;
            }
            draw.position.y -= draw.mesh->minimum.y * draw.scale.y;
        }
        if ((d.id >> 56) == 5)
            draw.rotation = yaw((rider?rider->visual.w:item.visual.z) - 3.14159265f);
        if(uint16_t(d.type)==150 && type>=541 && type<=543) {
            draw.position=position(x,y,height)+glm::dvec3(draw.rotation*glm::vec3(part->x,part->y,-part->z));
            // The loose bridle rests flat; fitted around a muzzle its loop
            // stands vertically in the horse's local frame.
            if(type==542)draw.rotation*=glm::angleAxis(1.570796327f,glm::vec3(1,0,0));
        }
    } else {
        draw.position.y -= draw.mesh->minimum.y;
    }
    if (type == uint16_t(ItemType::Stick) && !part) {
        // Held sticks are authored along +Y. Loose sticks rest along the ground,
        // with a stable per-item heading and bounds computed after rotation.
        const float angle=float((d.id*2654435761ULL)%6283)*.001f;
        draw.rotation=yaw(angle)*glm::angleAxis(1.570796327f,glm::vec3(0,0,1));
        float low=std::numeric_limits<float>::max();
        for(int corner=0;corner<8;++corner) {
            const auto p=glm::vec3(corner&1?draw.mesh->maximum.x:draw.mesh->minimum.x,
                corner&2?draw.mesh->maximum.y:draw.mesh->minimum.y,
                corner&4?draw.mesh->maximum.z:draw.mesh->minimum.z);
            low=std::min(low,(draw.rotation*p).y);
        }
        draw.position.y=height-low+.015f;
    }
    if (type == uint16_t(ItemType::Log)) {
        // Keep the lower face on the ground while making loose logs easier to spot.
        draw.position.y -= draw.mesh->minimum.y * draw.scale.y * .5f;
        draw.scale *= 1.5f;
    }
    if (draw.mesh == fallback_) {
        float r, g, b;
        itemRgb(ItemType(type), r, g, b);
        draw.color = {r, g, b, 1};
        auto shape = expansionVisual(type);
        if (type >= 23)
            draw.scale *= glm::vec3(shape.x, shape.y, shape.z) * 4.f;
    }
    if (!draw.mesh->bones.empty()) {
        std::string clip = item.attack > 0 ? "attack" : item.motion > 0 ? "walk" : "idle";
        if (uint16_t(d.type) == uint16_t(ItemType::Corpse))
            clip = "die";
        if((d.id>>56)==5 && clip!="die") {
            const auto pose=actorActionPose(*draw.mesh,item.locomotion,item.attack,item.animation,
                item.attackRecovery,item.attackSource,actorRunStrideMetres(uint16_t(d.type))>0);
            draw.bones=animate(*draw.mesh,"idle",0,true,&pose,1);
            if(actorPoseBlending(item.locomotion,item.attack,item.animation,item.attackRecovery,
                                actorRunStrideMetres(uint16_t(d.type))>0))
                liftPenetratingPose(*draw.mesh,draw.bones);
        } else draw.bones = animate(*draw.mesh, clip, item.animation, clip != "die" && clip != "attack");
        if(type>=188 && type<=191) {
            auto ship=vessels_.find(d.id);
            if(ship!=vessels_.end()) {
                const auto& v=ship->second.rendered;
                const float setting=(v.flags&3) ? 0.f:std::clamp(v.throttle,0.f,1.f);
                const float scale=.06f+.94f*setting;
                for(size_t bone=1;bone<draw.bones.size();++bone) {
                    const float pivot=draw.mesh->bones[bone].position.y;
                    draw.bones[bone]=glm::translate(glm::mat4(1),glm::vec3(0,pivot,0))*
                        glm::scale(glm::mat4(1),glm::vec3(1,scale,1))*
                        glm::translate(glm::mat4(1),glm::vec3(0,-pivot,0));
                }
            }
        }
    }
    if (uint16_t(d.type)>=187 && uint16_t(d.type)<=191) {
        const auto rock=vesselRock(d.id);
        const auto origin=position(x,y,height);
        draw.position=origin+glm::dvec3(rock*glm::vec3(draw.position-origin));
        draw.position.y+=vesselHeave(d.id);
        draw.rotation=rock*draw.rotation;
    }
    return draw;
}
std::shared_ptr<const TerrainPage> WorldView::visibleTerrainPage(uint32_t k) const {
    const auto found=chunks_.find(k);
    if(found==chunks_.end())return {};
    return found->second.surfacePage?found->second.surfacePage:found->second.page;
}
terrain_relief::Sample WorldView::ropeSurface(glm::dvec2 world,
    std::map<uint32_t,std::shared_ptr<const TerrainPage>>* pages) const {
    const glm::dvec2 tile(world.x/4,-world.y/4);
    const int x=int(std::floor(tile.x)),y=int(std::floor(tile.y));
    const auto k=key(uint16_t(std::floor(tile.x/chunkSize_)),uint16_t(std::floor(tile.y/chunkSize_)));
    auto page=visibleTerrainPage(k);
    if(pages)(*pages)[k]=page;
    if(page && x>=0 && y>=0 && x<int(width_) && y<int(height_))
        return terrain_relief::sample(*page,{x%chunkSize_,y%chunkSize_},glm::vec2(tile-glm::floor(tile)),world,
            heightToMetres(waterHeight_));
    terrain_relief::Sample sample;sample.ground={world.x,terrainY(float(tile.x),float(tile.y)),world.y};
    return sample;
}
std::vector<Draw> WorldView::ropeDraws(const Item& item) const {
    auto& cache=item.ropeVisual;
    if(cache)for(const auto& [k,page]:cache->pages)if(visibleTerrainPage(k)!=page) {cache.reset();break;}
    if(!cache) {
        cache=std::make_shared<RopeVisual>();
        size_t remaining=512;
        float distance=0;
        for(size_t partIndex=0;partIndex<item.parts.size();++partIndex) {
            const auto& part=item.parts[partIndex];
            if(part.sx<=0 || std::hypot(part.sy,part.sz)<.001f)continue;
            auto draw=itemDraw(item,&part);draw.objectPart=uint32_t(partIndex);
            const auto start=draw.position;
            const auto end=start+glm::dvec3(draw.rotation*glm::vec3(0,draw.scale.y,0));
            auto startSurface=ropeSurface({start.x,start.z},&cache->pages);
            auto endSurface=ropeSurface({end.x,end.z},&cache->pages);
            // Old descriptors may represent suspended rope. Only the server's
            // ground-following strand is conformed to cosmetic terrain relief.
            const bool grounded=std::abs(start.y-startSurface.ground.y-.04)<.15 &&
                std::abs(end.y-endSurface.ground.y-.04)<.15;
            // Reserve one segment for every remaining descriptor: reaching
            // the subdivision budget must never cut off the rope's far end.
            const size_t reserved=item.parts.size()-partIndex-1;
            const size_t available=remaining>reserved?remaining-reserved:1;
            const size_t count=grounded?std::min(available,std::max(size_t(1),size_t(std::ceil(draw.scale.y/.08f)))):1;
            const size_t first=cache->points.size();
            for(size_t i=0;i<=count;++i) {
                const auto p=glm::mix(start,end,double(i)/count);
                cache->minimum=glm::min(cache->minimum,glm::dvec2(p.x,p.z)-.12);
                cache->maximum=glm::max(cache->maximum,glm::dvec2(p.x,p.z)+.12);
                RopeVisual::Point point;point.grounded=grounded;point.distance=distance+draw.scale.y*float(i)/count;
                point.surface[0]=ropeSurface({p.x,p.z},&cache->pages);
                if(grounded) {
                    point.surface[1]=ropeSurface({p.x+.02,p.z},&cache->pages);
                    point.surface[2]=ropeSurface({p.x,p.z+.02},&cache->pages);
                    size_t sample=3;
                    for(int z=-1;z<=1;++z)for(int x=-1;x<=1;++x)if(x||z)
                        point.surface[sample++]=ropeSurface({p.x+x*.12,p.z+z*.12},&cache->pages);
                } else point.surface[0].ground=p;
                cache->points.push_back(point);
            }
            for(size_t i=0;i<count;++i)cache->segments.push_back({draw,first+i,first+i+1});
            remaining-=std::min(remaining,count);
            distance+=draw.scale.y;
        }
    }
    // Noise and page reads are cached. Camera movement only changes distance
    // fades, and only ropes overlapping a fade band need new draw transforms.
    bool changed=cache->draws.empty() || cache->relief!=ropeRelief_;
    auto withinRelief=[&](glm::dvec3 camera) {
        const glm::dvec2 p(camera.x,camera.z);
        return glm::length(p-glm::clamp(p,cache->minimum,cache->maximum))<64;
    };
    if(!changed && cache->camera!=ropeCamera_ && (withinRelief(cache->camera)||withinRelief(ropeCamera_)))
    for(const auto& point:cache->points) {
        if(!point.grounded)continue;
        for(const auto& surface:point.surface) {
            const auto old=surface.point(cache->camera,ropeRelief_),now=surface.point(ropeCamera_,ropeRelief_);
            if(glm::length(now-old)>.001) {changed=true;break;}
        }
        if(changed)break;
    }
    if(changed) {
        std::vector<glm::dvec3> positions;positions.reserve(cache->points.size());
        for(const auto& point:cache->points) {
            auto p=point.surface[0].point(ropeCamera_,point.grounded&&ropeRelief_);
            if(point.grounded) {
                const auto dx=point.surface[1].point(ropeCamera_,ropeRelief_)-p;
                const auto dz=point.surface[2].point(ropeCamera_,ropeRelief_)-p;
                auto normal=glm::cross(dz,dx);
                if(glm::length(normal)>.000001)normal=glm::normalize(normal);
                else normal=point.surface[0].normal;
                // The GPU's ~.18m triangles bridge folded-noise valleys. A
                // taut strand must rest on that local supporting surface, not
                // dip into every analytic notch between its mesh vertices.
                double support=0;
                for(size_t i=3;i<point.surface.size();++i)
                    support=std::max(support,glm::dot(point.surface[i].point(ropeCamera_,ropeRelief_)-p,normal));
                p+=normal*(.075+support); // 4cm radius plus chord clearance.
            }
            positions.push_back(p);
        }
        struct Ring {
            glm::dvec3 position;
            glm::vec3 tangent{0},right{0},up{0};
            float distance=0;
            bool start=false,end=true;
        };
        struct Span { const RopeVisual::Segment* segment; size_t first,last; };
        std::vector<Ring> rings;std::vector<Span> spans;
        for(const auto& segment:cache->segments) {
            const auto a=positions[segment.first],b=positions[segment.last];
            if(glm::length(b-a)<.0001)continue;
            if(rings.empty() || glm::length(rings.back().position-a)>.002)
                rings.push_back({a,{},{},{},cache->points[segment.first].distance,true,true});
            const auto first=rings.size()-1;rings.back().end=false;
            rings.push_back({b,{},{},{},cache->points[segment.last].distance,false,true});
            spans.push_back({&segment,first,rings.size()-1});
        }
        // Compute one transported frame for each joined ring, including rings
        // shared by two server descriptors. This keeps both lighting and the
        // fibre texture continuous where the path bends.
        for(size_t i=0;i<rings.size();++i) {
            auto& ring=rings[i];
            const auto before=ring.start?glm::vec3(0):glm::normalize(glm::vec3(ring.position-rings[i-1].position));
            const auto after=ring.end?glm::vec3(0):glm::normalize(glm::vec3(rings[i+1].position-ring.position));
            ring.tangent=glm::length(before+after)>.0001f?glm::normalize(before+after):after;
            if(ring.start) {
                const auto axis=std::abs(ring.tangent.y)<.9f?glm::vec3(0,1,0):glm::vec3(1,0,0);
                ring.right=glm::normalize(glm::cross(ring.tangent,axis));
            } else {
                ring.right=glm::quat(rings[i-1].tangent,ring.tangent)*rings[i-1].right;
                ring.right=glm::normalize(ring.right-ring.tangent*glm::dot(ring.right,ring.tangent));
            }
            ring.up=glm::cross(ring.tangent,ring.right);
        }
        cache->draws.clear();cache->triangleParts.clear();
        constexpr uint32_t sides=12,stride=sides+1;
        if(!spans.empty()) {
            // One mesh also means one renderer batch for the entire rope.
            // Semantic descriptor indices remain available to exact picking.
            auto draw=spans.front().segment->original;
            auto mesh=std::make_shared<Mesh>();mesh->material=draw.mesh->material;
            const auto inverse=glm::inverse(draw.rotation);
            auto vertex=[&](const Ring& ring,glm::vec3 radial,glm::vec3 normal,glm::vec2 uv) {
                Vertex v;
                v.position=(inverse*glm::vec3(ring.position-draw.position+glm::dvec3(radial*.04f)))/draw.scale;
                v.normal=glm::normalize((inverse*normal)*draw.scale);
                v.uv=uv;v.color=glm::vec4(1);mesh->vertices.push_back(v);
            };
            auto appendRing=[&](const Ring& ring) {
                for(uint32_t side=0;side<=sides;++side) {
                    const float angle=float(side%sides)*6.283185307f/sides;
                    const auto radial=ring.right*std::cos(angle)+ring.up*std::sin(angle);
                    // Use the fixed physical arclength so camera-dependent
                    // terrain relief cannot slide the texture along the rope.
                    vertex(ring,radial,radial,{float(side)/sides,ring.distance/.12f});
                }
            };
            for(const auto& ring:rings)appendRing(ring);
            for(const auto& span:spans) {
                const uint32_t a=uint32_t(span.first)*stride,b=uint32_t(span.last)*stride;
                for(uint32_t side=0;side<sides;++side) {
                    mesh->indices.insert(mesh->indices.end(),{a+side,a+side+1,b+side,a+side+1,b+side+1,b+side});
                    cache->triangleParts.insert(cache->triangleParts.end(),2,span.segment->original.objectPart);
                }
            }
            auto cap=[&](const Ring& ring,bool start,uint32_t part) {
                const auto base=uint32_t(mesh->vertices.size());
                const auto normal=ring.tangent*(start?-1.f:1.f);
                vertex(ring,{},normal,{.5f,ring.distance/.12f});
                for(uint32_t side=0;side<=sides;++side) {
                    const float angle=float(side%sides)*6.283185307f/sides;
                    const auto radial=ring.right*std::cos(angle)+ring.up*std::sin(angle);
                    vertex(ring,radial,normal,{float(side)/sides,ring.distance/.12f});
                }
                for(uint32_t side=0;side<sides;++side)
                    if(start)mesh->indices.insert(mesh->indices.end(),{base,base+side+2,base+side+1});
                    else mesh->indices.insert(mesh->indices.end(),{base,base+side+1,base+side+2});
                cache->triangleParts.insert(cache->triangleParts.end(),sides,part);
            };
            for(const auto& span:spans) {
                if(rings[span.first].start)cap(rings[span.first],true,span.segment->original.objectPart);
                if(rings[span.last].end)cap(rings[span.last],false,span.segment->original.objectPart);
            }
            mesh->bounds();draw.mesh=std::move(mesh);cache->draws.push_back(std::move(draw));
        }
        cache->camera=ropeCamera_;cache->relief=ropeRelief_;
    }
    return cache->draws;
}
std::vector<Draw> WorldView::itemDraws(const Item &item) const {
    std::vector<Draw> out;
    const auto &d = item.def;
    if(uint16_t(d.type)==510) for(const auto& [actor,equipment]:equipment_) {
        const auto player=players_.find(actor);
        if(equipment.cart!=d.id || player==players_.end())continue;
        const auto& p=player->second;
        Draw cart=itemDraw(item,item.parts.empty()?nullptr:&item.parts.front());
        const auto centre=cartCentre({p.visual.x,p.visual.y,p.visual.z},p.visual.w);
        cart.position=position(centre.x,centre.y,groundedPlayerZ(centre.x,centre.y,p.visual.z)-.05f);
        cart.rotation=yaw(p.visual.w-3.14159265f);
        if(undergroundAt(p.visual.x,p.visual.y,p.visual.z))cart.flags|=Underground;
        return {cart};
    }
    if(uint16_t(d.type)==539 && !item.parts.empty())return ropeDraws(item);
    if(uint16_t(d.type)==170 && !d.mineCell) {
        auto tower=itemDraw(item,item.parts.empty()?nullptr:&item.parts.front());
        if(item.parts.empty())out.push_back(tower);
        else for(size_t i=0;i<item.parts.size();++i) {
            if(item.parts[i].sx==0 || item.parts[i].sy==0 || item.parts[i].sz==0)continue;
            auto part=itemDraw(item,&item.parts[i]);part.objectPart=uint32_t(i);
            if(i<item.meshes.size() && item.meshes[i])part.mesh=item.meshes[i];
            out.push_back(std::move(part));
        }
        if(tower.scale.x<=0 || tower.scale.y<=0 || tower.scale.z<=0)return out;
        if(!item.towerFoundation || item.towerTerrainRevision!=revision_) {
            auto foundation=std::make_shared<Mesh>();
            foundation->material=tower.mesh->material;
            // Follow the actual base footprint, excluding overhanging battlements.
            glm::vec3 low= tower.mesh->maximum,high=tower.mesh->minimum;
            const float base=tower.mesh->minimum.y;
            for(const auto& vertex:tower.mesh->vertices)if(vertex.position.y<=base+.4f) {
                low=glm::min(low,vertex.position);high=glm::max(high,vertex.position);
            }
            low.x-=.08f;low.z-=.08f;high.x+=.08f;high.z+=.08f;
            const float top=base+.04f/tower.scale.y;
            const std::array<glm::vec3,4> corners{{{low.x,top,low.z},{low.x,top,high.z},
                {high.x,top,high.z},{high.x,top,low.z}}};
            quad(*foundation,corners[0],corners[1],corners[2],corners[3]);
            for(auto& vertex:foundation->vertices)
                vertex.uv={.174f+(vertex.position.x-low.x)*.0165f,.777f+(vertex.position.z-low.z)*.003f};
            for(size_t side=0;side<corners.size();++side) {
                const auto a=corners[side],b=corners[(side+1)%4];
                const int segments=std::max(1,int(std::ceil(glm::length((b-a)*tower.scale)/.25f)));
                for(int segment=0;segment<segments;++segment) {
                    auto left=glm::mix(a,b,float(segment)/segments),right=glm::mix(a,b,float(segment+1)/segments);
                    auto ground=[&](glm::vec3 p) {
                        const auto world=tower.position+glm::dvec3(tower.rotation*(p*tower.scale));
                        return std::min(top-.01f,(terrainY(float(world.x/4),float(-world.z/4))-
                            float(tower.position.y)-.12f)/tower.scale.y);
                    };
                    const float leftBottom=ground(left),rightBottom=ground(right);
                    // Short masonry courses keep the atlas brickwork at its
                    // authored scale even on steep downhill sides.
                    const float course=.7f/tower.scale.y;
                    for(float y=top;y>std::min(leftBottom,rightBottom);y-=course) {
                        const float bottom=y-course;
                        const auto first=foundation->vertices.size();
                        quad(*foundation,{left.x,std::max(leftBottom,bottom),left.z},
                            {right.x,std::max(rightBottom,bottom),right.z},
                            {right.x,std::max(rightBottom,y),right.z},{left.x,std::max(leftBottom,y),left.z});
                        for(size_t i=first;i<foundation->vertices.size();++i) {
                            auto& v=foundation->vertices[i];
                            // Reuse the intact stonework island in the tower atlas.
                            const float along=glm::length(glm::vec2(v.position.x-a.x,v.position.z-a.z));
                            v.uv={.174f+along*.0165f,.777f+(v.position.y-bottom)*tower.scale.y*.0277f};
                        }
                    }
                }
            }
            foundation->bounds();item.towerFoundation=std::move(foundation);
            item.towerTerrainRevision=revision_;
        }
        tower.mesh=item.towerFoundation;tower.objectPart=uint32_t(item.parts.size());
        out.push_back(std::move(tower));
        return out;
    }
    if(d.type==ItemType::FelledTree && assets_.count("felled_bark")) {
        const int species=timberSpecies(d.material);
        const auto suffix=species?"_"+std::to_string(species):std::string{};
        if(!item.felledDraws.empty() && item.felledTerrainRevision==revision_)return item.felledDraws;
        auto draw=itemDraw(item,item.parts.empty()?nullptr:&item.parts.front());
        const auto rotation=draw.rotation;
        const float length=-draw.mesh->minimum.z*draw.scale.z;
        if(length>.01f) {
            const auto tip=draw.position+glm::dvec3(rotation*glm::vec3(0,0,-length));
            const float rise=terrainY(float(tip.x/4),float(-tip.z/4))-float(draw.position.y);
            draw.rotation=rotation*glm::angleAxis(std::atan2(rise,length),glm::vec3(1,0,0));
        }
        float lift=0;
        for(const auto& support:felledSupport_[species]) {
            const auto p=draw.position+glm::dvec3(draw.rotation*(support*draw.scale));
            lift=std::max(lift,terrainY(float(p.x/4),float(-p.z/4))-float(p.y));
        }
        draw.position.y+=lift+.01f;
        draw.flags|=TreeLod|BarkSurface;
        out.push_back(draw);
        draw.mesh=assets_.at("felled_leaves"+suffix);
        out.push_back(draw);
        draw.mesh=assets_.at("felled_cut"+suffix);
        draw.flags=(draw.flags&~TreeLod)|CutWood;
        out.push_back(draw);
        item.felledDraws=out;
        item.felledTerrainRevision=revision_;
        return out;
    }
    // Installed paving is shaded by the terrain itself, with no overlapping mesh.
    if (pavingLayer(d)>=0) return out;
    // The durable field remains available for re-tilling after natural cover
    // returns; hide its old soil decal without removing or respawning it.
    if(uint16_t(d.type)==94) {
        auto chunk=chunks_.find(key(uint16_t(d.tileX)/32,uint16_t(d.tileY)/32));
        if(chunk!=chunks_.end() && chunk->second.ecology.revision &&
           (ecologicalSurface(d.tileX,d.tileY)&31u)!=1) return out;
    }
    if(uint16_t(d.type)==304) {
        auto frame=itemDraw(item,item.parts.empty()?nullptr:&item.parts.front());
        frame.mesh=mirrorFrame_;frame.scale={1,1,1};out.push_back(frame);
        frame.mesh=mirrorSurface_;out.push_back(frame);return out;
    }
    if (item.surface) {
        Draw surface;
        surface.mesh = item.surface;
        surface.position = position(d.tileX, d.tileY, 0);
        surface.object = d.id;
        out.push_back(surface);
        if (uint16_t(d.type) <= 94 || uint16_t(d.type)==368 || uint16_t(d.type)==369 || (uint16_t(d.type)==240 && item.parts.empty()))
            return out;
    }
    if (d.mine.present) {
        for (const auto &mesh : item.meshes) {
            if (!mesh || mesh->indices.empty()) continue;
            Draw draw;
            draw.mesh = mesh;
            draw.position = position(d.tileX + .5f, d.tileY + .5f, d.mine.floor);
            draw.object = d.id;
            draw.flags = MineSurface;
            if (!d.mine.entrance)
                draw.flags |= Underground;
            out.push_back(draw);
        }
        return out;
    }
    if (item.parts.empty()) {
        // A fully collapsed house keeps its server-side footprint and rebuild
        // actions, but has no remaining geometry to draw or pick.
        if (uint16_t(d.type) == 88)
            return out;
        out.push_back(itemDraw(item, nullptr));
        return out;
    }
    for (size_t i = 0; i < item.parts.size(); ++i) {
        const auto& part = item.parts[i];
        if (part.type == 539 ? part.sx <= 0 || std::hypot(part.sy, part.sz) < .001f :
            part.sx == 0 || part.sy == 0 || part.sz == 0)
            continue;
        auto draw = itemDraw(item, &item.parts[i]);
        draw.objectPart = uint32_t(i);
        if(item.parts[i].type==83) {
            auto framePart=item.parts[i];
            framePart.type=81;
            // The frame stays on the authoritative edge when the leaf opens.
            framePart.yaw=framePart.targetEdge ? 1.570796327f : 0.f;
            auto frame=itemDraw(item,&framePart);
            frame.objectPart=uint32_t(i);
            out.push_back(frame);
        }
        if (i < item.meshes.size() && item.meshes[i])
            draw.mesh = item.meshes[i];
        out.push_back(std::move(draw));
    }
    if(uint16_t(d.type)==187 || uint16_t(d.type)==188) {
        auto ship=vessels_.find(d.id);
        if(ship!=vessels_.end()) {
            const auto& v=ship->second.rendered;
            if((v.flags&6)==6 && !(v.flags&1) && v.throttle>0 && v.speed>.01f) {
                for(float side:{-1.f,1.f}) {
                    Draw oar;oar.mesh=model(183);oar.object=d.id;
                    const float beam=v.type==187 ? .8f:1.25f,stroke=std::sin(item.animation*3)*.35f;
                    oar.position=position(v.x/4,v.y/4,vesselBaseHeight(d.id)+.25f)+
                        glm::dvec3(std::cos(v.yaw)*beam*side,0,std::sin(v.yaw)*beam*side);
                    oar.rotation=yaw(v.yaw+stroke*side)*glm::angleAxis(side*-1.45f,glm::vec3(0,0,1));
                    const auto origin=position(v.x/4,v.y/4,vesselBaseHeight(d.id));
                    const auto rock=vesselRock(d.id);
                    oar.position=origin+glm::dvec3(rock*glm::vec3(oar.position-origin));
                    oar.position.y+=vesselHeave(d.id);oar.rotation=rock*oar.rotation;
                    out.push_back(std::move(oar));
                }
            }
        }
    }
    return out;
}
void WorldView::applyClimate(const Climate &climate) {
    climate_ = climate;
    climateAge_ = 0;
    wildlifeAge_ = 0;
    wildlifeClockReady_ = true;
}
void WorldView::updateLighting(float x, float y, float z, float carried, float) {
    localLight_ = {x, y, z};
    carriedLight_ = carried;
    glm::dvec2 foot{double(x) * 4, -double(y) * 4};
    const double travelled = glm::length(foot - previousFoot_);
    if (!footInitialized_ || travelled > 3 || !tileLoaded(int(x), int(y)) ||
        std::abs(z - terrainY(x, y)) > .35f) {
        previousFoot_ = foot;
        footInitialized_ = true;
        return;
    }
    if (travelled >= .55) {
        const auto direction = glm::vec2((foot - previousFoot_) / travelled);
        const auto material = faceMaterial(int(x), int(y));
        if (material == Material::Grass || material == Material::Dirt || material == Material::Sand || material == Material::Peat) {
            glm::vec2 side{-direction.y, direction.x};
            footprints_.push_back({foot + glm::dvec2(side * (rightFoot_ ? .095f : -.095f)), direction, clock_});
            while (footprints_.size() > surfaceMarkCapacity) footprints_.pop_front();
            rightFoot_ = !rightFoot_;
        }
        previousFoot_ = foot;
    }
}
void WorldView::tick(float dt, double elapsedSeconds) {
    clock_ += dt;
    const auto oldKicks = decorationKicks_.size();
    decorationKicks_.erase(std::remove_if(decorationKicks_.begin(), decorationKicks_.end(), [&](const auto& kick) {
        return (!kick.target.stone && clock_-kick.started > 1.4f) || !tileLoaded(kick.target.x,kick.target.y);
    }), decorationKicks_.end());
    if (oldKicks != decorationKicks_.size()) refreshKickedDecorations();
    climateAge_ += dt;
    advanceAmbientClock(elapsedSeconds < 0 ? double(dt) : elapsedSeconds);
    wetness_ += (rainTarget_ - wetness_) * (1 - std::exp(-dt / (rainTarget_ > wetness_ ? 8.f : 150.f)));
    while (!footprints_.empty() && clock_ - footprints_.front().created > 90) footprints_.pop_front();
    if (assetFuture_.valid() && assetFuture_.wait_for(std::chrono::seconds(0)) == std::future_status::ready) {
        auto loaded=assetFuture_.get();
        assets_=std::move(loaded.meshes);
        felledSupport_=std::move(loaded.felledSupport);
        avatars_.reset(asset("player"));
        restPoses_.clear();
        for(int type=242;type<292;++type) {
            const auto key="worn_"+std::to_string(type);
            if(assets_.count(key)) {
                std::ifstream file(assetDir()+"/"+key+".coverage",std::ios::binary);
                std::vector<uint8_t> coverage((std::istreambuf_iterator<char>(file)),std::istreambuf_iterator<char>());
                if(type<252)avatars_.garment(uint16_t(371+type-242),assets_.at(key),coverage);
                if(type>=252 && type<262)avatars_.garment(uint16_t(381+type-252),assets_.at(key),coverage);
                avatars_.garment(uint16_t(type),assets_.at(key),std::move(coverage));
            }
        }
        invalidateWildlife();
        for (const auto &[chunk, trees] : vegetationTrees_)
            dirtyVegetation_.insert(chunk);
        if (assets_.count("stump"))
            stump_ = assets_["stump"];
        for (auto &[id, item] : items_)
            buildItem(item);
    }
    // Several revised pages can arrive in one network poll. Prepare the
    // overview texture and height-error hierarchy once for the whole batch.
    if (distantPagesPending_)
        applyDistant(distantPages_.grid());
    queueTerrain();
    queueSurfaces();
    if (distantDirty_)
        rebuildDistant();
    for (auto &[id, p] : players_) {
        if(auto rest=resting_.find(id);rest!=resting_.end()) {
            const float target=rest->second.state.mode?1.f:0.f;
            rest->second.blend=glm::mix(rest->second.blend,target,1-std::exp(-9.f*std::max(0.f,dt)));
            if(std::abs(rest->second.blend-target)<.001f)rest->second.blend=target;
        }
        if (!p.presentedLocally) {
            const auto before=p.visual;
            p.poseAge+=std::max(0.f,dt);
            float k = 1 - std::exp(-12 * dt);
            const bool teleported=glm::length(glm::vec2(p.def.x,p.def.y)-glm::vec2(p.visual))>8;
            if(teleported) {k=1;p.locomotion.reset(id);p.poseAge=p.poseDuration;}
            if (!vesselPassengerShips_.count(id)) {
                // Measured snapshot intervals preserve a steady remote speed
                // instead of accelerating and braking after every packet.
                const float blend=teleported?1.f:std::min(1.f,p.poseAge/p.poseDuration);
                p.visual.x = glm::mix(p.previous.x, p.def.x, blend);
                p.visual.y = glm::mix(p.previous.y, p.def.y, blend);
                p.visual.z = glm::mix(p.previous.z, p.def.z, blend);
            }
            const auto rest=restState(id);
            if(!teleported && !vesselPassengerShips_.count(id) && (!rest || !rest->mode))
                p.locomotion.travel(glm::length(glm::vec2(p.visual-before))*kTileMetres);
            const float targetYaw=rest && rest->mode?rest->yaw:p.def.yaw;
            p.visual.w += std::remainder(targetYaw - p.visual.w, 6.28318531f) * k;
        }
        p.locomotion.tick(dt,actorStrideMetres(0),actorRunStrideMetres(0));
        if(dt>0)p.motion=p.locomotion.moving?.1f:0;
        advanceActorAttack(dt,p.attack,p.attackRecovery);
        p.animation += dt;
    }
    for (auto &[id, i] : items_) {
        if ((id >> 56) == 5) {
            const auto before = i.visual;
            i.age += std::max(0.f, dt);
            const float blend = std::min(1.f, i.age / i.interpolationDuration);
            const float angle = i.def.renderParts.empty() ? 0.f : i.def.renderParts.front().yaw;
            i.visual.x = glm::mix(i.previous.x, i.def.tileX + i.def.ox, blend);
            i.visual.y = glm::mix(i.previous.y, i.def.tileY + i.def.oy, blend);
            i.visual.z = i.previous.z + std::remainder(angle - i.previous.z, 6.28318531f) * blend;
            if(const auto rider=mountRider(id))i.visual={rider->visual.x,rider->visual.y,rider->visual.w};
            // Keep the walk cycle active for the visible translation only.
            i.locomotion.travel(glm::length(glm::vec2(i.visual-before))*kTileMetres);
            i.locomotion.tick(dt,actorStrideMetres(uint16_t(i.def.type)),actorRunStrideMetres(uint16_t(i.def.type)),
                actorRunStartMetresPerSecond(uint16_t(i.def.type)),actorRunFullMetresPerSecond(uint16_t(i.def.type)));
            if(dt>0)i.motion=i.locomotion.moving?.1f:0;
        } else {
            float k = 1 - std::exp(-8 * dt);
            i.visual.x = glm::mix(i.visual.x, i.def.tileX + i.def.ox, k);
            i.visual.y = glm::mix(i.visual.y, i.def.tileY + i.def.oy, k);
            i.motion = std::max(0.f, i.motion - dt);
        }
        advanceActorAttack(dt,i.attack,i.attackRecovery);
        i.animation += dt;
        i.def.lightSeconds = std::max(0.f, i.def.lightSeconds - dt);
        for (auto &part : i.parts) part.lightSeconds = std::max(0.f, part.lightSeconds - dt);
        for (auto &part : i.def.renderParts) part.lightSeconds = std::max(0.f, part.lightSeconds - dt);
    }
}
Scene WorldView::extract(const Camera &camera) {
    ropeCamera_=camera.position;
    ropeRelief_=!std::getenv("YONDER_NO_SURFACE_EFFECTS");
    Scene scene;
    scene.camera = camera;
    scene.time = clock_;
    if (wildlifeClockReady_)
        scene.vegetationPhase = wildlife::vegetationPhase(wildlife::worldSeconds(
            climate_.calendarDay, climate_.timeOfDayMs, climate_.dayLengthMs, wildlifeAge_));
    const bool underground =
        undergroundAt(float(camera.position.x / 4), float(-camera.position.z / 4), float(camera.position.y));
    glm::vec2 coarsePosition{float(camera.position.x / 4), float(-camera.position.z / 4)};
    if (glm::length(coarsePosition - coarseCamera_) > 8) {
        coarseCamera_ = coarsePosition;
        distantDirty_ = !distant_.corners.empty();
    }
    const float day = climate_.dayLengthMs ? float(climate_.dayLengthMs) : 21600000.f;
    const double elapsed = double(climate_.timeOfDayMs) + double(climateAge_) * 1000;
    const auto calendarDay = climate_.calendarDay + uint32_t(elapsed / day);
    const float hour = float(std::fmod(elapsed, day) / day * 24);
    const float angle = (hour - 6) / 24 * 6.28318531f;
    const float altitude = std::sin(angle);
    const glm::vec3 sunDirection = glm::normalize(glm::vec3(std::cos(angle), altitude, .3f));
    // Skylight persists through twilight; direct sunlight reddens near the horizon.
    const float daylight = glm::smoothstep(-.18f, .28f, altitude);
    const float highSun = glm::smoothstep(.02f, .5f, altitude);
    const float solarStrength = glm::smoothstep(-.015f, .065f, altitude) * glm::mix(.32f, 1.f, highSun);
    // Match the server's 24-day lunar calendar: day 0 is new, day 12 is full.
    const float phase = float(calendarDay % 24) / 24;
    const float illuminated = (1 - std::cos(phase * 6.28318531f)) * .5f;
    const float moonAngle = angle - phase * 6.28318531f;
    const glm::vec3 moonDirection = glm::normalize(glm::vec3(std::cos(moonAngle), std::sin(moonAngle), -.3f));
    const float night = 1 - glm::smoothstep(-.20f, .05f, altitude);
    const float moon = std::pow(illuminated, 1.3f) * glm::smoothstep(0.f, .2f, moonDirection.y) * night;
    float fogWeather = 0;
    for (const auto &weather : climate_.systems) {
        float distance = glm::length(glm::vec2(float(camera.position.x) / 4 - weather.x,
                                               -float(camera.position.z) / 4 - weather.y));
        float strength = std::clamp((weather.radius - distance) / std::max(1.f, weather.radius * .45f), 0.f, 1.f) * weather.intensity / 255.f;
        if (weather.kind == WeatherKind::Fog)
            fogWeather += strength;
        if (weather.kind == WeatherKind::Rain) {
            scene.rain += strength; fogWeather += strength*.35f; scene.wind += strength*.22f;
        }
        if (weather.kind == WeatherKind::Snow) scene.snow += strength;
        if (weather.kind == WeatherKind::Wind)
            scene.wind += strength;
    }
    scene.rain=std::min(1.f,scene.rain); scene.wind=std::min(1.f,scene.wind); fogWeather=std::min(1.f,fogWeather);
    const float latitude=-float(camera.position.z)/4/std::max(1u,climate_.worldHeight);
    const float air=climate_.temperatureOverride>=0?climate_.temperatureOverride:yonder::climate::temperature(latitude,std::max(0.f,terrainY(coarsePosition.x,coarsePosition.y)),
        float(calendarDay),hour,
        scene.rain*4.f+scene.wind*3.f+fogWeather);
    const float snowFraction=yonder::climate::snowFraction(air);
    scene.snow=std::min(1.f,scene.snow+scene.rain*snowFraction);
    scene.rain = std::min(1.f, scene.rain*(1-snowFraction));
    scene.fog += scene.snow*scene.snow*.06f;
    fogWeather += scene.snow;

    fogWeather = std::min(1.f, fogWeather);
    scene.fog += fogWeather * .008f + scene.rain * .001f + scene.rain * scene.rain * .014f;
    const float transmission = std::exp(-2.2f * scene.rain - 2.8f * fogWeather);
    const float airglowTransmission = glm::mix(.3f, 1.f, transmission);
    const float solarWeather = (1 - .75f * scene.rain) * (1 - .65f * fogWeather);
    const glm::vec3 moonColor = glm::vec3(.12f, .17f, .25f) * moon * transmission;
    const glm::vec3 sunColor =
        glm::mix(glm::vec3(1.2f, .26f, .055f), glm::vec3(1.2f, 1.08f, .86f), highSun) * solarStrength * solarWeather;
    // One dominant directional light shares the existing cascades and volume pass.
    const glm::vec3 luminance{.2126f, .7152f, .0722f};
    const bool lunarLight = glm::dot(moonColor, luminance) > glm::dot(sunColor, luminance);
    scene.sunDirection = lunarLight ? moonDirection : sunDirection;
    scene.sunColor = lunarLight ? moonColor : sunColor;
    const glm::vec3 nightAmbient =
        glm::vec3(.0045f, .006f, .009f) * airglowTransmission + glm::vec3(.025f, .034f, .050f) * moon * transmission;
    const glm::vec3 dayAmbient = glm::mix(glm::vec3(.050f, .031f, .030f), glm::vec3(.075f, .105f, .13f), highSun);
    scene.ambient = glm::mix(nightAmbient, dayAmbient * (1 - .65f * std::max(scene.rain,scene.snow)), daylight);
    const glm::vec3 nightSky =
        glm::vec3(.003f, .005f, .010f) * airglowTransmission + glm::vec3(.012f, .024f, .050f) * moon * transmission;
    const glm::vec3 daySky = glm::mix(glm::vec3(.08f, .11f, .21f), glm::vec3(.45f, .64f, .8f), highSun);
    scene.sky = glm::mix(nightSky, glm::mix(daySky, glm::vec3(.55f, .59f, .62f), std::max(scene.rain,scene.snow)) *
                        (1 - .4f * std::max(scene.rain,scene.snow)), daylight);
    scene.celestial = {phase, lunarLight ? 1.f : 0.f, transmission, night};
    // Both bodies remain in the sky even when the other one owns the shadow maps.
    scene.sunSky = {sunDirection, solarStrength * solarWeather};
    scene.moonSky = {moonDirection,
                     glm::smoothstep(-.025f, .025f, moonDirection.y) * transmission * glm::mix(.12f, .8f, night)};
    // A fixed 13x13 tile neighbourhood keeps this independent of world tree count.
    // Continuous radial weights avoid density steps when crossing tile boundaries.
    float canopy = 0;
    for (int y = int(std::floor(coarsePosition.y)) - 6; y <= int(std::floor(coarsePosition.y)) + 6; ++y)
        for (int x = int(std::floor(coarsePosition.x)) - 6; x <= int(std::floor(coarsePosition.x)) + 6; ++x) {
            if (x < 0 || y < 0 || x >= width_ || y >= height_)
                continue;
            auto indexed = treeAt_.find(key(uint16_t(x), uint16_t(y)));
            if (indexed == treeAt_.end())
                continue;
            const auto &tree = trees_.at(indexed->second);
            if (tree.stage == 4)
                continue;
            const auto delta = glm::vec2(tree.tileX + tree.ox, tree.tileY + tree.oy) - coarsePosition;
            canopy += std::max(0.f, 1 - glm::dot(delta, delta) / 36.f) * std::min(1.f, tree.scale / 128.f);
        }
    const float forest = glm::smoothstep(2.f, 22.f, canopy);
    const float aboveGround = float(camera.position.y) - terrainY(coarsePosition.x, coarsePosition.y);
    scene.atmosphereDensity = std::getenv("YONDER_NO_ATMOSPHERE") ? 0
                                                                  : (.002f + .024f * forest) * (1 - .7f * scene.rain) *
                                                                        std::exp(-std::max(0.f, aboveGround - 3) * .1f);
    const bool submerged = !underground && camera.position.y < waterMetres()-.025f && inWater(coarsePosition.x,coarsePosition.y);
    if(submerged) {
        scene.atmosphereDensity=std::getenv("YONDER_NO_ATMOSPHERE") ? 0 : .018f;
        scene.rain=scene.snow=0;
    }
    rainTarget_ = scene.rain;
    if (!std::getenv("YONDER_NO_SURFACE_EFFECTS")) {
        scene.surfaceWetness = std::clamp(wetness_ + scene.rain * .35f, 0.f, 1.f);
        for (const auto &mark : footprints_) {
            float strength = std::max(0.f, 1 - (clock_ - mark.created) / (90.f - scene.rain * 60.f));
            if (strength > 0 && glm::length(mark.position - glm::dvec2(camera.position.x, camera.position.z)) < 10)
                scene.surfaceMarks.push_back({mark.position, mark.direction, strength});
        }
    }
    scene.waterHeight = waterMetres();
    scene.waterBounds = {0, -float(height_) * 4, float(width_) * 4, 0};
    // Keep the outdoor world intact through the portal. Mine lighting and air
    // are spatial volumes, independent of which side of the entrance the camera is on.
    std::vector<const GroundItem *> mineAir;
    std::set<std::pair<int,int>> underwaterEntrances;
    for (const auto &[id, item] : items_) {
        const auto &d = item.def;
        if (!d.mine.present || !d.mine.status) continue;
        if (d.mine.entrance) underwaterEntrances.emplace(d.tileX,d.tileY);
        const auto center = position(d.tileX + .5f, d.tileY + .5f, d.mine.floor + d.mine.rise * .5f);
        if (glm::length(center - camera.position) < 74) mineAir.push_back(&d);
    }
    std::sort(mineAir.begin(), mineAir.end(), [&](const auto *a, const auto *b) {
        auto distance = [&](const auto *d) {
            return glm::length(position(d->tileX + .5f, d->tileY + .5f,
                                       d->mine.floor + d->mine.rise * .5f) - camera.position);
        };
        const auto da = distance(a), db = distance(b);
        return da == db ? a->id < b->id : da < db;
    });
    constexpr int mineDx[]{0, 1, 0, -1}, mineDy[]{1, 0, -1, 0};
    for (const auto *d : mineAir) {
        auto center = position(d->tileX + .5f, d->tileY + .5f, d->mine.floor + d->mine.rise * .5f);
        if (d->mine.entrance) {
            if (scene.minePortals.size() < minePortalCapacity)
                scene.minePortals.push_back(center + glm::dvec3(0, 1.5, 0));
        } else if (scene.mineAir.size() < mineAirCapacity) {
            scene.mineAir.push_back({center, {d->mine.rise * mineDx[d->mine.dir] / 4,
                                             -d->mine.rise * mineDy[d->mine.dir] / 4}});
        }
    }
    scene.mineDustDensity = std::getenv("YONDER_NO_ATMOSPHERE") ? 0 : .13f;
    std::ostringstream caption;
    static constexpr const char* months[]={"Thaw","Seed","Highsun","Harvest","Ember","Frost","Deep","Turning"};
    caption << calendarDay%24+1 << " " << months[(calendarDay/24)%8] << ", " << calendarDay/192 << " CE "
            << int(hour) << ":" << (int(hour * 60) % 60 < 10 ? "0" : "")
            << int(hour * 60) % 60;
    climateCaption_ = caption.str();
    {
        Draw sky;
        sky.mesh = skyMesh_;
        sky.position = camera.position;
        sky.flags = Sky | ViewModel;
        scene.draws.push_back(sky);
        if ((scene.rain > .01f || scene.snow > .01f) && !underground &&
            !shelteredAt(coarsePosition.x, coarsePosition.y, float(camera.position.y))) {
            Draw rain;
            rain.mesh = rainMesh_;
            rain.position = camera.position;
            rain.flags = Rain | ViewModel | Transparent | NoShadowCast;
            rain.color = {1,1,1,scene.snow/(scene.rain+scene.snow+.00001f)};
            scene.draws.push_back(rain);
        }
    }
    int environmentBudget=2;
    if(!underground)for(auto& [key,page]:environment_) {
        if(!page.snow && environmentBudget--<=0)continue;
        environmentMeshes(key.first,key.second,page);
        for(auto mesh:{page.snow,page.ice})if(mesh && !mesh->indices.empty()) {
            Draw cover;cover.mesh=mesh;cover.position=position(key.first*32,key.second*32,0);
            cover.flags=mesh==page.ice?Transparent|NoShadowCast:NoShadowCast;
            if(mesh==page.ice)cover.color.a=-1.f; // General surface shader uses a negative tint alpha for ice.
            scene.draws.push_back(cover);
        }
    }
    scene.terrainRelief = !std::getenv("YONDER_NO_SURFACE_EFFECTS");
    auto detailResources = [&](const Chunk &c) {
        if (!c.page) return std::vector<Id>{};
        // The coarse page cannot hide its inner tiles until the shared fine grid is resident.
        if (scene.terrainRelief) return std::vector<Id>{terrainGrid_->id, terrainRelief_->id, c.page->id};
        return std::vector<Id>{terrainGrid_->id, c.page->id};
    };
    for (const auto &patch : distantPatches_) {
        if (patch.page) {
            scene.staticPages.push_back(patch.page);
            continue;
        }
        // Streamed chunk fallbacks retain their residency-dependent handoff.
        Draw draw;
        draw.mesh = patch.mesh;
        draw.flags = DistantGround | DistantRelief;
        draw.position = patch.position;
        auto detail = chunks_.find(patch.chunk);
        if (detail != chunks_.end())
            draw.residencyDependencies = detailResources(detail->second);
        draw.residencyFallback = true;
        scene.draws.push_back(std::move(draw));
    }
    for (const auto &[k, c] : chunks_)
        if (c.page) {
            Draw draw;
            draw.mesh = terrainGrid_;
            draw.terrain = c.surfacePage ? c.surfacePage : c.page;
            draw.flags = Terrain;
            draw.position = position(c.x * chunkSize_, c.y * chunkSize_, 0);
            draw.residencyDependencies = detailResources(c);
            scene.draws.push_back(std::move(draw));
        }
    {
        const int centerX = int(std::floor(camera.position.x / 4)), centerY = int(std::floor(-camera.position.z / 4));
        // Rock remains fully formed out to 32 m, with its handoff well beyond
        // walking distance. Other surface effects keep their original local area.
        const int radius = scene.terrainRelief ? 17 : 3;
        for (int y = centerY - radius; y <= centerY + radius; ++y)
            for (int x = centerX - radius; x <= centerX + radius; ++x) {
                if (x < 0 || y < 0 || x >= int(width_) || y >= int(height_)) continue;
                const double distance = glm::length(glm::dvec2(x*4+2-camera.position.x,-y*4-2-camera.position.z));
                if (distance >= 68) continue;
                auto chunk = chunks_.find(key(x / chunkSize_, y / chunkSize_));
                if (chunk == chunks_.end() || !chunk->second.page) continue;
                const auto &visualPage=chunk->second.surfacePage ? chunk->second.surfacePage : chunk->second.page;
                const uint32_t mask = visualPage->words[terrainTileWord(x % chunkSize_,y % chunkSize_)];
                if (mask & 1280u) continue;
                const bool nearby = std::abs(x-centerX) <= 3 && std::abs(y-centerY) <= 3;
                const auto material = Material(mask & 255u);
                const bool grass = nearby && material == Material::Grass && !std::getenv("YONDER_NO_GRASS_VOLUME");
                const bool dust = nearby && material == Material::Sand && scene.surfaceWetness < .7f &&
                                  !std::getenv("YONDER_NO_SURFACE_EFFECTS");
                const bool splash = nearby && scene.rain > .08f && !std::getenv("YONDER_NO_SURFACE_EFFECTS");
                const bool rock = scene.terrainRelief && rockReliefTile(*visualPage, x % chunkSize_, y % chunkSize_);
                const bool relief = scene.terrainRelief && (rock || distance < 12);
                const bool clutter = nearby && scene.terrainRelief && !std::getenv("YONDER_NO_GROUND_CLUTTER") &&
                                     material != Material::Clay &&
                                     groundClutterTile(*visualPage, x % chunkSize_, y % chunkSize_);
                if (!grass && !dust && !splash && !relief && !clutter) continue;
                auto add = [&](uint32_t effect) {
                    Draw draw;
                    uint32_t seed = uint32_t(x) * 73856093u ^ uint32_t(y) * 19349663u;
                    seed ^= seed >> 16;
                    const auto kicked = kickedClutter_.find(key(x,y));
                    draw.mesh = effect == GroundClutter ? (kicked != kickedClutter_.end() ? kicked->second : groundClutter_[seed % groundClutter_.size()]) :
                                effect == TerrainRelief ? terrainRelief_ : effect == GrassBlades ? grassVolume_ : groundDust_;
                    draw.terrain = visualPage;
                    draw.position = position(x, y, 0);
                    draw.color = {x % chunkSize_, y % chunkSize_, 1, 1};
                    if (effect == GroundClutter) draw.color.z = .8f + (seed & 255u) / 255.f * .45f;
                    draw.flags = effect == TerrainRelief || effect == GroundClutter ? Terrain | effect : Terrain | NoShadowCast | effect |
                                 (effect == GrassBlades ? 0u : uint32_t(Transparent));
                    draw.residencyDependencies = detailResources(chunk->second);
                    draw.lodRange = {0, effect == TerrainRelief && rock ? 69.f : 13.f};
                    scene.draws.push_back(std::move(draw));
                };
                if (relief) add(TerrainRelief);
                if (clutter) add(GroundClutter);
                if (grass) add(GrassBlades);
                if (dust) add(GroundDust);
                if (splash) add(RainSplash);
            }
    }
    if(!underground && !std::getenv("YONDER_NO_UNDERWATER_LIFE"))
        underwater::append(scene,glm::vec3(camera.position),waterMetres(),clock_,width_,height_,[&](float x,float y) {
            if(x<0 || y<0 || x>=width_ || y>=height_ || !tileLoaded(int(x),int(y)) || iceThickness(x,y)>=20 || underwaterEntrances.count({int(x),int(y)}))
                return std::numeric_limits<float>::quiet_NaN();
            return terrainY(x,y);
        });
    extractFish(scene,camera);
    extractWildlife(scene,camera);
    extractCrawlers(scene,camera);
    if (waterMesh_) {
        Draw draw;
        draw.mesh = waterMesh_;
        draw.position = {std::floor(camera.position.x), waterMetres(), std::floor(camera.position.z)};
        draw.flags = Water;
        scene.draws.push_back(draw);
    }
    if (!dirtyVegetation_.empty()) {
        const std::array<std::shared_ptr<Mesh>, 4> pines{asset("pine_lod0"), asset("pine_lod1"), asset("pine_lod2"),
                                                         asset("pine_impostor")};
        for (const auto chunk : dirtyVegetation_) {
            auto indexed = vegetationTrees_.find(chunk);
            if (indexed == vegetationTrees_.end()) {
                vegetation_.erase(chunk);
                continue;
            }
            auto page = std::make_shared<graphics::StaticPage>();
            auto old = vegetation_.find(chunk);
            if (old != vegetation_.end())
                page->id = old->second->id;
            page->draws.reserve(indexed->second.size() * 5);
            for (auto id : indexed->second) {
                const auto &t = trees_.at(id);
                const bool stump = t.stage == 4;
                const float scale = std::max(.15f, t.scale / 128.f);
                const float h = terrainY(t.tileX + t.ox, t.tileY + t.oy);
                const auto rotation = yaw(t.yaw * 6.28318531f / 256);
                for (int lod = 0; lod < (stump ? 1 : 4); ++lod) {
                    Draw draw;
                    const auto suffix=t.type>0 && t.type<=3?"_"+std::to_string(t.type):std::string{};
                    draw.mesh = stump ? (suffix.empty()?stump_:asset("stump"+suffix)) :
                        suffix.empty()?pines[lod]:asset("biome_tree"+suffix+(lod==0?"":lod==3?"_impostor":"_lod1"));
                    if (!draw.mesh || draw.mesh == fallback_)
                        continue;
                    draw.flags |= BarkSurface;
                    if (!stump)
                        draw.flags |= TreeLod;
                    if (!stump && lod == 3)
                        draw.flags |= Billboard;
                    draw.position = position(t.tileX + t.ox, t.tileY + t.oy,
                                             h - (stump || t.type>0 ? draw.mesh->minimum.y : pines[0]->minimum.y) * scale);
                    draw.rotation = rotation;
                    draw.scale = glm::vec3(scale);
                    draw.object = id;
                    // Keep close bark detail; use lighter crowns before dense forests overwhelm integrated GPUs.
                    const float distances[]{0, 16, 40, 80, 2200};
                    draw.lodRange = stump ? glm::vec2(0, 500) : glm::vec2(distances[lod], distances[lod + 1]);
                    if (stump && assets_.count("stump_cut"+suffix)) {
                        Draw cap = draw;
                        cap.mesh = assets_.at("stump_cut"+suffix);
                        cap.flags |= CutWood;
                        page->draws.push_back(std::move(cap));
                    }
                    if (!stump && t.type==0 && lod == 0 && assets_.count("pine_bark") && assets_.count("pine_leaves")) {
                        Draw leaves = draw;
                        draw.mesh = assets_.at("pine_bark");
                        leaves.mesh = assets_.at("pine_leaves");
                        page->draws.push_back(std::move(leaves));
                    }
                    page->draws.push_back(std::move(draw));
                }
            }
            vegetation_[chunk] = std::move(page);
        }
        dirtyVegetation_.clear();
    }
    scene.staticPages.reserve(vegetation_.size());
    for (const auto &[chunk, page] : vegetation_)
        scene.staticPages.push_back(page);
    updateDistantForest(camera);
    for (const auto &[chunk, page] : distantForest_) scene.staticPages.push_back(page);
    for (const auto &[chunk, data] : chunks_)
        if (data.groundcover && !data.groundcover->draws.empty())
            scene.staticPages.push_back(data.kickedGroundcover ? data.kickedGroundcover : data.groundcover);
    for (const auto& kick : decorationKicks_) {
        auto draw = decorationDraw(kick);
        auto root = draw.position;
        if (kick.target.stone) {
            // Clutter's model origin stays at sea level; the terrain shader
            // supplies its height. Cull at the moved stone, not that origin.
            const auto uv = glm::vec2(kick.target.slot&65535u,kick.target.slot>>16)/65535.f;
            root += glm::dvec3(uv.x*4,terrainY(kick.target.x+uv.x,kick.target.y+uv.y),-uv.y*4);
        }
        if (glm::length(root-camera.position) < 16)
            scene.draws.push_back(std::move(draw));
    }
    for(const auto &[chunk,data]:chunks_)
        for(const auto &spring:data.springs)
            if(glm::length(spring.position-camera.position)<80)scene.draws.push_back(spring);
    std::vector<std::pair<double,EntityId>> visibleMirrors;
    for(const auto& [id,item]:items_)if(mirrorType(uint16_t(item.def.type)) && !itemPiles_.anchor(item.def)) {
        const auto base=position(item.def.tileX+item.def.ox,item.def.tileY+item.def.oy,item.def.mineCell?item.def.floorZ:terrainY(item.def.tileX+item.def.ox,item.def.tileY+item.def.oy));
        const float angle=item.def.renderParts.empty()?0:item.def.renderParts.front().yaw;
        const auto center=base+glm::dvec3(yaw(angle)*glm::vec3(0,1.04f,.045f));
        const auto normal=yaw(angle)*glm::vec3(0,0,1);
        const double distance=glm::length(center-camera.position);
        const auto clip=camera.viewProjection()*glm::vec4(glm::vec3(center-camera.position),1);
        if(distance<=8 && glm::dot(glm::dvec3(normal),camera.position-center)>0 && clip.w>0 && std::abs(clip.x)<clip.w+1 && std::abs(clip.y)<clip.w+2)
            visibleMirrors.emplace_back(distance,id);
    }
    std::sort(visibleMirrors.begin(),visibleMirrors.end());if(visibleMirrors.size()>2)visibleMirrors.resize(2);
    std::sort(visibleMirrors.begin(),visibleMirrors.end(),[](const auto& a,const auto& b){return a.second<b.second;});
    for (const auto &[id, item] : items_) {
        if(const auto pile=itemPiles_.anchor(item.def)) {
            if(id==pile) scene.draws.push_back(itemPileDraw(item.def));
            continue;
        }
        auto draws = itemDraws(item);
        if(mirrorType(uint16_t(item.def.type)) && !draws.empty()) {
            Draw frame=draws.front();if(uint16_t(item.def.type)==304) {frame.mesh=mirrorFrame_;frame.scale={1,1,1};draws={frame};}
            const bool ornate=uint16_t(item.def.type)==335;
            Draw surface=frame;surface.mesh=ornate?ornateMirrorSurface_:mirrorSurface_;surface.color=glm::vec4(1);
            auto active=std::find_if(visibleMirrors.begin(),visibleMirrors.end(),[mirrorId=id](const auto& pair){return pair.second==mirrorId;});
            if(active!=visibleMirrors.end()) {
                surface.mirror=int(scene.mirrors.size());
                scene.mirrors.push_back({id,surface.position+glm::dvec3(surface.rotation*glm::vec3(0,1.04f,ornate?.029f:.045f)),surface.rotation*glm::vec3(0,0,1)});
            }
            draws.push_back(surface);
        }
        const size_t firstBody = scene.draws.size();
        scene.draws.insert(scene.draws.end(), std::make_move_iterator(draws.begin()),
                           std::make_move_iterator(draws.end()));
        const auto &lightItem = item;
        auto appendLight = [&](uint16_t type, float seconds, EntityId lightId, const Draw *body, bool attached = false) {
            auto profile = lightProfile(type);
            auto pos =
                position(lightItem.def.tileX + lightItem.def.ox, lightItem.def.tileY + lightItem.def.oy,
                         (lightItem.def.mineCell ? lightItem.def.floorZ
                                            : terrainY(lightItem.def.tileX + lightItem.def.ox, lightItem.def.tileY + lightItem.def.oy)) +
                             profile.height);
            if (profile.bodyAnchor && body && body->mesh != fallback_) {
                const glm::vec3 wick{profile.wickX, profile.height, profile.wickZ};
                pos = body->position + glm::dvec3(body->rotation * (wick * body->scale));
            } else if (type == 133 && body && body->mesh != fallback_) {
                auto tip = glm::vec3((body->mesh->minimum.x + body->mesh->maximum.x) * .5f,
                                     body->mesh->maximum.y,
                                     (body->mesh->minimum.z + body->mesh->maximum.z) * .5f);
                pos = body->position + glm::dvec3(body->rotation * (tip * body->scale));
                pos.y += .008f;
            } else if (attached && body && body->mesh != fallback_) {
                // Legacy fires use a ground-relative height. On a ship their
                // ground is the child's moving deck transform.
                pos = body->position + glm::dvec3(body->rotation * (glm::vec3(0, profile.height, 0) * body->scale));
            }
            // Radius measures source-to-surface reach, not camera visibility.
            // Loaded flames remain visible independently of the point-light budget.
            float intensity = profile.intensity * lightFlicker(clock_, lightId, profile.flicker) *
                              lightFuelFade(seconds);
            scene.lights.push_back(
                {pos + glm::dvec3(0, profile.flameHeight * .35f, 0),
                 glm::vec3(profile.red, profile.green, profile.blue) * intensity, profile.radius});
            for (unsigned tongue = 0; tongue < profile.flameCount; ++tongue) {
                Draw flame;
                flame.mesh = flameMesh_;
                float phase = float(lightId % 997) * .618f + tongue * 2.399963f;
                float spread = tongue ? profile.flameHeight * .18f : 0;
                flame.position = pos + glm::dvec3(std::cos(phase) * spread, profile.flameOffset,
                                                   std::sin(phase) * spread);
                flame.scale = {profile.flameHeight * .65f,
                               profile.flameHeight * lightFuelFade(seconds) * (tongue ? .78f : 1.f), 1};
                // Upright billboards keep the root at the wick even when looking down.
                flame.flags = Transparent | Unlit | Flame | Billboard | NoShadowCast;
                flame.color = {1, 1, 1, phase};
                scene.draws.push_back(flame);
            }
        };
        if (item.def.lightSeconds > 0)
            appendLight(uint16_t(item.def.type), item.def.lightSeconds, id,
                        draws.empty() ? nullptr : &scene.draws[firstBody]);
        // Each supported lamp keeps its own timer and wick transform. Its body
        // remains part of the furniture's cached draw list and pick identity.
        for (size_t partIndex = 0; partIndex < item.parts.size(); ++partIndex) {
            const auto &part = item.parts[partIndex];
            if ((part.targetKind != 12 && part.targetKind != 13) || part.lightSeconds <= 0) continue;
            for (size_t drawIndex = 0; drawIndex < draws.size(); ++drawIndex) {
                const auto &body = scene.draws[firstBody + drawIndex];
                if (body.objectPart != partIndex) continue;
                appendLight(part.type, part.lightSeconds, part.expectedChild, &body, true);
                break;
            }
        }
    }
    bool restingHands=false;
    for (const auto &[id, p] : players_) {
        if(p.local && restViewActive(id)) restingHands=true;
        auto draws=playerDraws(id);
        for(auto& draw:draws) {draw.reflectionOnly=p.local && draw.object==id;scene.draws.push_back(std::move(draw));}
    }
    for (const auto &[id, w] : walls_) {
        Draw draw;
        draw.mesh = asset("wooden-fence");
        float x = w.x + (w.kind == EdgeKind::Horizontal ? .5f : 0), y = w.y + (w.kind == EdgeKind::Vertical ? .5f : 0);
        draw.position = position(x, y, terrainY(x, y));
        draw.rotation = yaw(w.kind == EdgeKind::Vertical ? 1.570796327f : 0);
        draw.object = id;
        float width = draw.mesh->maximum.x - draw.mesh->minimum.x;
        draw.scale.x = 4 / std::max(.01f, width);
        scene.draws.push_back(draw);
    }
    // Only eight point lights reach the renderer. Select the nearest few without
    // sorting a whole village's lights, keeping a slot for carried illumination.
    // Visible flames remain independent of this point-light budget.
    const size_t worldLightSlots = kLocalLightCapacity - (carriedLight_ > 0 ? 1u : 0u);
    const size_t keptLights = std::min(worldLightSlots, scene.lights.size());
    std::partial_sort(scene.lights.begin(), scene.lights.begin() + keptLights, scene.lights.end(),
                      [&](const auto &a, const auto &b) {
        const auto da = a.position - camera.position, db = b.position - camera.position;
        return glm::dot(da, da) < glm::dot(db, db);
    });
    scene.lights.resize(keptLights);
    if (carriedLight_ > 0) {
        const float intensity = 2.f * lightFuelFade(carriedLight_);
        scene.lights.insert(scene.lights.begin(),
            {camera.position + glm::dvec3(0, -.4, 0), glm::vec3(1, .65f, .3f) * intensity, 10, true});
    }
    if (hasHeld_ && !restingHands) {
        Draw draw;
        draw.mesh = model(uint16_t(held_));
        auto invView = glm::inverse(camera.view());
        draw.position = camera.position + glm::dvec3(invView * glm::vec4(.35f, -.35f, -.65f, 0));
        draw.rotation = glm::quat_cast(invView) * glm::angleAxis(-.5f, glm::vec3(1, 0, 0));
        draw.scale = glm::vec3(.7f);
        if(uint16_t(held_)==476 || uint16_t(held_)==478) {
            // Grip long shafts below their centre; their tips project forward.
            draw.rotation=glm::quat_cast(invView)*glm::angleAxis(-.9f,glm::vec3(1,0,0));
            const float grip=(draw.mesh->maximum.y-draw.mesh->minimum.y)*.35f;
            draw.position-=glm::dvec3(draw.rotation*glm::vec3(0,grip*draw.scale.y,0));
        }
        draw.flags = ViewModel | (underground ? Underground : 0u);
        if(luxuryType(uint16_t(held_)) && heldDetails_.type==held_)
            appendLuxury(scene.draws,draw,heldDetails_,[this](uint16_t t){return model(t);});
        else scene.draws.push_back(draw);
    }
    if (combat_.offHand && !restingHands) {
        Draw draw;
        const auto type=offHandDetails_.id==combat_.offHand?uint16_t(offHandDetails_.type):uint16_t(156);
        draw.mesh = model(type);
        auto inv = glm::inverse(camera.view());
        draw.position = camera.position + glm::dvec3(inv * glm::vec4(-.28f, -.2f, -.43f, 0));
        draw.rotation = glm::quat_cast(inv) * glm::angleAxis(glm::radians(80.f), glm::vec3(1, 0, 0));
        draw.scale = glm::vec3(type==479?.7f:.55f);
        draw.flags = ViewModel | (underground ? Underground : 0u);
        const InvItem* accessory=nullptr;
        const auto equipment=equipment_.find(combat_.actor);
        if(equipment!=equipment_.end())for(const auto& [zone,item]:equipment->second.accessories)
            if(zone==7 && item.id==combat_.offHand)accessory=&item;
        if(accessory)appendLuxury(scene.draws,draw,*accessory,[this](uint16_t t){return model(t);});
        else scene.draws.push_back(draw);
    }
    if (terrainToolActive_ && (highlight_.kind == WorldPick::Kind::Tile || highlight_.kind == WorldPick::Kind::Edge)) {
        float x = highlight_.x, y = highlight_.y;
        float x1 = x + 1, y1 = y + 1;
        if (highlight_.kind == WorldPick::Kind::Edge) {
            if (highlight_.edge == EdgeKind::Horizontal) {
                y -= .04f;
                y1 = y + .08f;
            } else {
                x -= .04f;
                x1 = x + .08f;
            }
        }
        if (!highlightMesh_ || highlight_ != builtHighlight_ || highlightRevision_ != revision_) {
            auto mesh = std::make_shared<Mesh>();
            auto v = [&](float xx, float yy) {
                return glm::vec3((xx - x) * 4, terrainY(xx, yy) + .035f, -(yy - y) * 4);
            };
            quad(*mesh, v(x, y), v(x1, y), v(x1, y1), v(x, y1));
            mesh->bounds();
            highlightMesh_ = mesh;
            builtHighlight_ = highlight_;
            highlightRevision_ = revision_;
        }
        Draw draw;
        draw.mesh = highlightMesh_;
        draw.position = position(x, y, 0);
        draw.flags = Transparent | Unlit | GridOutline;
        scene.draws.push_back(draw);
    }
    return scene;
}
WorldPick WorldView::pick(const Ray &ray, float px, float py) {
    WorldPick best;
    float distance = 32.f;
    auto hit = [&](const Draw &draw, float &t, uint32_t* triangle = nullptr) {
        if (!draw.mesh)
            return false;
        auto inverse = glm::inverse(glm::mat4_cast(draw.rotation) * glm::scale(glm::mat4(1), draw.scale));
        Ray local;
        local.origin = glm::vec3(inverse * glm::vec4(glm::vec3(ray.origin - draw.position), 1));
        local.direction = glm::vec3(inverse * glm::vec4(ray.direction, 0));
        return graphics::intersectSkinned(*draw.mesh, draw.pose ? *draw.pose : draw.bones, local, .02f, distance, t, triangle);
    };
    auto close = [&](float x, float y) { return std::hypot(x - px, y - py) < 8; };
    auto groundPick = [&](float x, float y) {
        WorldPick target;
        int tx = int(x), ty = int(y);
        float fx = x - tx, fy = y - ty;
        bool onX = fx < .05f || fx > .95f, onY = fy < .05f || fy > .95f;
        if (onX && onY)
            return target;
        if (onY) {
            target.kind = WorldPick::Kind::Edge;
            target.edge = EdgeKind::Horizontal;
            target.x = tx;
            target.y = ty + (fy > .5f);
            target.label = "tile edge";
        } else if (onX) {
            target.kind = WorldPick::Kind::Edge;
            target.edge = EdgeKind::Vertical;
            target.x = tx + (fx > .5f);
            target.y = ty;
            target.label = "tile edge";
        } else {
            target.kind = WorldPick::Kind::Tile;
            target.x = tx;
            target.y = ty;
            target.material = faceMaterial(tx, ty);
            target.label = std::string(materialName(target.material)) + " tile";
            if(iceThickness(tx+.5f,ty+.5f)<20) {
                const auto resource=underwater::node(tx,ty,waterMetres()-terrainY(tx+.5f,ty+.5f));
                if(resource) target.label=std::string(itemName(ItemType(resource)))+" seabed";
            }
            for (const auto& [id,item]:items_)
                if (item.def.tileX==tx && item.def.tileY==ty && pavingLayer(item.def)>=0) {
                    target.id=id;target.itemType=item.def.type;target.quality=item.def.quality;
                    target.label=itemDisplayName(item.def)+" QL "+std::to_string(int(item.def.quality));
                    break;
                }
        }
        return target;
    };
    for (const auto &[id, item] : items_) {
        const auto &d = item.def;
        const auto pile=itemPiles_.anchor(d);
        if(pile && id!=pile) continue;
        if (d.renderParts.empty() && !close(d.tileX + d.ox, d.tileY + d.oy))
            continue;
        auto draws = pile ? std::vector<Draw>{itemPileDraw(d)} : itemDraws(item);
        for (size_t index = 0; index < draws.size(); ++index) {
            float t;
            uint32_t triangle = 0;
            if (!hit(draws[index], t, &triangle))
                continue;
            const auto objectPart=uint16_t(d.type)==539 && item.ropeVisual &&
                triangle<item.ropeVisual->triangleParts.size()?item.ropeVisual->triangleParts[triangle]:draws[index].objectPart;
            distance = t;
            best = {};
            best.id = id;
            if(pile) {
                best.kind=WorldPick::Kind::Pile;
                best.label="Pile of items";
                continue;
            }
            best.itemType = d.type;
            best.quality = d.quality;
            best.kind = d.mine.present ? WorldPick::Kind::Mine : WorldPick::Kind::Item;
            best.label = itemDisplayName(d) + " QL " + std::to_string(int(d.quality));
            if (item.surface && index == 0) {
                // Field soil sits above terrain, so its border must expose the
                // same edge target when a ruined wall has no visible frame.
                auto point = ray.origin + glm::dvec3(ray.direction * t);
                best = groundPick(float(point.x / 4), float(-point.z / 4));
                if (best.kind == WorldPick::Kind::Tile) {
                    best.id = id;
                    best.itemType = d.type;
                    best.quality = d.quality;
                    best.label = itemDisplayName(d) + " QL " + std::to_string(int(d.quality));
                }
            } else if (d.mine.present) {
                // Use the actual hit triangle: fractured walls can recess farther
                // than the old proximity band, and floors/supports are not walls.
                const auto& faces = draws[index].mesh->pickFaces;
                if (triangle < faces.size()) best.mineFace = faces[triangle];
                best.label = d.mine.status == 2 ? "Collapsed passage — clear rubble" : "Mine passage";
            } else if (objectPart < item.parts.size()) {
                const auto &part = item.parts[objectPart];
                if (part.targetKind == 1 || part.targetKind == 2) {
                    best.kind = part.targetKind == 1 ? WorldPick::Kind::Tile : WorldPick::Kind::Edge;
                    best.x = part.targetX;
                    best.y = part.targetY;
                    best.edge = EdgeKind(part.targetEdge);
                    best.label = expansionVisual(part.type).name;
                } else if (part.targetKind == 13 && part.expectedChild) {
                    best.kind = WorldPick::Kind::DeckItem;
                    best.expectedChild = part.expectedChild;
                    best.itemType = ItemType(part.type);
                    best.label = std::string(expansionVisual(part.type).name) + " on " + itemDisplayName(d);
                } else if (part.targetKind == 12 && part.expectedChild) {
                    // A vase and its flowers are two visual parts of the same
                    // surface child. The first part names the actual item.
                    const auto primary=std::find_if(item.parts.begin(),item.parts.end(),[&](const auto& candidate) {
                        return candidate.targetKind==12 && candidate.targetX==part.targetX &&
                            candidate.expectedChild==part.expectedChild;
                    });
                    best.kind = WorldPick::Kind::SurfaceItem;
                    best.x = part.targetX;
                    best.expectedChild = part.expectedChild;
                    best.itemType = ItemType(primary->type);
                    best.label = std::string(expansionVisual(primary->type).name) + " on " + itemDisplayName(d);
                }
            }
        }
    }
    for (int cx = std::max(0, int(std::floor((px - 8) / chunkSize_))); cx <= int(std::floor((px + 8) / chunkSize_));
         ++cx)
        for (int cy = std::max(0, int(std::floor((py - 8) / chunkSize_))); cy <= int(std::floor((py + 8) / chunkSize_));
             ++cy) {
            auto chunk = vegetationTrees_.find(key(uint16_t(cx), uint16_t(cy)));
            if (chunk == vegetationTrees_.end())
                continue;
            for (auto id : chunk->second) {
                const auto &tree = trees_.at(id);
                float x = tree.tileX + tree.ox, y = tree.tileY + tree.oy;
                if (!close(x, y))
                    continue;
                Draw draw;
                draw.mesh = tree.stage == 4 ? (tree.type>0 && tree.type<=3?asset("stump_"+std::to_string(tree.type)):stump_) : tree.type>0 && tree.type<=3 ? asset("biome_tree_"+std::to_string(tree.type)) : asset("pine_lod0");
                if (!draw.mesh || draw.mesh == fallback_)
                    continue;
                float scale = std::max(.15f, tree.scale / 128.f);
                draw.position = position(x, y, terrainY(x, y) - draw.mesh->minimum.y * scale);
                draw.rotation = yaw(tree.yaw * 6.28318531f / 256);
                draw.scale = glm::vec3(scale);
                float t;
                bool found = hit(draw, t);
                if (tree.stage == 4 && assets_.count("stump_cut")) {
                    Draw cap = draw;
                    cap.mesh = assets_.at("stump_cut");
                    cap.flags |= CutWood;
                    float capT;
                    if (hit(cap, capT) && (!found || capT < t)) {
                        t = capT;
                        found = true;
                    }
                }
                if (found) {
                    distance = t;
                    best = {};
                    best.kind = WorldPick::Kind::Tree;
                    best.id = id;
                    best.x = tree.tileX;
                    best.y = tree.tileY;
                    best.label = tree.stage == 4 ? "tree stump" : tree.type == 1 ? "dwarf willow" : tree.type == 2 ? "date palm" : tree.type == 3 ? "kapok tree" : "pine tree";
                }
            }
        }
    for (const auto &[id, p] : players_)
        if (!p.local && close(p.visual.x, p.visual.y)) {
            float t;
            for(const auto& draw:playerDraws(id)) if (hit(draw, t)) {
                distance = t;
                best = {};
                best.kind = WorldPick::Kind::Player;
                best.id = id;
                best.playerName = p.def.name;
                best.label = p.def.name;
            }
        }
    for (const auto &[id, w] : walls_) {
        float x = w.x + (w.kind == EdgeKind::Horizontal ? .5f : 0), y = w.y + (w.kind == EdgeKind::Vertical ? .5f : 0);
        if (!close(x, y))
            continue;
        Draw draw;
        draw.mesh = asset("wooden-fence");
        draw.position = position(x, y, terrainY(x, y));
        draw.rotation = yaw(w.kind == EdgeKind::Vertical ? 1.570796327f : 0);
        draw.scale.x = 4 / std::max(.01f, draw.mesh->maximum.x - draw.mesh->minimum.x);
        float t;
        if (hit(draw, t)) {
            distance = t;
            best = {};
            best.kind = WorldPick::Kind::Wall;
            best.x = w.x;
            best.y = w.y;
            best.edge = w.kind;
            best.label = "wooden wall";
        }
    }
    bool previousValid = false;
    float previous = 0, previousT = 0;
    const bool ropeHit=best.kind==WorldPick::Kind::Item && uint16_t(best.itemType)==539;
    auto delta = [&](float t, float &value) {
        auto p = ray.origin + glm::dvec3(ray.direction * t);
        float x = float(p.x / 4), y = float(-p.z / 4);
        if (!tileLoaded(int(std::floor(x)), int(std::floor(y))) || mineOpening(int(x), int(y)))
            return false;
        if(ropeHit && ropeRelief_) {
            // Rock relief also moves X/Z. Invert that small displacement before
            // testing occlusion, so inset strands are not hidden by the unseen
            // physical heightfield. Other terrain targeting remains unchanged.
            glm::dvec2 parameter(p.x,p.z);
            for(int i=0;i<3;++i) {
                const auto surface=ropeSurface(parameter).point(ropeCamera_,true);
                parameter+=glm::dvec2(p.x-surface.x,p.z-surface.z);
            }
            value=float(p.y-ropeSurface(parameter).point(ropeCamera_,true).y);
        } else value = float(p.y) - terrainY(x, y);
        return true;
    };
    for (float t = .02f; t <= distance; t += .15f) {
        float current;
        if (!delta(t, current)) {
            previousValid = false;
            continue;
        }
        if (previousValid && previous >= 0 && current <= 0) {
            float lo = previousT, hi = t;
            for (int i = 0; i < 12; ++i) {
                float mid = (lo + hi) * .5f, d;
                if (delta(mid, d) && d > 0)
                    lo = mid;
                else
                    hi = mid;
            }
            auto p = ray.origin + glm::dvec3(ray.direction * hi);
            float x = float(p.x / 4), y = float(-p.z / 4);
            if (!close(x, y))
                break;
            best = groundPick(x, y);
            distance = hi;
            break;
        }
        previous = current;
        previousT = t;
        previousValid = true;
    }
    pickDecoration(ray, px, py, best, distance);
    return best;
}
void WorldView::refreshKickedDecorations() {
    // Rebuild only on a kick, plant recovery, or unload. Ordinary frames reuse
    // the immutable pages and meshes, including every untouched decoration.
    kickedClutter_.clear();
    for (auto& [id, chunk] : chunks_) chunk.kickedGroundcover.reset();
    std::map<uint32_t,std::set<uint32_t>> rocks, plants;
    for (const auto& kick : decorationKicks_) {
        const auto& target = kick.target;
        if (target.stone) rocks[key(target.x,target.y)].insert(target.slot);
        else plants[key(target.x/chunkSize_,target.y/chunkSize_)].insert(target.slot);
    }
    for (const auto& [tile, removed] : rocks) {
        const int x = tile >> 16, y = tile & 65535u;
        const auto& roots = removed;
        kickedClutter_[tile] = clutterSubset(*groundClutter_[clutterVariant(x,y)], [&roots](const auto& v) {
            return v.color.a != 2 || !roots.count(clutterRoot(v));
        });
    }
    for (const auto& [id, removed] : plants) {
        auto chunk = chunks_.find(id);
        if (chunk == chunks_.end() || !chunk->second.groundcover) continue;
        auto page = std::make_shared<StaticPage>();
        const auto& original = chunk->second.groundcover->draws;
        page->draws.reserve(original.size());
        for (uint32_t i = 0; i < original.size(); ++i)
            if (!removed.count(i & ~1u)) page->draws.push_back(original[i]);
        chunk->second.kickedGroundcover = std::move(page);
    }
}
Draw WorldView::decorationDraw(const DecorationKick& kick) const {
    Draw draw = kick.draw;
    const float age = std::max(0.f,clock_-kick.started);
    if (kick.target.stone) {
        const float t = std::min(1.f,age/.65f);
        draw.position += glm::dvec3(kick.offset * (1-(1-t)*(1-t)));
        draw.position.y += .22f * std::abs(std::sin(t*6.2831853f)) * (1-t);
    } else {
        const float bend = .72f * std::sin(age*12.f) * std::exp(-age*3.8f);
        const glm::vec3 axis = glm::normalize(glm::vec3(-kick.offset.z,0,kick.offset.x));
        draw.rotation = glm::angleAxis(bend,axis) * draw.rotation;
    }
    return draw;
}
bool WorldView::kickDecoration(const GroundDecoration& target, float px, float py, float pz, float heading) {
    if (!target.valid) return false;
    auto chunk = chunks_.find(key(target.x/chunkSize_,target.y/chunkSize_));
    if (chunk == chunks_.end() || !chunk->second.groundcover) return false;
    auto& c = chunk->second;
    Draw draw;
    glm::vec2 root;
    if (target.stone) {
        const auto variant = clutterVariant(target.x,target.y);
        const auto mesh = clutterStones_[variant].find(target.slot);
        if (mesh == clutterStones_[variant].end()) return false;
        root = glm::vec2(target.x,target.y) + glm::vec2(target.slot&65535u,target.slot>>16)/65535.f;
        draw.mesh = mesh->second;
        draw.terrain = c.surfacePage ? c.surfacePage : c.page;
        draw.position = position(target.x,target.y,0);
        uint32_t seed = uint32_t(target.x)*73856093u ^ uint32_t(target.y)*19349663u;
        seed ^= seed>>16;
        draw.color = {float(target.x%chunkSize_),float(target.y%chunkSize_),.8f+(seed&255u)/255.f*.45f,1};
        draw.flags = Terrain | GroundClutter;
        draw.lodRange = {0,13};
    } else {
        const auto tile = c.decorationTiles.find(key(target.x,target.y));
        if (tile == c.decorationTiles.end() ||
            std::find(tile->second.begin(),tile->second.end(),target.slot) == tile->second.end()) return false;
        draw = c.groundcover->draws[target.slot];
        draw.flags &= ~uint32_t(TreeLod);
        draw.lodRange = {0,42};
        root = {draw.position.x/4,-draw.position.z/4};
    }
    const auto old = std::find_if(decorationKicks_.begin(),decorationKicks_.end(),[&](const auto& k){return k.target == target;});
    if (old != decorationKicks_.end()) {
        if (!target.stone || clock_-old->started < .65f) return false;
        const auto moved = decorationDraw(*old);
        const auto delta = moved.position-draw.position;
        root += glm::vec2(delta.x,-delta.z)/4.f;
        draw = moved;
    }
    if (glm::length(root-glm::vec2(px,py))*4 > 2.4f || std::abs(terrainY(root.x,root.y)-pz) > 1.8f)
        return false;
    // No collision, inventory, terrain or network state changes. Keep the
    // recent stones bounded; plants recover after their brief spring motion.
    glm::vec3 direction(std::sin(heading),0,-std::cos(heading));
    glm::vec3 offset = direction * (target.stone ? 1.15f : 1.f);
    if (target.stone) {
        const float endX = root.x+offset.x/4, endY = root.y-offset.z/4;
        if (!tileLoaded(int(std::floor(endX)),int(std::floor(endY))) || mineOpening(int(endX),int(endY))) return false;
        const float endHeight = terrainY(endX,endY);
        if (endHeight < waterMetres()+.08f || std::abs(endHeight-terrainY(root.x,root.y)) > .4f) return false;
        offset.y = endHeight-terrainY(root.x,root.y);
    }
    if (old != decorationKicks_.end()) decorationKicks_.erase(old);
    if (decorationKicks_.size() >= 24) decorationKicks_.pop_front();
    decorationKicks_.push_back({target,draw,offset,clock_});
    refreshKickedDecorations();
    return true;
}
void WorldView::pickDecoration(const Ray& ray, float px, float py, WorldPick& best, float distance) {
    // Construction, mine faces and tile borders keep their established targets.
    if (best.kind != WorldPick::Kind::None && (best.kind != WorldPick::Kind::Tile || best.id)) return;
    for (const auto& kick : decorationKicks_) {
        if (!kick.target.stone || clock_-kick.started < .65f) continue;
        auto proxy = decorationDraw(kick);
        const auto uv = glm::vec2(kick.target.slot&65535u,kick.target.slot>>16)/65535.f;
        const glm::vec2 root(proxy.position.x/4+uv.x,-proxy.position.z/4+uv.y);
        if (glm::length(root-glm::vec2(px,py))*4 > 2.4f) continue;
        proxy.position.y += terrainY(kick.target.x+uv.x,kick.target.y+uv.y);
        float t;
        if (!decorationBoundsHit(proxy,ray,distance,t,.16f)) continue;
        distance=t; best={}; best.kind=WorldPick::Kind::Tile;
        best.x=uint16_t(root.x);best.y=uint16_t(root.y);best.material=faceMaterial(best.x,best.y);
        best.decoration=kick.target;best.label=std::string("loose stone on ")+materialName(best.material)+" tile";
    }
    // At most nine nearby tiles: no traversal of every plant in the world.
    for (int y = std::max(0,int(py)-1); y <= int(py)+1; ++y)
        for (int x = std::max(0,int(px)-1); x <= int(px)+1; ++x) {
            const auto chunk = chunks_.find(key(x/chunkSize_,y/chunkSize_));
            if (chunk == chunks_.end() || !tileLoaded(x,y)) continue;
            const auto& c = chunk->second;
            auto consider = [&](const Draw& draw, GroundDecoration target, glm::vec2 root, const char* name) {
                if (glm::length(root-glm::vec2(px,py))*4 > 2.4f ||
                    std::any_of(decorationKicks_.begin(),decorationKicks_.end(),[&](const auto& k){return k.target==target;})) return;
                float t;
                if (!decorationBoundsHit(draw,ray,distance,t,target.stone ? .16f : 0.f)) return;
                if (!target.stone) {
                    auto inverse = glm::inverse(glm::mat4_cast(draw.rotation)*glm::scale(glm::mat4(1),draw.scale));
                    Ray local{glm::vec3(inverse*glm::vec4(glm::vec3(ray.origin-draw.position),1)),
                              glm::vec3(inverse*glm::vec4(ray.direction,0))};
                    if (!graphics::intersect(*draw.mesh,local,.02f,distance,t)) return;
                }
                distance = t;
                best = {}; best.kind = WorldPick::Kind::Tile;
                best.x = x; best.y = y; best.material = faceMaterial(x,y); best.decoration = target;
                best.label = std::string(name)+" on "+materialName(best.material)+" tile";
            };
            const auto plants = c.decorationTiles.find(key(x,y));
            if (c.groundcover && plants != c.decorationTiles.end())
                for (const auto slot : plants->second) {
                    const auto& draw = c.groundcover->draws[slot];
                    consider(draw,{uint16_t(x),uint16_t(y),slot,false,true},
                             {draw.position.x/4,-draw.position.z/4},"plant");
                }
            const auto& page = c.surfacePage ? c.surfacePage : c.page;
            if (!page || std::getenv("YONDER_NO_GROUND_CLUTTER") || std::getenv("YONDER_NO_SURFACE_EFFECTS")) continue;
            const uint32_t mask = page->words[terrainTileWord(x%chunkSize_,y%chunkSize_)];
            if ((mask&1792u) || Material(mask&255u)==Material::Clay || !groundClutterTile(*page,x%chunkSize_,y%chunkSize_)) continue;
            for (const auto& [slot,mesh] : clutterStones_[clutterVariant(x,y)]) {
                const auto root = glm::vec2(x,y)+glm::vec2(slot&65535u,slot>>16)/65535.f;
                const float height = terrainY(root.x,root.y);
                if (height <= waterMetres()+.08f) continue;
                Draw proxy; proxy.mesh=mesh; proxy.position=position(x,y,height);
                consider(proxy,{uint16_t(x),uint16_t(y),slot,true,true},root,"loose stone");
            }
        }
}

std::string WorldView::terrainInspectionLabel(const WorldPick &p, float x, float y, float skill, ItemType tool) const {
    if (p.kind != WorldPick::Kind::Tile && p.kind != WorldPick::Kind::Edge)
        return {};
    return terrainInspection(corners_, width_, height_, p.kind == WorldPick::Kind::Edge, p.edge, p.x, p.y, x, y, skill,
                             tool);
}
} // namespace yonder

namespace yonder {
// Pure presentation: no identities, picking, network requests or server state.
void WorldView::extractFish(Scene& scene,const Camera& camera) {
    if(!ambientFishEnabled || std::getenv("YONDER_NO_AMBIENT_FISH")){fishSchools_.clear();return;}
    const int cx=int(std::floor(camera.position.x/4)),cy=int(std::floor(-camera.position.z/4));
    for(auto it=fishSchools_.begin();it!=fishSchools_.end();) {
        int x=int(it->first&65535),y=int(it->first>>16);
        if(std::abs(x-cx)>8 || std::abs(y-cy)>8 || !tileLoaded(x,y))it=fishSchools_.erase(it);else ++it;
    }
    unsigned count=0;
    // Near-first rings avoid spending the fixed budget on the edge of the view.
    for(int r=0;r<=8 && count<ambientFishLimit;++r)
    for(int dy=-r;dy<=r && count<ambientFishLimit;++dy)
    for(int dx=-r;dx<=r && count<ambientFishLimit;++dx) {
        if(std::max(std::abs(dx),std::abs(dy))!=r)continue;
        int x=cx+dx,y=cy+dy;
        if(!tileLoaded(x,y))continue;
        const uint32_t seed=fishSeed(x,y);
        if(seed%4)continue;
        const glm::dvec3 center(x*4+2,waterMetres()-.7,-y*4-2);
        if(glm::length(center-camera.position)>ambientFishDistance)continue;
        auto& chunk=chunks_.at(key(x/32,y/32));
        unsigned i=(y%32)*32+x%32;
        uint8_t habitat=(chunk.habitat[i/4]>>((i%4)*2))&3;
        if(!habitat)continue;
        auto& school=fishSchools_[key(x,y)];
        if(school.revision!=chunk.revision) {
            school.revision=chunk.revision;school.draws.clear();
            if(!corners_.contains(x,y)||!corners_.contains(x+1,y)||!corners_.contains(x,y+1)||!corners_.contains(x+1,y+1))continue;
            if(!fishWaterSafe(waterMetres(),heightToMetres(corners_.at(x,y).height),heightToMetres(corners_.at(x+1,y).height),
                heightToMetres(corners_.at(x,y+1).height),heightToMetres(corners_.at(x+1,y+1).height)))continue;
            for(unsigned j=0;j<3;++j){
                uint8_t type=ambientFishSpecies(habitat,seed%100);
                auto& mesh=fishMeshes_[type-160];if(!mesh)mesh=primitiveItemMesh(type);
                Draw d;d.mesh=mesh;d.position=center;d.flags=AmbientFish|NoShadowCast;
                d.color={1,1,1,float(seed%10000)*.001f+j*2.0943951f};d.lodRange={0,ambientFishDistance};
                school.draws.push_back(d);
            }
        }
        for(const auto& d:school.draws)if(count<ambientFishLimit){scene.draws.push_back(d);++count;}
    }
}

} // namespace yonder

namespace yonder {
wildlife::Group WorldView::wildlifeGroup(int x, int y, bool bird) const {
    const int side = bird ? wildlife::birdCellTiles : wildlife::insectCellTiles;
    const int x0 = x * side, y0 = y * side, x1 = x0 + side, y1 = y0 + side;
    wildlife::Habitat habitat;
    auto empty = [&] { return wildlife::generate(x, y, bird, {}); };
    for (const auto &[id, item] : items_) {
        const auto &d = item.def;
        if (!d.mineCell && d.tileX >= x0 && d.tileX < x1 && d.tileY >= y0 && d.tileY < y1 &&
            (bird ? (uint16_t(d.type) == 219 || uint16_t(d.type) == 220) : uint16_t(d.type) == 221)) habitat.garden = true;
    }
    if (!habitat.garden && empty().seed % 3 != 0) return empty();
    if (x0 < 0 || y0 < 0 || x1 > width_ || y1 > height_) return empty();
    const int margin = wildlife::clearanceTiles;
    const int cx0 = std::max(0, x0 - margin) / chunkSize_, cy0 = std::max(0, y0 - margin) / chunkSize_;
    const int cx1 = std::min(int(width_) - 1, x1 + margin) / chunkSize_;
    const int cy1 = std::min(int(height_) - 1, y1 + margin) / chunkSize_;
    // Dependencies are chosen from world coordinates, never the camera or the
    // set of chunks that happened to arrive first. Neighbour objects may extend
    // into the flight envelope. Empty/incomplete pages are not empty habitat.
    for (int cy = cy0; cy <= cy1; ++cy) for (int cx = cx0; cx <= cx1; ++cx) {
        auto chunk = chunks_.find(key(cx, cy));
        if (chunk == chunks_.end() || !chunk->second.objectsComplete) return empty();
    }
    double low = std::numeric_limits<double>::max(), high = -low;
    unsigned grass = 0;
    for (int ty = y0; ty <= y1; ++ty) for (int tx = x0; tx <= x1; ++tx) {
        if (!corners_.contains(tx, ty)) return empty();
        const auto corner = corners_.at(tx, ty);
        const double h = heightToMetres(corner.height);
        low = std::min(low, h); high = std::max(high, h);
        grass += corner.material == Material::Grass && h > waterMetres();
        if ((corner.material == Material::Clay || corner.material == Material::Peat) && h > waterMetres()) habitat.wet = true;
    }
    for (int ty = std::max(0, y0 - 1); ty < std::min(int(height_), y1 + 1); ++ty)
        for (int tx = std::max(0, x0 - 1); tx < std::min(int(width_), x1 + 1); ++tx) {
            const auto &chunk = chunks_.at(key(tx / chunkSize_, ty / chunkSize_));
            const unsigned i = (ty % 32) * 32 + tx % 32;
            const uint8_t waterHabitat = (chunk.habitat[i / 4] >> ((i % 4) * 2)) & 3;
            if (waterHabitat && terrainY(tx + .5f, ty + .5f) < waterMetres() - .1f) habitat.water = true;
        }
    habitat.grass = grass >= unsigned((side + 1) * (side + 1) / 2);
    habitat.wet |= habitat.water && high > waterMetres();
    habitat.suitable = bird ? habitat.grass || habitat.water : low > waterMetres() && high - low <= .6;
    if (!habitat.suitable) return empty();
    habitat.height = std::max(high, double(waterMetres()));
    // This rectangle encloses every member's full trajectory, body, bank and
    // wing stroke. Terrain corner maxima conservatively bound the whole cell.
    const double radius = bird ? 12.0 : 2.2;
    const glm::dvec2 center{(x0 + side * .5) * 4, -(y0 + side * .5) * 4};
    bool obstructed = false;
    auto obstacle = [&](const Draw &draw) {
        if (!draw.mesh) return;
        const auto lo = draw.mesh->minimum, hi = draw.mesh->maximum;
        glm::dvec3 minimum(std::numeric_limits<double>::max()), maximum(-std::numeric_limits<double>::max());
        for (int i = 0; i < 8; ++i) {
            glm::vec3 v{i & 1 ? hi.x : lo.x, i & 2 ? hi.y : lo.y, i & 4 ? hi.z : lo.z};
            const auto p = draw.position + glm::dvec3(draw.rotation * (v * draw.scale));
            minimum = glm::min(minimum, p); maximum = glm::max(maximum, p);
        }
        // Include procedural tree wind and small mesh deformations.
        minimum -= .5; maximum += .5;
        if (maximum.x < center.x - radius || minimum.x > center.x + radius ||
            maximum.z < center.y - radius || minimum.z > center.y + radius) return;
        if (bird) habitat.height = std::max(habitat.height, maximum.y);
        else obstructed = true; // Also prevents butterflies below roofs/inside houses.
    };
    for (int cy = cy0; cy <= cy1; ++cy) for (int cx = cx0; cx <= cx1; ++cx) {
        auto index = vegetationTrees_.find(key(cx, cy));
        if (index == vegetationTrees_.end()) continue;
        for (const auto id : index->second) {
            const auto &tree = trees_.at(id);
            const bool stump = tree.stage == 4;
            Draw draw;
            draw.mesh = stump ? (tree.type>0 && tree.type<=3?asset("stump_"+std::to_string(tree.type)):stump_) : tree.type>0 && tree.type<=3 ? asset("biome_tree_"+std::to_string(tree.type)) : asset("pine_lod0");
            if (!draw.mesh || draw.mesh == fallback_) { obstructed = true; continue; }
            const float scale = std::max(.15f, tree.scale / 128.f);
            draw.scale = glm::vec3(scale);
            draw.rotation = yaw(tree.yaw * 6.28318531f / 256);
            draw.position = position(tree.tileX + tree.ox, tree.tileY + tree.oy,
                                     terrainY(tree.tileX + tree.ox, tree.tileY + tree.oy) - draw.mesh->minimum.y * scale);
            obstacle(draw);
        }
    }
    for (const auto &[id, item] : items_) {
        const auto &d = item.def;
        if ((id >> 56) == 5 || d.mineCell) continue;
        const int cx = d.tileX / chunkSize_, cy = d.tileY / chunkSize_;
        if (cx < cx0 || cx > cx1 || cy < cy0 || cy > cy1) continue;
        for (const auto &draw : itemDraws(item)) {
            // Garden plants and small attractors admit flight above their canopy.
            const bool garden = (uint16_t(d.type) >= 198 && uint16_t(d.type) <= 222) || uint16_t(d.type) == 240 || uint16_t(d.type) == 135;
            if (garden && !bird && draw.mesh) {
                const auto delta = glm::dvec2(draw.position.x, draw.position.z) - center;
                if (glm::length(delta) <= radius + 4)
                    habitat.height = std::max(habitat.height, draw.position.y + draw.mesh->maximum.y * draw.scale.y);
            } else obstacle(draw);
        }
    }
    for (const auto &[id, wall] : walls_) {
        Draw draw;
        draw.mesh = asset("wooden-fence");
        const float wx = wall.x + (wall.kind == EdgeKind::Horizontal ? .5f : 0);
        const float wy = wall.y + (wall.kind == EdgeKind::Vertical ? .5f : 0);
        draw.position = position(wx, wy, terrainY(wx, wy));
        draw.rotation = yaw(wall.kind == EdgeKind::Vertical ? 1.570796327f : 0);
        draw.scale.x = 4 / std::max(.01f, draw.mesh->maximum.x - draw.mesh->minimum.x);
        obstacle(draw);
    }
    if (obstructed) return empty();
    return wildlife::generate(x, y, bird, habitat);
}
void WorldView::extractWildlife(Scene &scene, const Camera &camera) {
    const bool birds = ambientBirdsEnabled && !std::getenv("YONDER_NO_AMBIENT_BIRDS");
    const bool insects = ambientInsectsEnabled && !std::getenv("YONDER_NO_AMBIENT_INSECTS");
    if ((!birds && !insects) || !wildlifeClockReady_ || !assetsReady() ||
        undergroundAt(float(camera.position.x / 4), float(-camera.position.z / 4), float(camera.position.y))) {
        invalidateWildlife();
        return;
    }
    auto inRange = [&](const wildlife::Group &g) {
        const double distance = g.bird ? wildlife::birdDistance : wildlife::insectDistance;
        // Horizontal anchor distance: altitude and individual orbit phase cannot
        // change the canonical candidate set or its proven allocation bound.
        return glm::length(glm::dvec2(g.anchor.x - camera.position.x, g.anchor.z - camera.position.z)) < distance;
    };
    for (auto it = wildlifeGroups_.begin(); it != wildlifeGroups_.end();) {
        if (!(it->second.bird ? birds : insects) || !inRange(it->second)) it = wildlifeGroups_.erase(it);
        else ++it;
    }
    const double time = wildlife::worldSeconds(climate_.calendarDay, climate_.timeOfDayMs, climate_.dayLengthMs, wildlifeAge_);
    for (bool bird : {true, false}) {
        if (!(bird ? birds : insects)) continue;
        const double side = (bird ? wildlife::birdCellTiles : wildlife::insectCellTiles) * 4;
        const double range = bird ? wildlife::birdDistance : wildlife::insectDistance;
        const int minX = std::max(0, int(std::floor((camera.position.x - range) / side)));
        const int minY = std::max(0, int(std::floor((-camera.position.z - range) / side)));
        const int maxX = std::min(int(width_ * 4 / side) - 1, int(std::floor((camera.position.x + range) / side)));
        const int maxY = std::min(int(height_ * 4 / side) - 1, int(std::floor((-camera.position.z + range) / side)));
        // At most 8x8 cells in the bounding square; no near-first truncation.
        for (int y = minY; y <= maxY; ++y) for (int x = minX; x <= maxX; ++x) {
            const uint64_t k = wildlife::groupKey(x, y, bird);
            auto it = wildlifeGroups_.find(k);
            if (it == wildlifeGroups_.end()) {
                auto candidate = wildlife::generate(x, y, bird, {});
                if (!inRange(candidate)) continue;
                it = wildlifeGroups_.emplace(k, wildlifeGroup(x, y, bird)).first;
            }
            const auto &group = it->second;
            const float distance = float(glm::length(glm::dvec2(group.anchor.x - camera.position.x, group.anchor.z - camera.position.z)));
            const float fade = 1 - glm::smoothstep(float(range * .75), float(range), distance);
            for (unsigned member = 0; member < group.count; ++member) {
                const auto pose = wildlife::sample(group, member, time);
                auto &mesh = wildlifeMeshes_[unsigned(group.species)];
                if (!mesh) mesh = wildlife::mesh(group.species);
                Draw draw;
                draw.mesh = mesh; draw.position = pose.position; draw.rotation = pose.rotation;
                draw.flags = AmbientWildlife | NoShadowCast;
                draw.ambientKey = pose.key;
                draw.color = {pose.wingAngle, fade, 0, 1};
                // Anchor fading owns distance selection. A second distance test
                // at the animated body would cut orbiting members off early.
                scene.draws.push_back(std::move(draw));
            }
        }
    }
}
} // namespace yonder

namespace yonder {
std::vector<WorldView::CrawlHost> WorldView::crawlerHosts(int x, int y) const {
    std::vector<CrawlHost> hosts;
    auto chunk = chunks_.find(key(x*2/chunkSize_,y*2/chunkSize_));
    if (chunk == chunks_.end() || !chunk->second.objectsComplete) return hosts;
    const auto &c = chunk->second;
    if (!c.page || c.page->revision != c.revision) return hosts;
    auto plant = c.crawlerPlants.find(key(x,y));
    if (plant != c.crawlerPlants.end()) {
        for (const auto &chosen : plant->second) {
            const auto &draw = chosen.draw;
            hosts.push_back({draw, wildlife::crawlerTag | wildlife::plantCrawlerTag | (draw.ambientKey << 2),
                             chosen.rank, true});
        }
    }
    // One canonical tree per 8 m cell: camera angle, traversal order and the
    // number of nearby trees do not change the chosen host or its bugs.
    const WorldTree *chosen = nullptr;
    uint32_t rank = UINT32_MAX;
    for (int ty=y*2;ty<y*2+2;++ty) for(int tx=x*2;tx<x*2+2;++tx) {
        auto at=treeAt_.find(key(tx,ty)); if(at==treeAt_.end())continue;
        const auto &tree=trees_.at(at->second);
        if(tree.stage==4)continue;
        const auto candidate=wildlife::seed(int(uint32_t(tree.id)),int(tree.id>>32),0x437c3e81u);
        if(!chosen || candidate<rank || (candidate==rank && tree.id<chosen->id)){chosen=&tree;rank=candidate;}
    }
    if(chosen) {
        const auto &t=*chosen;
        auto bark=t.type>0 && t.type<=3?asset("biome_tree_"+std::to_string(t.type)):asset("pine_bark");
        auto pine=t.type>0 && t.type<=3?bark:asset("pine_lod0");
        if(bark && bark!=fallback_ && !bark->crawlPaths.empty()) {
            Draw host;host.mesh=bark;
            const float scale=std::max(.15f,t.scale/128.f);
            host.position=position(t.tileX+t.ox,t.tileY+t.oy,terrainY(t.tileX+t.ox,t.tileY+t.oy)-pine->minimum.y*scale);
            host.rotation=yaw(t.yaw*6.28318531f/256);host.scale=glm::vec3(scale);
            hosts.push_back({host,wildlife::crawlerTag | ((t.id & 0x00ffffffffffffffull)<<2),rank,false});
        }
    }
    return hosts;
}
void WorldView::extractCrawlers(Scene &scene, const Camera &camera) {
    if (!ambientInsectsEnabled || std::getenv("YONDER_NO_AMBIENT_INSECTS") || std::getenv("YONDER_NO_CRAWLING_INSECTS") ||
        !wildlifeClockReady_ || !assetsReady() || undergroundAt(float(camera.position.x/4),float(-camera.position.z/4),float(camera.position.y))) {
        crawlerCells_.clear();return;
    }
    const int cx=int(std::floor(camera.position.x/8)),cy=int(std::floor(-camera.position.z/8));
    for(auto it=crawlerCells_.begin();it!=crawlerCells_.end();) {
        if(std::abs(int(it->first>>16)-cx)>1 || std::abs(int(it->first&65535)-cy)>1)it=crawlerCells_.erase(it);else ++it;
    }
    const double time=wildlife::worldSeconds(climate_.calendarDay,climate_.timeOfDayMs,climate_.dayLengthMs,wildlifeAge_);
    // Nine cells, at most two plants (2 bugs each) and one tree (3 bugs):
    // <=63 instances, below the fixed 64-crawler budget, without priority cuts.
    for(int y=std::max(0,cy-1);y<=std::min(int(height_)/2-1,cy+1);++y)
        for(int x=std::max(0,cx-1);x<=std::min(int(width_)/2-1,cx+1);++x) {
            auto [it,inserted]=crawlerCells_.try_emplace(key(x,y));
            if(inserted)it->second=crawlerHosts(x,y);
            for(const auto &host:it->second) {
                const float distance=float(glm::length(glm::dvec2(host.draw.position.x-camera.position.x,host.draw.position.z-camera.position.z)));
                if(distance>=wildlife::crawlerDistance)continue;
                const float fade=1-glm::smoothstep(6.f,wildlife::crawlerDistance,distance);
                auto hostRotation=host.draw.rotation;
                if (host.plant)
                    for (const auto& kick : decorationKicks_)
                        if (!kick.target.stone && kick.draw.ambientKey==host.draw.ambientKey) {
                            hostRotation=decorationDraw(kick).rotation;
                            break;
                        }
                const auto &paths=host.draw.mesh->crawlPaths;
                for(unsigned member=0;member<(host.plant?2u:3u);++member) {
                    const auto seed=wildlife::seed(int(host.seed),member,0x2573a319u);
                    const auto &path=paths[(host.seed + (host.plant ? member : member*paths.size()/3))%paths.size()];
                    const auto pose=wildlife::sampleCrawl(path,seed,host.plant,time);
                    const auto species = host.plant ? (member ? wildlife::Species::Ant : wildlife::Species::Ladybird)
                                                    : (member == 2 ? wildlife::Species::Ant : wildlife::Species::Beetle);
                    auto &mesh=wildlifeMeshes_[unsigned(species)];if(!mesh)mesh=wildlife::mesh(species);
                    Draw draw;draw.mesh=mesh;draw.position=host.draw.position;draw.rotation=hostRotation;draw.scale=host.draw.scale;
                    draw.bones.push_back(pose.transform);
                    draw.flags=AmbientWildlife|NoShadowCast;draw.ambientKey=host.key|member;
                    draw.color={pose.gait,fade,host.plant?1.f:2.f,1};
                    scene.draws.push_back(std::move(draw));
                }
            }
        }
}
} // namespace yonder

namespace yonder {
void WorldView::vesselState(const VesselState& v) {
    for(auto it=vesselPassengerShips_.begin();it!=vesselPassengerShips_.end();) {
        if(it->second==v.id) it=vesselPassengerShips_.erase(it);else ++it;
    }
    for(const auto& a:v.passengers) vesselPassengerShips_[a.id]=v.id;
    auto found=vessels_.find(v.id);
    if(found==vessels_.end()) vessels_[v.id]={v,v,v,0};
    else {
        auto& t=found->second;
        t.previous=t.rendered;t.current=v;t.age=0;
        bool predicting=false;
        for(const auto& a:v.passengers) if(a.id==t.predictedPassenger && a.id!=v.helm) {
            t.deckMovement.acknowledge(++t.deckSequence,a.x,a.y,vesselClock_);predicting=true;
        }
        if(!predicting)t.predictedPassenger=0;
    }
}
std::optional<glm::vec3> WorldView::vesselPassengerPose(EntityId id) const {
    auto found=vesselPassengerPoses_.find(id);
    if(found==vesselPassengerPoses_.end()) return std::nullopt;
    return found->second;
}
float WorldView::vesselBaseHeight(EntityId id) const {
    auto it=items_.find(id);
    return it==items_.end()?waterMetres():it->second.def.floorZ;
}
glm::quat WorldView::vesselRock(EntityId id) const {
    const auto item=items_.find(id);
    if(item==items_.end())return glm::quat(1,0,0,0);
    const auto& d=item->second.def;
    const auto m=vesselMotion(uint16_t(d.type),id,vesselClock_,
        d.floorZ<=waterMetres()+.01f && inWater(d.tileX+d.ox,d.tileY+d.oy));
    const auto ship=vessels_.find(id);
    const float heading=ship!=vessels_.end()?ship->second.rendered.yaw:
        item->second.parts.empty()?0:item->second.parts.front().yaw;
    const auto turn=yaw(heading);
    return turn*glm::angleAxis(m.pitch,glm::vec3(1,0,0))*
        glm::angleAxis(m.roll,glm::vec3(0,0,1))*glm::inverse(turn);
}
float WorldView::vesselHeave(EntityId id) const {
    const auto item=items_.find(id);
    if(item==items_.end())return 0;
    const auto& d=item->second.def;
    return vesselMotion(uint16_t(d.type),id,vesselClock_,
        d.floorZ<=waterMetres()+.01f && inWater(d.tileX+d.ox,d.tileY+d.oy)).heave;
}
void WorldView::tickVessels(float dt) {
    vesselClock_+=std::max(0.f,dt);
    vesselPassengerPoses_.clear();
    for(auto& [id,t]:vessels_) {
        t.age+=std::max(0.f,dt);
        const float f=std::min(1.f,t.age/.1f);
        auto v=t.current;
        if(v.speed>0) if(auto hull=items_.find(id);hull!=items_.end()) hull->second.def.floorZ=waterMetres();
        v.x=glm::mix(t.previous.x,v.x,f);v.y=glm::mix(t.previous.y,v.y,f);
        v.yaw=t.previous.yaw+std::remainder(v.yaw-t.previous.yaw,6.28318531f)*f;
        // Extrapolation is bounded to 150 ms when a motion packet is delayed.
        const float extra=std::clamp(t.age-.1f,0.f,.15f);
        v.x+=std::sin(v.yaw)*v.speed*extra;v.y+=std::cos(v.yaw)*v.speed*extra;
        if(v.helm==vesselInputPlayer_ && vesselInputPlayer_) {
            const auto predicted=predictVessel(t.current,t.age,vesselForward_,vesselSteer_,vesselCanRow_,vesselBaseHeight(id)>waterMetres()+.01f);
            const float settle=std::min(1.f,t.age/.05f);
            v.x=glm::mix(t.previous.x,predicted.x,settle);v.y=glm::mix(t.previous.y,predicted.y,settle);
            v.yaw=t.previous.yaw+std::remainder(predicted.yaw-t.previous.yaw,6.28318531f)*settle;
            v.speed=predicted.speed;v.throttle=predicted.throttle;
        }
        t.rendered.yaw=v.yaw;
        for(auto& a:v.passengers) {
            auto old=std::find_if(t.previous.passengers.begin(),t.previous.passengers.end(),[&](const auto& p){return p.id==a.id;});
            const float oldX=old==t.previous.passengers.end()?a.x:old->x;
            const float oldY=old==t.previous.passengers.end()?a.y:old->y;
            if(a.id==vesselInputPlayer_ && a.id!=v.helm && v.type>=189) {
                if(t.predictedPassenger!=a.id) {
                    t.deckMovement.reset(a.x,a.y,vesselClock_);
                    t.predictedPassenger=a.id;
                }
                t.deckMovement.input(vesselClock_,vesselInputYaw_-v.yaw,vesselForward_,vesselSteer_,vesselWalkSpeed_);
                const auto predicted=t.deckMovement.sample(vesselClock_,dt,[&](MovePosition from,MovePosition to){
                    return walkVesselDeck(v.type,from,to);
                });
                a.x=predicted.x;a.y=predicted.y;
            } else {
                a.x=glm::mix(oldX,a.x,f);a.y=glm::mix(oldY,a.y,f);
            }
            // One deck surface and one hull transform drive camera and actors.
            if(const auto z=vesselDeckHeight(v.type,a.x,a.y)) a.z=*z;
            const auto offset=vesselRock(id)*yaw(v.yaw)*glm::vec3(a.x,a.z,-a.y);
            glm::vec3 p{(v.x+offset.x)/4.f,(v.y-offset.z)/4.f,
                vesselBaseHeight(id)+vesselHeave(id)+offset.y};
            vesselPassengerPoses_[a.id]=p;
            auto player=players_.find(a.id);
            if(player!=players_.end()) {
                auto& actor=player->second;
                const auto last=std::find_if(t.rendered.passengers.begin(),t.rendered.passengers.end(),[&](const auto& q){return q.id==a.id;});
                const float deckTravel=last==t.rendered.passengers.end()?0:std::hypot(a.x-last->x,a.y-last->y);
                if(deckTravel>8.f)actor.locomotion.reset(a.id);
                const auto rest=restState(a.id);
                const bool walking=(!rest || !rest->mode) && deckTravel<=8.f;
                if(walking)actor.locomotion.travel(deckTravel);
                actor.motion=walking && deckTravel>.01f*dt ? .1f:0.f;
                actor.def.x=p.x;actor.def.y=p.y;actor.def.z=p.z;actor.visual={p,actor.visual.w};
            }
        }
        t.rendered=v;
        auto found=items_.find(id);if(found==items_.end()) continue;
        auto& item=found->second;
        item.def.tileX=uint16_t(v.x/4);item.def.tileY=uint16_t(v.y/4);
        item.def.ox=v.x/4-item.def.tileX;item.def.oy=v.y/4-item.def.tileY;
        item.def.damage=v.damage;
        auto transformPart=[&](auto& part) {
            const float delta=v.yaw-part.yaw,x=part.x,y=part.z;
            part.x=x*std::cos(delta)+y*std::sin(delta);part.z=-x*std::sin(delta)+y*std::cos(delta);part.yaw=v.yaw;
        };
        for(auto& part:item.parts) transformPart(part);
        for(auto& part:item.def.renderParts) transformPart(part);
    }
}
}
