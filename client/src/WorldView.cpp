#include "WorldView.h"
#include "Paths.h"
#include "ItemMeshes.h"
#include "ImportedModels.h"
#include "ExpansionVisuals.h"
#include "TerrainFooting.h"
#include "TerrainInspection.h"
#include "TerrainQuadtree.h"
#include "MiningGeometry.h"
#include "ConstructionGeometry.h"
#include "WoodcuttingGeometry.h"
#include "LightSources.h"
#include <algorithm>
#include <cmath>
#include <sstream>
#include <iostream>
#include <chrono>
#include <cstring>
#include <cstdlib>
#include <limits>
namespace yonder {
using namespace graphics;
namespace {
glm::dvec3 position(float x, float y, float z) { return {double(x) * 4, z, -double(y) * 4}; }
glm::quat yaw(float angle) { return glm::angleAxis(-angle, glm::vec3(0, 1, 0)); }
glm::vec4 materialColor(Material m) {
    switch (m) {
    case Material::Grass:
        return {.48, .65, .32, 1};
    case Material::Dirt:
        return {.55, .4, .26, 1};
    case Material::Sand:
        return {.83, .77, .53, 1};
    case Material::Peat:
        return {.3, .23, .17, 1};
    case Material::Rock:
        return {.52, .52, .5, 1};
    case Material::Clay:
        return {.62, .43, .32, 1};
    }
    return {1, 1, 1, 1};
}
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
// Three small shared meshes: curved grass blades, fern fronds and broad leaves.
std::shared_ptr<Mesh> groundcoverMesh(int kind) {
    auto mesh = std::make_shared<Mesh>();
    if (kind >= 3) {
        for (int plant = 0; plant < 3; ++plant) {
            float angle = plant * 2.4f;
            glm::vec3 root{std::cos(angle) * .24f, 0, std::sin(angle) * .24f};
            float height = kind == 3 ? .12f + plant * .055f : .38f + plant * .08f;
            glm::vec3 top = root + glm::vec3(.035f * plant, height, 0);
            float stalk = kind == 3 ? .025f : .008f;
            for (int side = 0; side < 6; ++side) {
                float a = side * 6.283185f / 6, b = (side + 1) * 6.283185f / 6;
                glm::vec3 ra{std::cos(a) * stalk, 0, std::sin(a) * stalk};
                glm::vec3 rb{std::cos(b) * stalk, 0, std::sin(b) * stalk};
                quad(*mesh, root + ra, root + rb, top + rb, top + ra,
                     kind == 3 ? glm::vec4(.63, .48, .28, 1) : glm::vec4(.12, .26, .045, 1));
            }
            if (kind == 3) {
                float radius = .10f + plant * .035f;
                glm::vec4 capColor = plant == 0   ? glm::vec4(.85, .12, .055, 1)
                                     : plant == 1 ? glm::vec4(.85, .43, .045, 1)
                                                  : glm::vec4(.30, .12, .055, 1);
                for (int side = 0; side < 16; ++side) {
                    float a = side * 6.283185f / 16, b = (side + 1) * 6.283185f / 16;
                    glm::vec3 ra{std::cos(a), 0, std::sin(a)}, rb{std::cos(b), 0, std::sin(b)};
                    glm::vec3 peak = top + glm::vec3(0, radius * .55f, 0);
                    glm::vec3 middle = top + glm::vec3(0, radius * .40f, 0);
                    quad(*mesh, peak, middle + rb * radius * .65f, middle + ra * radius * .65f, peak, capColor);
                    quad(*mesh, middle + ra * radius * .65f, middle + rb * radius * .65f, top + rb * radius,
                         top + ra * radius, capColor * glm::vec4(.8, .8, .8, 1));
                    quad(*mesh, top, top + ra * radius, top + rb * radius, top, {.50, .36, .19, 1});
                }
            } else {
                glm::vec4 petal = plant == 0   ? glm::vec4(.80, .045, .27, 1)
                                  : plant == 1 ? glm::vec4(.65, .14, .72, 1)
                                               : glm::vec4(.95, .56, .035, 1);
                for (int side = 0; side < 6; ++side) {
                    float a = side * 6.283185f / 6;
                    glm::vec3 out{std::cos(a), 0, std::sin(a)}, across{-out.z, 0, out.x};
                    quad(*mesh, top, top + out * .065f - across * .038f + glm::vec3(0, .025, 0),
                         top + out * .125f + glm::vec3(0, .065, 0),
                         top + out * .065f + across * .038f + glm::vec3(0, .025, 0), petal);
                    glm::vec3 leaf = glm::mix(root, top, .35f + .08f * (side % 3));
                    quad(*mesh, leaf, leaf + out * .085f - across * .025f, leaf + out * .18f + glm::vec3(0, .055, 0),
                         leaf + out * .085f + across * .025f, {.15, .30, .055, 1});
                }
                float seed = .028f;
                quad(*mesh, top + glm::vec3(-seed, .008, -seed), top + glm::vec3(seed, .008, -seed),
                     top + glm::vec3(seed, .008, seed), top + glm::vec3(-seed, .008, seed), {.85, .60, .06, 1});
            }
        }
        mesh->bounds();
        mesh->minimum -= glm::vec3(.08f, 0, .08f);
        mesh->maximum += glm::vec3(.08f, 0, .08f);
        return mesh;
    }
    const int leaves = kind == 0 ? 19 : kind == 1 ? 7 : 6;
    for (int leaf = 0; leaf < leaves; ++leaf) {
        float angle = leaf * 2.399963f;
        glm::vec3 outward{std::cos(angle), 0, std::sin(angle)}, side{-outward.z, 0, outward.x};
        float height = kind == 0 ? .32f + .035f * (leaf % 6) : kind == 1 ? .65f : .42f;
        float reach = kind == 0 ? .15f : .55f;
        glm::vec3 base = kind == 0 ? outward * (.10f + .055f * (leaf % 7)) : glm::vec3(0);
        auto center = [&](float t) {
            return base + outward * (reach * t * t) + glm::vec3(0, height * std::sin(t * 1.8f), 0);
        };
        for (int segment = 0; segment < 5; ++segment) {
            float a = segment / 5.f, b = (segment + 1) / 5.f;
            float width = kind == 0 ? .022f : kind == 1 ? .016f : .12f;
            auto wa = side * width * std::sin((a * .9f + .1f) * 3.14159f);
            auto wb = side * width * std::sin((b * .9f + .1f) * 3.14159f);
            glm::vec4 color = glm::mix(glm::vec4(.10, .22, .035, 1), glm::vec4(.36, .51, .13, 1), b);
            auto first = mesh->vertices.size();
            quad(*mesh, center(a) - wa, center(a) + wa, center(b) + wb, center(b) - wb, color);
            for (size_t i = first; i < mesh->vertices.size(); ++i) {
                auto &vertex = mesh->vertices[i];
                float t = vertex.uv.y > .5f ? b : a;
                vertex.uv.y = t;
                auto tangent = outward * (2 * reach * t) + glm::vec3(0, height * 1.8f * std::cos(t * 1.8f), 0);
                vertex.normal = glm::normalize(glm::cross(side, tangent) + side * (vertex.uv.x - .5f) * .16f);
            }
            if (kind == 1 && segment > 0) {
                for (float sign : {-1.f, 1.f}) {
                    auto root = center(a), tip = root + side * sign * (.19f * (1 - a)) + outward * .08f;
                    quad(*mesh, root, tip - outward * .025f, tip + outward * .025f, center(b), color);
                }
            }
        }
    }
    mesh->bounds();
    // Include the shader's wind displacement in the culling bounds.
    mesh->minimum -= glm::vec3(.08f, 0, .08f);
    mesh->maximum += glm::vec3(.08f, 0, .08f);
    return mesh;
}
int groundSurface(uint8_t type) {
    switch (type) {
    case 90:
    case 91:
        return 0;
    case 92:
        return 1;
    case 93:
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
        return 3;
    default:
        return -1;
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
    stump_.reset();
    for (int kind = 0; kind < 5; ++kind)
        groundcover_[kind] = groundcoverMesh(kind);
    skyMesh_ = boxMesh({1, 1, 1});
    for (auto &vertex : skyMesh_->vertices)
        vertex.position.y -= .5f;
    skyMesh_->bounds();
    rainMesh_ = std::make_shared<Mesh>();
    uint32_t seed = 0x47e51u;
    auto random = [&] {
        seed = seed * 1664525u + 1013904223u;
        return float(seed >> 8) / 16777216.f;
    };
    for (int i = 0; i < 1024; ++i) {
        glm::vec3 sample{random(), random(), random()};
        uint32_t base = uint32_t(rainMesh_->vertices.size());
        for (int j = 0; j < 4; ++j) {
            Vertex v;
            v.position = sample;
            v.uv = {j == 1 || j == 2 ? 1.f : -1.f, j >= 2 ? 1.f : 0.f};
            rainMesh_->vertices.push_back(v);
        }
        rainMesh_->indices.insert(rainMesh_->indices.end(), {base, base + 1, base + 2, base, base + 2, base + 3});
    }
    rainMesh_->bounds();
    flameMesh_ = std::make_shared<Mesh>();
    quad(*flameMesh_, {-.5f, 0, 0}, {.5f, 0, 0}, {.5f, 1, 0}, {-.5f, 1, 0});
    flameMesh_->bounds();
    const std::string root = assetDir();
    assetFuture_ = std::async(std::launch::async, [root] {
        std::map<std::string, std::shared_ptr<Mesh>> out;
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
        load("player");
        load("player_dead");
        load("wooden-fence");
        load("crude-knife");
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
            }
        }
        for (int lod = 1; lod < 3; ++lod)
            if (out.count("pine_lod0") && out.count("pine_lod" + std::to_string(lod)))
                out.at("pine_lod" + std::to_string(lod))->material.albedo = out.at("pine_lod0")->material.albedo;
        if (out.count("pine_lod0")) {
            auto pine = out["pine_lod0"];
            if (!std::getenv("YONDER_NO_BARK_RELIEF"))
                pine->material.barkDepthMetres = .025f;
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
            // Separate canopy and bark so leaf pixels never pay for parallax loops.
            for (int part = 0; part < 2; ++part) {
                auto mesh = std::make_shared<Mesh>();
                mesh->material = pine->material;
                if (part) mesh->material.barkDepthMetres = 0;
                std::vector<uint32_t> remap(pine->vertices.size(), UINT32_MAX);
                for (size_t triangle = 0; triangle < pine->indices.size(); triangle += 3) {
                    float u = 0;
                    for (int corner = 0; corner < 3; ++corner)
                        u += pine->vertices[pine->indices[triangle + corner]].uv.x;
                    if (int(u / 3 >= .5f) != part) continue;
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
                out[part ? "pine_leaves" : "pine_bark"] = std::move(mesh);
            }
        }
        for (uint32_t type = 0; type < kItemTypeCount; ++type)
            if (std::none_of(std::begin(kImportedModels), std::end(kImportedModels),
                             [&](const auto &model) { return model.type == type; }))
                out["primitive_" + std::to_string(type)] = primitiveItemMesh(uint8_t(type));
        return out;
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
    const char *names[]{"grass0.jpg", "dirt0.jpg", "sand0.jpg", "peat0.jpg", "rock0.jpg", "dirt1.jpg"};
    for (int i = 0; i < 6; ++i)
        try {
            terrainTextures_[i] = readTexture(root + "/" + names[i]);
        } catch (const std::exception &e) {
            std::cerr << e.what() << '\n';
        }
    auto array = std::make_shared<Texture>();
    array->width = array->height = 620;
    array->layers = 6;
    array->array = true;
    array->rgba.clear();
    for (const auto &texture : terrainTextures_) {
        if (!texture || texture->width != 620 || texture->height != 620)
            throw std::runtime_error("Terrain textures must be 620 by 620");
        array->rgba.insert(array->rgba.end(), texture->rgba.begin(), texture->rgba.end());
    }
    terrainGrid_ = std::make_shared<Mesh>();
    terrainGrid_->material.terrainArray = array;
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
}
void WorldView::shutdown() {
    if (assetFuture_.valid())
        assetFuture_.wait();
}
void WorldView::applySnapshot(const ZoneSnapshot &snap) {
    width_ = snap.width;
    height_ = snap.height;
    chunkSize_ = snap.chunkSize ? snap.chunkSize : 32;
    waterHeight_ = snap.waterHeight;
    ++revision_;
    corners_.reset(width_, height_);
    streams_.clear();
    distantPages_.reset();
    distant_ = {};
    chunks_.clear();
    trees_.clear();
    vegetation_.clear();
    vegetationTrees_.clear();
    dirtyVegetation_.clear();
    items_.clear();
    players_.clear();
    walls_.clear();
    treeAt_.clear();
    movementSections_.clear();
    animalRefresh_.clear();
    dirtyChunks_.clear();
    distantPatches_.clear();
    waterMesh_.reset();
    distantDirty_ = false;
    clearHighlight();
    for (const auto &p : snap.players)
        addPlayer(p, false);
    if (width_ && height_) {
        waterMesh_ = std::make_shared<Mesh>();
        for (int y = 0; y <= 128; ++y)
            for (int x = 0; x <= 128; ++x) {
                Vertex vertex;
                vertex.position = {float(x - 64), 0, float(y - 64)};
                waterMesh_->vertices.push_back(vertex);
            }
        for (uint32_t y = 0; y < 128; ++y)
            for (uint32_t x = 0; x < 128; ++x) {
                uint32_t a = y * 129 + x;
                waterMesh_->indices.insert(waterMesh_->indices.end(), {a, a + 129, a + 1, a + 1, a + 129, a + 130});
            }
        // Displacement fades to zero at this boundary; distant skirts share a flat edge.
        for (int side = 0; side < 4; ++side) {
            auto rotate = [side](glm::vec3 p) { for (int i = 0; i < side; ++i) p = {p.z, p.y, -p.x}; return p; };
            quad(*waterMesh_, rotate({-64, 0, -64}), rotate({64, 0, -64}),
                 rotate({12000, 0, -12000}), rotate({-12000, 0, -12000}));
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
void WorldView::applyChunk(const ChunkData &chunk) {
    uint32_t ox = uint32_t(chunk.x) * chunkSize_, oy = uint32_t(chunk.y) * chunkSize_;
    if (ox >= width_ || oy >= height_ || chunkSize_ != 32 || chunk.tileW != std::min<uint32_t>(32, width_ - ox) ||
        chunk.tileH != std::min<uint32_t>(32, height_ - oy))
        return;
    if (!corners_.apply(uint16_t(ox), uint16_t(oy), chunk.tileW, chunk.tileH, chunk.corners))
        return;
    auto &c = chunks_[key(chunk.x, chunk.y)];
    c.x = chunk.x;
    c.y = chunk.y;
    c.w = chunk.tileW;
    c.h = chunk.tileH;
    c.revision = ++revision_;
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
    if (chunks_.count(k))
        streams_.begin(k, m.revision);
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
    auto k = key(x, y);
    auto found = chunks_.find(k);
    streams_.unload(k);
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
    chunks_.erase(k);
    corners_.unload(x * chunkSize_, y * chunkSize_);
    dirtyChunks_.erase(k);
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
void WorldView::addWall(const Wall &w) { walls_[movementEdge(w.kind == EdgeKind::Vertical, w.x, w.y)] = w; }
void WorldView::removeWall(const Wall &w) { walls_.erase(movementEdge(w.kind == EdgeKind::Vertical, w.x, w.y)); }
void WorldView::indexSections(const GroundItem &item, bool add) {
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
    auto old = items_.find(value.id);
    bool fresh = old == items_.end();
    auto &item = items_[value.id];
    if (!fresh)
        indexSections(item.def, false);
    float x = value.tileX + value.ox, y = value.tileY + value.oy;
    if (fresh)
        item.visual = {x, y, 0};
    else if (std::hypot(item.visual.x - x, item.visual.y - y) > .001f)
        item.motion = .75f;
    item.def = value;
    indexSections(value, true);
    buildItem(item);
    if (value.mine.present)
        markTerrain(value.tileX, value.tileY);
}
void WorldView::removeItem(EntityId id) {
    auto i = items_.find(id);
    if (i == items_.end())
        return;
    auto old = i->second.def;
    indexSections(old, false);
    items_.erase(i);
    if (old.mine.present)
        markTerrain(old.tileX, old.tileY);
}
void WorldView::spawnTree(const WorldTree &tree) {
    auto existing = trees_.find(tree.id);
    if (existing != trees_.end()) {
        const auto &old = existing->second;
        if (old.type == tree.type && old.stage == tree.stage && old.tileX == tree.tileX && old.tileY == tree.tileY &&
            old.ox == tree.ox && old.oy == tree.oy && old.yaw == tree.yaw && old.scale == tree.scale)
            return;
    }
    removeTree(tree.id);
    const auto chunk = key(tree.tileX / chunkSize_, tree.tileY / chunkSize_);
    vegetationTrees_[chunk].insert(tree.id);
    dirtyVegetation_.insert(chunk);
    trees_[tree.id] = tree;
    treeAt_[key(tree.tileX, tree.tileY)] = tree.id;
}
void WorldView::removeTree(EntityId id) {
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
    player.visual = {p.x, p.y, p.z, p.yaw};
}
void WorldView::removePlayer(EntityId id) { players_.erase(id); }
void WorldView::movePlayer(EntityId id, float x, float y, float z, float angle) {
    auto found = players_.find(id);
    if (found == players_.end())
        return;
    auto &p = found->second;
    if (std::hypot(p.def.x - x, p.def.y - y) > .001f)
        p.motion = .35f;
    p.def.x = x;
    p.def.y = y;
    p.def.z = z;
    p.def.yaw = angle;
}
void WorldView::playAttack(EntityId id) {
    auto p = players_.find(id);
    if (p != players_.end()) {
        p->second.attack = .7f;
        p->second.animation = 0;
    }
}
void WorldView::setHeldItem(ItemType t, bool present, ItemMaterial) {
    held_ = t;
    hasHeld_ = present;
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
                it->second.attack = .7f;
                it->second.animation = 0;
            }
        }
    }
}
std::string WorldView::combatTargetName(EntityId id) const {
    auto i = items_.find(id);
    if (i != items_.end())
        return itemDisplayName(i->second.def.type, i->second.def.material);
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
    u = std::clamp(gx - ix, 0.f, 1.f);
    v = std::clamp(gy - iy, 0.f, 1.f);
    auto h = [&](int xx, int yy) {
        return heightToMetres(distant_.corners[size_t(yy) * distant_.samplesX + xx].height);
    };
    return glm::mix(glm::mix(h(ix, iy), h(ix + 1, iy), u), glm::mix(h(ix, iy + 1), h(ix + 1, iy + 1), u), v);
}
float WorldView::standY(float x, float y) const {
    float h = terrainY(x, y);
    return (waterMetres() - h >= kSwimDepth ? waterMetres() : h) + .05f;
}
bool WorldView::inWater(float x, float y) const { return waterMetres() - terrainY(x, y) >= kSwimDepth; }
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
    return terrainFooting(corners_, width_, height_, x, y, waterMetres(), z, undergroundAt(x, y, z));
}
MovePosition WorldView::predictMove(MovePosition old, MovePosition next, float z) const {
    if (!width_ || !height_ || undergroundAt(old.x, old.y, z))
        return old;
    next.x = std::clamp(next.x, .05f, float(width_) - .05f);
    next.y = std::clamp(next.y, .05f, float(height_) - .05f);
    if (!tileLoaded(int(old.x), int(old.y)) || !tileLoaded(int(next.x), int(next.y)))
        return old;
    next = sweepMovement(old, next, [&](bool vertical, int x, int y) {
        auto e = movementEdge(vertical, x, y);
        return walls_.count(e) || movementSections_.count(e);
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
                page->words[terrainTileWord(x, y)] =
                    uint32_t(faceMaterial(tx, ty)) |
                    ((x < 0 || y < 0 || x >= c.w || y >= c.h || mineOpening(tx, ty)) ? 256u : 0u);
            }
        c.page = std::move(page);
        auto plants = std::make_shared<StaticPage>();
        uint32_t seed = k ^ 0x9e3779b9u;
        auto random = [&] {
            seed ^= seed << 13;
            seed ^= seed >> 17;
            seed ^= seed << 5;
            return float(seed & 65535u) / 65536.f;
        };
        for (uint32_t y = 0; y < c.h; ++y)
            for (uint32_t x = 0; x < c.w; ++x) {
                if (c.page->words[terrainTileWord(x, y)] != uint32_t(Material::Grass))
                    continue;
                for (int tuft = 0; tuft < 3; ++tuft) {
                    float px = ox + x + random(), py = oy + y + random(), h = terrainY(px, py);
                    if (h < waterMetres() + .08f)
                        continue;
                    Draw plant;
                    float species = random();
                    int kind = species < .55f ? 0 : species < .75f ? 1 : species < .88f ? 2 : species < .93f ? 3 : 4;
                    plant.mesh = groundcover_[kind];
                    plant.position = position(px, py, h - .025f);
                    plant.rotation = yaw(random() * 6.283185f);
                    plant.scale = glm::vec3(.7f + random() * .7f);
                    float palette = random();
                    plant.color = kind >= 3        ? glm::vec4(1)
                                  : palette < .18f ? glm::vec4(.62, .43, .25, 1)
                                  : palette < .45f
                                      ? glm::vec4(.40, .62, .42, 1)
                                      : glm::mix(glm::vec4(.80, .95, .60, 1), glm::vec4(1.28, 1.15, .60, 1), random());
                    plant.flags = Groundcover | TreeLod | NoShadowCast;
                    plant.lodRange = {0, 42};
                    plants->draws.push_back(std::move(plant));
                }
            }
        c.groundcover = std::move(plants);
    }
}
void WorldView::applyDistantPage(const Incoming &page) {
    if (distantPages_.apply(page.distant, page.pageOffset, page.revision) == DistantPages::Result::Ready)
        applyDistant(distantPages_.grid());
}
void WorldView::applyDistant(const DistantTerrain &d) {
    if (!d.stride || d.samplesX < 2 || d.samplesY < 2 || d.corners.size() != size_t(d.samplesX) * d.samplesY)
        return;
    distant_ = d;
    distantDirty_ = true;
}
void WorldView::rebuildDistant() {
    distantDirty_ = false;
    distantPatches_.clear();
    if (distant_.corners.empty())
        return;
    const auto leaves =
        TerrainQuadtree::select(distant_.samplesX - 1, distant_.samplesY - 1, coarseCamera_.x / distant_.stride,
                                coarseCamera_.y / distant_.stride, {});
    struct Rect {
        float x0, y0, x1, y1;
        uint32_t chunk = UINT32_MAX;
    };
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
        auto h = [&](int x, int y) {
            return heightToMetres(distant_.corners[size_t(y) * distant_.samplesX + x].height);
        };
        const float h00 = h(leaf.x, leaf.y), h10 = h(leaf.x + leaf.w, leaf.y), h01 = h(leaf.x, leaf.y + leaf.h),
                    h11 = h(leaf.x + leaf.w, leaf.y + leaf.h);
        for (const auto &r : parts) {
            auto mesh = std::make_shared<Mesh>();
            auto vertex = [&](float x, float y) {
                float u = (x - x0) / (x1 - x0), v = (y - y0) / (y1 - y0);
                return glm::vec3((x - r.x0) * 4, glm::mix(glm::mix(h00, h10, u), glm::mix(h01, h11, u), v),
                                 -(y - r.y0) * 4);
            };
            quad(*mesh, vertex(r.x0, r.y0), vertex(r.x1, r.y0), vertex(r.x1, r.y1), vertex(r.x0, r.y1),
                 materialColor(distant_.corners[size_t(leaf.y) * distant_.samplesX + leaf.x].material));
            mesh->bounds();
            distantPatches_.push_back({mesh, position(r.x0, r.y0, 0), r.chunk});
        }
    }
}
std::shared_ptr<WorldView::Mesh> WorldView::asset(const std::string &name) const {
    auto found = assets_.find(name);
    return found == assets_.end() ? fallback_ : found->second;
}
std::shared_ptr<WorldView::Mesh> WorldView::model(uint8_t type) const {
    if (type == 89)
        type = 88;
    for (const auto &d : kImportedModels)
        if (d.type == type)
            return asset(std::string("model_") + d.key);
    if (type == uint8_t(ItemType::CrudeKnife))
        return asset("crude-knife");
    if (type == uint8_t(ItemType::Corpse) || type == uint8_t(ItemType::Skeleton))
        return asset("player_dead");
    return asset("primitive_" + std::to_string(type));
}
void WorldView::buildItem(Item &item) {
    item.meshes.clear();
    item.parts.clear();
    item.surface.reset();
    const auto &d = item.def;
    const int surface = groundSurface(uint8_t(d.type));
    if (surface >= 0 && !d.mineCell) {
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
        if (part.type != 88) {
            item.parts.push_back(part);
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
        auto mesh = std::make_shared<Mesh>();
        auto quads = miningQuads(d.mine);
        const auto &definition = d;
        if (definition.mine.entrance) {
            // Shallow approach cuts use retaining posts; an overhead beam only
            // belongs where the shaft is deep enough to preserve walking headroom.
            const float bank = terrainY(definition.tileX + .5f, definition.tileY + .5f) - definition.mine.floor + .18f;
            quads.erase(std::remove_if(quads.begin(), quads.end(),
                                       [&](const auto &q) {
                                           if (!q.timber)
                                               return false;
                                           return std::all_of(q.vertices.begin(), q.vertices.end(),
                                                              [&](const auto &v) { return v.y > bank; });
                                       }),
                        quads.end());
            for (auto &q : quads)
                if (q.timber)
                    for (auto &v : q.vertices)
                        v.y = std::min(v.y, bank);
            quads.erase(std::remove_if(quads.begin(), quads.end(), [](const auto &q) { return q.face < 4; }),
                        quads.end());
            constexpr int dx[] = {0, 1, 0, -1}, dy[] = {1, 0, -1, 0};
            for (uint8_t d = 0; d < 4; ++d)
                for (int segment = 0; segment < 2; ++segment) {
                    MineVertex bottom[2], rim[2], top[2];
                    const bool connected = definition.mine.openFaces & (1 << d);
                    const bool mouth = d == ((definition.mine.dir + 2) % 4) && !connected;
                    for (int j = 0; j < 2; ++j) {
                        const float along = -2.f + 4.f * (segment + j) / 2;
                        const float x = 2.f * dx[d] + along * dy[d], z = -2.f * dy[d] + along * dx[d];
                        const float floor = mineFloor(definition.mine, x / 4, z / 4) - definition.mine.floor;
                        const float surface = terrainY(definition.tileX + .5f + x / 4, definition.tileY + .5f - z / 4) -
                                              definition.mine.floor;
                        const float low = connected ? std::min(floor + 3, surface) : floor;
                        // Exact outer terrain seam; chipped, recessed inner lip. Endpoints
                        // meet at tile corners, so adjoining wall strips cannot split.
                        const float taper = std::max(0.f, 1.f - std::pow(along / 2.f, 4.f));
                        const float chip =
                            connected && surface <= floor + 3
                                ? 0.f
                                : (.18f + .10f * std::sin(float(definition.id % 97 + d * 11 + segment + j) * 2.3f)) *
                                      taper;
                        const float high = mouth ? surface : std::max(low, surface);
                        top[j] = {x, high, z};
                        rim[j] = {x - dx[d] * chip, mouth ? high : std::max(low, high - chip * 1.4f), z + dy[d] * chip};
                        bottom[j] = {x, low, z};
                    }
                    quads.push_back({{bottom[0], rim[0], rim[1], bottom[1]}, d, false});
                    quads.push_back({{rim[0], top[0], top[1], rim[1]}, d, false});
                    // Broken stones dress the banks without obstructing the approach or
                    // connected passage. Seat them partly in the terrain.
                    if (!mouth && !connected && segment % 2 == 0) {
                        const float along = -1.65f + .5f * segment;
                        const float x = 1.96f * dx[d] + along * dy[d], z = -1.96f * dy[d] + along * dx[d];
                        const float surface = terrainY(definition.tileX + .5f + x / 4, definition.tileY + .5f - z / 4) -
                                              definition.mine.floor;
                        appendMineRock(quads, x, surface - .14f, z, .28f, .28f + .1f * (segment % 3), .29f,
                                       unsigned(definition.id % 101) + d * 17 + segment, d);
                    }
                }
        }
        for (const auto &q : quads) {
            auto p = [&](int i) {
                const auto &v = q.vertices[i];
                return glm::vec3(v.x, v.y, v.z);
            };
            quad(*mesh, p(0), p(1), p(2), p(3), q.timber ? glm::vec4(.4, .26, .12, 1) : glm::vec4(.45, .43, .4, 1));
        }
        mesh->bounds();
        item.meshes.push_back(mesh);
    }
    for (const auto &part : item.parts) {
        const bool wall = constructionWall(part.type), plan = part.type == 88 || part.type == 89;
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
            if (part.sy < 1) {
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
Draw WorldView::itemDraw(const Item &item, const RenderPart *part) const {
    const auto &d = item.def;
    uint8_t type = part ? part->type : uint8_t(d.type);
    Draw draw;
    draw.mesh = model(type);
    draw.object = d.id;
    float x = (d.id >> 56) == 5 ? item.visual.x : d.tileX + d.ox,
          y = (d.id >> 56) == 5 ? item.visual.y : d.tileY + d.oy;
    float height = d.mine.present ? d.mine.floor : d.mineCell ? d.floorZ : terrainY(x, y);
    draw.position = position(x, y, height);
    if (d.mineCell)
        draw.flags |= Underground;
    draw.rotation = yaw(part ? part->yaw : 0);
    if (part) {
        draw.position += glm::dvec3(part->x, part->y, -part->z);
        draw.scale = {part->sx, part->sy, part->sz};
        draw.color = {part->r, part->g, part->b, 1};
        if (constructionWall(type)) {
            const auto visual = expansionVisual(type);
            draw.scale.y = visual.y / std::max(.001f, draw.mesh->maximum.y - draw.mesh->minimum.y);
            draw.scale.z *= visual.z / std::max(.001f, draw.mesh->maximum.z - draw.mesh->minimum.z);
            draw.position.y -= draw.mesh->minimum.y * draw.scale.y;
        }
        if ((d.id >> 56) == 5)
            draw.rotation = yaw(part->yaw - 3.14159265f);
    } else {
        draw.position.y -= draw.mesh->minimum.y;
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
        if (uint8_t(d.type) == uint8_t(ItemType::Corpse))
            clip = "die";
        draw.bones = animate(*draw.mesh, clip, item.animation, clip != "die" && clip != "attack");
    }
    if (highlight_.id == d.id)
        draw.flags |= Highlight;
    return draw;
}
std::vector<Draw> WorldView::itemDraws(const Item &item) const {
    std::vector<Draw> out;
    const auto &d = item.def;
    if (item.surface) {
        Draw surface;
        surface.mesh = item.surface;
        surface.position = position(d.tileX, d.tileY, 0);
        surface.object = d.id;
        if (highlight_.id == d.id)
            surface.flags |= Highlight;
        out.push_back(surface);
        if (uint8_t(d.type) <= 94)
            return out;
    }
    if (d.mine.present) {
        if (!item.meshes.empty()) {
            Draw draw;
            draw.mesh = item.meshes[0];
            draw.position = position(d.tileX + .5f, d.tileY + .5f, d.mine.floor);
            draw.object = d.id;
            if (!d.mine.entrance)
                draw.flags |= Underground;
            if (highlight_.id == d.id)
                draw.flags |= Highlight;
            out.push_back(draw);
        }
        return out;
    }
    if (item.parts.empty()) {
        out.push_back(itemDraw(item, nullptr));
        return out;
    }
    for (size_t i = 0; i < item.parts.size(); ++i) {
        if (item.parts[i].sx == 0 || item.parts[i].sy == 0 || item.parts[i].sz == 0)
            continue;
        auto draw = itemDraw(item, &item.parts[i]);
        draw.objectPart = uint32_t(i);
        if (i < item.meshes.size() && item.meshes[i])
            draw.mesh = item.meshes[i];
        out.push_back(std::move(draw));
    }
    return out;
}
void WorldView::applyClimate(const Climate &climate) {
    climate_ = climate;
    climateAge_ = 0;
}
void WorldView::updateLighting(float x, float y, float z, float carried, float) {
    localLight_ = {x, y, z};
    carriedLight_ = carried;
}
void WorldView::tick(float dt) {
    clock_ += dt;
    climateAge_ += dt;
    if (assetFuture_.valid() && assetFuture_.wait_for(std::chrono::seconds(0)) == std::future_status::ready) {
        assets_ = assetFuture_.get();
        for (const auto &[chunk, trees] : vegetationTrees_)
            dirtyVegetation_.insert(chunk);
        if (assets_.count("stump"))
            stump_ = assets_["stump"];
        for (auto &[id, item] : items_)
            buildItem(item);
    }
    queueTerrain();
    if (distantDirty_)
        rebuildDistant();
    for (auto &[id, p] : players_) {
        float k = 1 - std::exp(-12 * dt);
        if (glm::length(glm::vec2(p.def.x, p.def.y) - glm::vec2(p.visual)) > 8)
            k = 1;
        p.visual.x = glm::mix(p.visual.x, p.def.x, k);
        p.visual.y = glm::mix(p.visual.y, p.def.y, k);
        p.visual.z = glm::mix(p.visual.z, p.def.z, k);
        p.visual.w += std::remainder(p.def.yaw - p.visual.w, 6.28318531f) * k;
        p.motion = std::max(0.f, p.motion - dt);
        p.attack = std::max(0.f, p.attack - dt);
        p.animation += dt;
    }
    for (auto &[id, i] : items_) {
        float k = 1 - std::exp(-8 * dt);
        i.visual.x = glm::mix(i.visual.x, i.def.tileX + i.def.ox, k);
        i.visual.y = glm::mix(i.visual.y, i.def.tileY + i.def.oy, k);
        i.motion = std::max(0.f, i.motion - dt);
        i.attack = std::max(0.f, i.attack - dt);
        i.animation += dt;
        i.def.lightSeconds = std::max(0.f, i.def.lightSeconds - dt);
    }
}
Scene WorldView::extract(const Camera &camera) {
    Scene scene;
    scene.camera = camera;
    scene.highlightedObject = highlight_.id;
    scene.time = clock_;
    const bool underground =
        undergroundAt(float(camera.position.x / 4), float(-camera.position.z / 4), float(camera.position.y));
    glm::vec2 coarsePosition{float(camera.position.x / 4), float(-camera.position.z / 4)};
    if (glm::length(coarsePosition - coarseCamera_) > 8) {
        coarseCamera_ = coarsePosition;
        distantDirty_ = !distant_.corners.empty();
    }
    float day = climate_.dayLengthMs ? float(climate_.dayLengthMs) : 21600000.f;
    float hour = std::fmod(float(climate_.timeOfDayMs) + climateAge_ * 1000, day) / day * 24;
    float altitude = std::sin((hour - 6) / 24 * 6.28318531f), light = std::clamp(altitude * 2.f, 0.f, 1.f);
    scene.sunDirection =
        glm::normalize(glm::vec3(std::cos((hour - 6) / 24 * 6.28318531f), std::max(.1f, altitude), .3f));
    scene.sunColor = glm::mix(glm::vec3(.03, .05, .1), glm::vec3(1.2, 1.08, .86), light);
    scene.ambient = glm::mix(glm::vec3(.025, .035, .055), glm::vec3(.075, .105, .13), light);
    scene.atmosphereDensity = std::getenv("YONDER_NO_ATMOSPHERE") ? 0 : .012f * light;
    scene.waterHeight = waterMetres();
    scene.waterBounds = {0, -float(height_) * 4, float(width_) * 4, 0};
    scene.sky = glm::mix(glm::vec3(.008, .016, .04), glm::vec3(.45, .64, .8), light);
    for (const auto &weather : climate_.systems) {
        float distance = glm::length(glm::vec2(float(camera.position.x) / 4 - weather.x - weather.vx * climateAge_,
                                               -float(camera.position.z) / 4 - weather.y - weather.vy * climateAge_));
        float strength = std::clamp(1 - distance / std::max(1.f, weather.radius), 0.f, 1.f) * weather.intensity / 255.f;
        if (weather.kind == WeatherKind::Fog)
            scene.fog += strength * .008f;
        if (weather.kind == WeatherKind::Rain) {
            scene.rain += strength;
            scene.fog += strength * .001f;
            scene.sky *= 1 - strength * .4f;
        }
    }
    if (underground) {
        scene.sky = {.002, .003, .005};
        scene.fog = 0;
        scene.atmosphereDensity = 0;
    }
    std::ostringstream caption;
    caption << "Day " << climate_.calendarDay << " " << int(hour) << ":" << (int(hour * 60) % 60 < 10 ? "0" : "")
            << int(hour * 60) % 60;
    climateCaption_ = caption.str();
    if (!underground) {
        Draw sky;
        sky.mesh = skyMesh_;
        sky.position = camera.position;
        sky.flags = Sky | ViewModel;
        scene.draws.push_back(sky);
        if (scene.rain > .01f) {
            Draw rain;
            rain.mesh = rainMesh_;
            rain.position = camera.position;
            rain.flags = Rain | ViewModel | Transparent;
            scene.draws.push_back(rain);
        }
    }
    auto detailResources = [&](const Chunk &c) {
        return c.page ? std::vector<Id>{terrainGrid_->id, c.page->id} : std::vector<Id>{};
    };
    for (const auto &patch : distantPatches_) {
        Draw draw;
        draw.mesh = patch.mesh;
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
            draw.terrain = c.page;
            draw.flags = Terrain;
            draw.position = position(c.x * chunkSize_, c.y * chunkSize_, 0);
            draw.residencyDependencies = detailResources(c);
            scene.draws.push_back(std::move(draw));
        }
    if (waterMesh_ &&
        !undergroundAt(float(camera.position.x) / 4, -float(camera.position.z) / 4, float(camera.position.y))) {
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
            page->draws.reserve(indexed->second.size() * 4);
            for (auto id : indexed->second) {
                const auto &t = trees_.at(id);
                const bool stump = t.stage == 4;
                const float scale = std::max(.15f, t.scale / 128.f);
                const float h = terrainY(t.tileX + t.ox, t.tileY + t.oy);
                const auto rotation = yaw(t.yaw * 6.28318531f / 256);
                for (int lod = 0; lod < (stump ? 1 : 4); ++lod) {
                    Draw draw;
                    draw.mesh = stump ? stump_ : pines[lod];
                    if (!draw.mesh || draw.mesh == fallback_)
                        continue;
                    if (!stump)
                        draw.flags |= TreeLod;
                    if (!stump && lod == 3)
                        draw.flags |= Billboard;
                    draw.position = position(t.tileX + t.ox, t.tileY + t.oy,
                                             h - (stump ? draw.mesh->minimum.y : pines[0]->minimum.y) * scale);
                    draw.rotation = rotation;
                    draw.scale = glm::vec3(scale);
                    draw.object = id;
                    const float distances[]{0, 24, 110, 220, 2200};
                    draw.lodRange = stump ? glm::vec2(0, 500) : glm::vec2(distances[lod], distances[lod + 1]);
                    if (stump && assets_.count("stump_cut")) {
                        Draw cap = draw;
                        cap.mesh = assets_.at("stump_cut");
                        cap.flags |= CutWood;
                        page->draws.push_back(std::move(cap));
                    }
                    if (!stump && lod == 0 && assets_.count("pine_bark") && assets_.count("pine_leaves")) {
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
    if (!underground)
        for (const auto &[chunk, data] : chunks_)
            if (data.groundcover && !data.groundcover->draws.empty())
                scene.staticPages.push_back(data.groundcover);
    for (const auto &[id, item] : items_) {
        auto draws = itemDraws(item);
        scene.draws.insert(scene.draws.end(), std::make_move_iterator(draws.begin()),
                           std::make_move_iterator(draws.end()));
        if (item.def.lightSeconds > 0 && bool(item.def.mineCell) == underground) {
            auto profile = lightProfile(uint8_t(item.def.type));
            auto pos =
                position(item.def.tileX + item.def.ox, item.def.tileY + item.def.oy,
                         (item.def.mineCell ? item.def.floorZ
                                            : terrainY(item.def.tileX + item.def.ox, item.def.tileY + item.def.oy)) +
                             profile.height);
            if (glm::length(pos - camera.position) < profile.radius + 10) {
                float intensity = profile.intensity * lightFlicker(clock_, id, profile.flicker) *
                                  lightFuelFade(item.def.lightSeconds);
                scene.lights.push_back(
                    {pos, glm::vec3(profile.red, profile.green, profile.blue) * intensity, profile.radius});
                Draw flame;
                flame.mesh = flameMesh_;
                flame.position = pos + glm::dvec3(0, profile.flameOffset, 0);
                flame.rotation = glm::quat_cast(glm::inverse(camera.view()));
                flame.scale = {profile.flameHeight * .65f, profile.flameHeight * lightFuelFade(item.def.lightSeconds),
                               1};
                flame.flags = Transparent | Unlit | Flame;
                scene.draws.push_back(flame);
            }
        }
    }
    for (const auto &[id, p] : players_)
        if (!p.local) {
            Draw draw;
            draw.mesh = asset("player");
            draw.position = position(p.visual.x, p.visual.y, p.visual.z - .05f);
            draw.rotation = yaw(p.visual.w - 3.14159265f);
            draw.object = id;
            draw.bones = animate(*draw.mesh,
                                 p.attack > 0                      ? "attack"
                                 : inWater(p.visual.x, p.visual.y) ? p.motion > 0 ? "swim" : "swim_idle"
                                 : p.motion > 0                    ? "walk"
                                                                   : "idle",
                                 p.animation, p.attack <= 0);
            if (highlight_.id == id)
                draw.flags |= Highlight;
            scene.draws.push_back(std::move(draw));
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
        if (highlight_.kind == WorldPick::Kind::Wall && highlight_.x == w.x && highlight_.y == w.y &&
            highlight_.edge == w.kind)
            draw.flags |= Highlight;
        scene.draws.push_back(draw);
    }
    std::sort(scene.lights.begin(), scene.lights.end(), [&](const auto &a, const auto &b) {
        return glm::length(a.position - camera.position) < glm::length(b.position - camera.position);
    });
    if (carriedLight_ > 0)
        scene.lights.insert(scene.lights.begin(), {camera.position + glm::dvec3(0, -.4, 0), {1, .65, .3}, 10});
    if (hasHeld_) {
        Draw draw;
        draw.mesh = model(uint8_t(held_));
        auto invView = glm::inverse(camera.view());
        draw.position = camera.position + glm::dvec3(invView * glm::vec4(.35f, -.35f, -.65f, 0));
        draw.rotation = glm::quat_cast(invView) * glm::angleAxis(-.5f, glm::vec3(1, 0, 0));
        draw.scale = glm::vec3(.7f);
        draw.flags = ViewModel | (underground ? Underground : 0u);
        scene.draws.push_back(draw);
    }
    if (combat_.offHand) {
        Draw draw;
        draw.mesh = model(156);
        auto inv = glm::inverse(camera.view());
        draw.position = camera.position + glm::dvec3(inv * glm::vec4(-.28f, -.2f, -.43f, 0));
        draw.rotation = glm::quat_cast(inv) * glm::angleAxis(glm::radians(80.f), glm::vec3(1, 0, 0));
        draw.scale = glm::vec3(.55f);
        draw.flags = ViewModel | (underground ? Underground : 0u);
        scene.draws.push_back(draw);
    }
    if (highlight_.kind == WorldPick::Kind::Tile || highlight_.kind == WorldPick::Kind::Edge) {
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
        draw.flags = Transparent | Unlit | Highlight | SelectionOnly;
        scene.draws.push_back(draw);
    }
    return scene;
}
WorldPick WorldView::pick(const Ray &ray, float px, float py) {
    WorldPick best;
    float distance = 32.f;
    auto hit = [&](const Draw &draw, float &t) {
        if (!draw.mesh)
            return false;
        auto inverse = glm::inverse(glm::mat4_cast(draw.rotation) * glm::scale(glm::mat4(1), draw.scale));
        Ray local;
        local.origin = glm::vec3(inverse * glm::vec4(glm::vec3(ray.origin - draw.position), 1));
        local.direction = glm::vec3(inverse * glm::vec4(ray.direction, 0));
        return graphics::intersectSkinned(*draw.mesh, draw.bones, local, .02f, distance, t);
    };
    auto close = [&](float x, float y) { return std::hypot(x - px, y - py) < 8; };
    for (const auto &[id, item] : items_) {
        const auto &d = item.def;
        if (d.renderParts.empty() && !close(d.tileX + d.ox, d.tileY + d.oy))
            continue;
        auto draws = itemDraws(item);
        for (size_t index = 0; index < draws.size(); ++index) {
            float t;
            if (!hit(draws[index], t))
                continue;
            distance = t;
            best = {};
            best.id = id;
            best.itemType = d.type;
            best.quality = d.quality;
            best.kind = d.mine.present ? WorldPick::Kind::Mine : WorldPick::Kind::Item;
            best.label = itemDisplayName(d.type, d.material) + " QL " + std::to_string(int(d.quality));
            if (item.surface && index == 0) {
                best.kind = WorldPick::Kind::Tile;
                best.x = d.tileX;
                best.y = d.tileY;
                best.material = faceMaterial(d.tileX, d.tileY);
            } else if (d.mine.present) {
                auto point = glm::vec3(ray.origin + glm::dvec3(ray.direction * t) - draws[index].position);
                float distances[]{std::abs(point.z + 2), std::abs(point.x - 2), std::abs(point.z - 2),
                                  std::abs(point.x + 2)};
                float edge = .2f;
                for (uint8_t face = 0; face < 4; ++face)
                    if (distances[face] < edge) {
                        edge = distances[face];
                        best.mineFace = face;
                    }
                best.label = d.mine.status == 2 ? "Collapsed passage — clear rubble" : "Mine passage";
            } else if (draws[index].objectPart < item.parts.size()) {
                const auto &part = item.parts[draws[index].objectPart];
                if (part.targetKind == 1 || part.targetKind == 2) {
                    best.kind = part.targetKind == 1 ? WorldPick::Kind::Tile : WorldPick::Kind::Edge;
                    best.x = part.targetX;
                    best.y = part.targetY;
                    best.edge = EdgeKind(part.targetEdge);
                    best.label = expansionVisual(part.type).name;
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
                draw.mesh = tree.stage == 4 ? stump_ : asset("pine_lod0");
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
                    best.label = tree.stage == 4 ? "tree stump" : "pine tree";
                }
            }
        }
    for (const auto &[id, p] : players_)
        if (!p.local && close(p.visual.x, p.visual.y)) {
            Draw draw;
            draw.mesh = asset("player");
            draw.position = position(p.visual.x, p.visual.y, p.visual.z - .05f);
            draw.rotation = yaw(p.visual.w - 3.14159265f);
            draw.bones = animate(*draw.mesh,
                                 p.attack > 0                      ? "attack"
                                 : inWater(p.visual.x, p.visual.y) ? p.motion > 0 ? "swim" : "swim_idle"
                                 : p.motion > 0                    ? "walk"
                                                                   : "idle",
                                 p.animation, p.attack <= 0);
            float t;
            if (hit(draw, t)) {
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
    auto delta = [&](float t, float &value) {
        auto p = ray.origin + glm::dvec3(ray.direction * t);
        float x = float(p.x / 4), y = float(-p.z / 4);
        if (!tileLoaded(int(std::floor(x)), int(std::floor(y))) || mineOpening(int(x), int(y)))
            return false;
        value = float(p.y) - terrainY(x, y);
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
            int tx = int(x), ty = int(y);
            float fx = x - tx, fy = y - ty;
            bool onX = fx < .05f || fx > .95f, onY = fy < .05f || fy > .95f;
            if (onX && onY)
                return {};
            best = {};
            if (onY) {
                best.kind = WorldPick::Kind::Edge;
                best.edge = EdgeKind::Horizontal;
                best.x = tx;
                best.y = ty + (fy > .5f);
                best.label = "tile edge";
            } else if (onX) {
                best.kind = WorldPick::Kind::Edge;
                best.edge = EdgeKind::Vertical;
                best.x = tx + (fx > .5f);
                best.y = ty;
                best.label = "tile edge";
            } else {
                best.kind = WorldPick::Kind::Tile;
                best.x = tx;
                best.y = ty;
                best.material = faceMaterial(tx, ty);
                best.label = std::string(materialName(best.material)) + " tile";
            }
            break;
        }
        previous = current;
        previousT = t;
        previousValid = true;
    }
    return best;
}
std::string WorldView::terrainInspectionLabel(const WorldPick &p, float x, float y, float skill, ItemType tool) const {
    if (p.kind != WorldPick::Kind::Tile && p.kind != WorldPick::Kind::Edge)
        return {};
    return terrainInspection(corners_, width_, height_, p.kind == WorldPick::Kind::Edge, p.edge, p.x, p.y, x, y, skill,
                             tool);
}
} // namespace yonder
