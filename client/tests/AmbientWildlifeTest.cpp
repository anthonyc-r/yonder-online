#include "AmbientWildlife.h"
#include "WorldView.h"
#include <chrono>
#include <thread>
#include <iostream>
#include <stdexcept>
#include <map>
#include <set>
using namespace yonder;
namespace {
void check(bool value, const char *message) { if (!value) throw std::runtime_error(message); }
using Draws = std::map<uint64_t, graphics::Draw>;
Draws draws(WorldView &world, const graphics::Camera &camera) {
    Draws result;
    unsigned birds = 0, insects = 0;
    for (auto &draw : world.extract(camera).draws) if ((draw.flags & graphics::AmbientWildlife) && !(draw.ambientKey & wildlife::crawlerTag)) {
        check(!draw.object && (draw.flags & graphics::NoShadowCast), "wildlife became pickable or cast shadows");
        check(result.emplace(draw.ambientKey, draw).second, "duplicate visual identity");
        ((draw.ambientKey >> 37) & 1 ? birds : insects)++;
    }
    check(birds <= wildlife::birdLimit && insects <= wildlife::insectLimit, "population bound exceeded");
    return result;
}
void compare(const Draws &a, const Draws &b, bool subset = false) {
    if (!subset) check(a.size() == b.size(), "client populations differ");
    unsigned shared = 0;
    for (const auto &[key, draw] : a) {
        auto it = b.find(key);
        if (subset && it == b.end()) continue;
        check(it != b.end(), "shared creature missing");
        check(glm::length(draw.position - it->second.position) < 1e-7, "shared position diverged");
        check(glm::length(draw.rotation - it->second.rotation) < 1e-6f, "shared heading diverged");
        check(std::abs(draw.color.x - it->second.color.x) < 1e-6f, "wing phase diverged");
        ++shared;
    }
    check(shared > 0, "no shared creatures compared");
}
ChunkData chunk(int x, int y) {
    ChunkData c;
    c.x = x; c.y = y; c.tileW = c.tileH = 32; c.habitat.fill(255);
    for (int ty = 0; ty <= 32; ++ty) for (int tx = 0; tx <= 32; ++tx) {
        const int wx = x * 32 + tx, wy = y * 32 + ty;
        c.corners.push_back({wx >= 52 ? -20 : 20, wx >= 52 ? Material::Sand : wy >= 48 ? Material::Peat : Material::Grass});
    }
    return c;
}
void setup(WorldView &world, bool reverse) {
    world.init();
    ZoneSnapshot z; z.width = z.height = 96; world.applySnapshot(z);
    for (int i = 0; i < 9; ++i) {
        int n = reverse ? 8 - i : i;
        world.applyChunk(chunk(n % 3, n / 3));
    }
    const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(20);
    while (!world.assetsReady() && std::chrono::steady_clock::now() < deadline) {
        world.tick(0); std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    check(world.assetsReady(), "assets did not finish loading");
}
}
int main() {
    try {
        wildlife::Habitat garden{true,false,true,false,1,true};
        for(int x=0;x<10;++x) for(bool bird:{false,true})
            check(wildlife::generate(x,1,bird,garden).count>0,"garden attraction missing");
        // Golden-independent properties of the pure generator and full envelopes.
        for (bool bird : {false, true}) for (int x = 0; x < 12; ++x) for (int y = 0; y < 12; ++y) {
            wildlife::Habitat h{true, bool(x % 2), true, bool(y % 2), 12};
            auto group = wildlife::generate(x, y, bird, h);
            check(group.count <= (bird ? 2u : 8u), "cell population is unbounded");
            for (unsigned j = 0; j < group.count; ++j) for (int frame = 0; frame < 480; ++frame) {
                const auto p = wildlife::sample(group, j, frame * .5);
                const auto later = wildlife::sample(group, j, frame * .5 + 240 * 1000000.0);
                check(glm::length(p.position - later.position) < 1e-7, "long session phase lost precision");
                check(std::abs(p.wingAngle - later.wingAngle) < 1e-6, "wing phase lost precision");
                check(std::abs(p.position.x - group.anchor.x) < (bird ? 11 : 1.5), "path left validated X envelope");
                check(std::abs(p.position.z - group.anchor.z) < (bird ? 11 : 1.5), "path left validated Z envelope");
            }
        }
        for (unsigned species = 0; species < 4; ++species) {
            const auto mesh = wildlife::mesh(wildlife::Species(species));
            for (const auto &vertex : mesh->vertices) for (float angle : {-1.1f, -.7f, 0.f, .7f, 1.1f}) {
                const float a = angle * vertex.uv.x;
                const glm::vec3 p{std::cos(a) * vertex.position.x - std::sin(a) * vertex.position.y,
                                  std::sin(a) * vertex.position.x + std::cos(a) * vertex.position.y, vertex.position.z};
                check(glm::all(glm::greaterThanEqual(p, mesh->minimum - .00001f)) &&
                      glm::all(glm::lessThanEqual(p, mesh->maximum + .00001f)), "wing stroke escaped GPU culling bounds");
            }
        }
        check(wildlife::worldSeconds(1, 0, 21600000, 0) == wildlife::worldSeconds(0, 21599900, 21600000, .1), "midnight clock discontinuity");
        WorldView a, b; setup(a, false); setup(b, true);
        graphics::Camera camera; camera.position = {190, 4, -190}; camera.pitch = -.1f;
        check(draws(a, camera).empty(), "wildlife started before shared clock arrived");
        Climate climate; climate.calendarDay = 42; climate.timeOfDayMs = 1000;
        a.applyClimate(climate); a.tick(.125f); a.tick(.125f); a.tick(.125f); a.tick(.125f);
        climate.timeOfDayMs = 1500; b.applyClimate(climate);
        auto first = draws(a, camera); check(!first.empty(), "fixture has no wildlife");
        std::set<unsigned> species;
        for (const auto &[key, d] : first) species.insert((key >> 3) & 3);
        check(species.size() == 4, "habitat fixture is missing a species");
        compare(first, draws(b, camera));
        a.tick(.1f, 2.0); // Real clock keeps advancing while movement dt is clamped.
        climate.timeOfDayMs = 3500; b.applyClimate(climate);
        compare(draws(a, camera), draws(b, camera));
        climate.timeOfDayMs = 1500; a.applyClimate(climate); b.applyClimate(climate);
        for (int i = 0; i < 60; ++i) a.tick(1.f / 60, 1.0 / 60);
        for (int i = 0; i < 30; ++i) b.tick(1.f / 30, 1.0 / 30);
        compare(draws(a, camera), draws(b, camera));
        a.applyClimate(climate); b.applyClimate(climate);
        auto otherCamera = camera; otherCamera.position.x += 8; otherCamera.position.z += 8;
        compare(first, draws(b, otherCamera), true);
        // Reloading chunks, toggling visibility and revisiting cannot reset phase.
        b.unloadChunk(1, 1); check(draws(b, camera).size() < first.size(), "unloaded dependencies retained groups");
        b.applyChunk(chunk(1, 1)); compare(first, draws(b, camera));
        b.ambientBirdsEnabled = b.ambientInsectsEnabled = false;
        check(draws(b, camera).empty(), "graphics toggles ignored");
        b.ambientBirdsEnabled = b.ambientInsectsEnabled = true; compare(first, draws(b, camera));
        otherCamera.position = {10000, 5, -10000}; check(draws(b, otherCamera).empty(), "wildlife outside resident world");
        compare(first, draws(b, camera));
        // An unfinished object stream is not an empty chunk.
        Incoming begin; begin.chunk = chunk(1, 1); begin.revision = 100;
        b.beginChunk(begin); check(draws(b, camera).size() < first.size(), "incomplete objects accepted");
        Incoming end; end.chunk.x = end.chunk.y = 1; end.revision = 100; end.pageLast = true;
        b.applyObjectPage(end); compare(first, draws(b, camera));
        // A roof spanning an insect group's entire path suppresses that group.
        auto insect = std::find_if(first.begin(), first.end(), [](const auto &p) { return !((p.first >> 37) & 1); });
        check(insect != first.end(), "no insects to test habitat invalidation");
        const int ix = int((insect->first >> 21) & 65535), iy = int((insect->first >> 5) & 65535);
        GroundItem roof; roof.id = 90001; roof.type = ItemType(86); roof.tileX = ix * 2; roof.tileY = iy * 2;
        roof.ox = roof.oy = 1;
        RenderPart part; part.type = 86; part.y = 3; part.sx = part.sz = 4; roof.renderParts.push_back(part);
        b.spawnItem(roof); check(!draws(b, camera).count(insect->first), "insects survived inside a roof envelope");
        b.removeItem(roof.id); compare(first, draws(b, camera));
        auto bird = std::find_if(first.begin(), first.end(), [](const auto &p) { return (p.first >> 37) & 1; });
        check(bird != first.end(), "no bird for clearance test");
        GroundItem tower = roof;
        tower.id = 90004; tower.tileX = int((bird->first >> 21) & 65535) * 8;
        tower.tileY = int((bird->first >> 5) & 65535) * 8; tower.ox = tower.oy = 4;
        tower.renderParts[0].y = 30;
        b.spawnItem(tower);
        const auto raised = draws(b, camera);
        check(raised.count(bird->first) && raised.at(bird->first).position.y > 35, "birds intersect tall structure envelope");
        b.removeItem(tower.id); compare(first, draws(b, camera));
        Wall wall; wall.x = ix * 2 + 1; wall.y = iy * 2 + 1;
        b.addWall(wall); check(!draws(b, camera).count(insect->first), "insects intersect wall");
        b.removeWall(wall); compare(first, draws(b, camera));
        WorldTree tree; tree.id = 90002; tree.tileX = ix * 2; tree.tileY = iy * 2; tree.ox = tree.oy = 1; tree.scale = 128;
        b.spawnTree(tree); check(!draws(b, camera).count(insect->first), "insects survived intersecting canopy");
        b.removeTree(tree.id); compare(first, draws(b, camera));
        b.setCorner(ix * 2, iy * 2, 100, Material::Rock);
        check(!draws(b, camera).count(insect->first), "terrain edit retained unsafe insect path");
        b.applyChunk(chunk(ix * 2 / 32, iy * 2 / 32)); compare(first, draws(b, camera));
        // Climate correction and midnight affect all independently running clients alike.
        climate.calendarDay = 43; climate.timeOfDayMs = 0; a.applyClimate(climate);
        climate.calendarDay = 42; climate.timeOfDayMs = climate.dayLengthMs - 125; b.applyClimate(climate); b.tick(.125f);
        compare(draws(a, camera), draws(b, camera));
        GroundItem mine; mine.id = 90003; mine.type = ItemType(145); mine.tileX = mine.tileY = 47;
        mine.mine.present = true; mine.mine.status = 1; mine.mine.floor = -3; b.spawnItem(mine);
        auto below = camera; below.position = {190, -1.5, -190};
        check(b.undergroundAt(47.5f, 47.5f, -1.5f), "invalid underground fixture");
        check(draws(b, below).empty(), "surface wildlife visible underground");
        ZoneSnapshot reset; reset.width = reset.height = 96; b.applySnapshot(reset);
        check(draws(b, camera).empty(), "world reset retained wildlife");
        // Reloading all data after a fresh snapshot must rejoin the current phase.
        for (int n = 8; n >= 0; --n) b.applyChunk(chunk(n % 3, n / 3));
        climate.calendarDay = 43; climate.timeOfDayMs = 0; b.applyClimate(climate);
        compare(draws(a, camera), draws(b, camera));
        std::cout << "PASS ambient wildlife: " << first.size() << " shared instances, four habitats, clocks, streaming, obstacles, bounds and cleanup\n";
    } catch (const std::exception &e) { std::cerr << e.what() << '\n'; return 1; }
}
