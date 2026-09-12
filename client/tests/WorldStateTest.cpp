#include "WorldView.h"
#include <chrono>
#include <thread>
#include <iostream>
#include <stdexcept>
using namespace yonder;
void require(bool v, const char *message) {
    if (!v)
        throw std::runtime_error(message);
}
int main() {
    try {
        WorldView world;
        world.init();
        ZoneSnapshot snapshot;
        snapshot.width = 64;
        snapshot.height = 32;
        snapshot.chunkSize = 32;
        snapshot.waterHeight = -100;
        world.applySnapshot(snapshot);
        Incoming begin;
        begin.revision = 1;
        begin.chunk.tileW = begin.chunk.tileH = 32;
        begin.chunk.corners.resize(33 * 33, {10, Material::Grass});
        world.beginChunk(begin);
        require(world.loadedChunkCount() == 1, "chunk begin failed");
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
        auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(10);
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
        world.unloadChunk(0, 0);
        require(world.terrainY(32, 5) == 5, "shared edited corner was lost on adjacent unload");
        world.applySnapshot(snapshot);
        world.tick(.016f);
        require(world.loadedChunkCount() == 0 && world.treeCount() == 0, "snapshot did not clear residency");
        auto outlines = [&](const graphics::Scene &scene) {
            size_t count = 0;
            require(scene.highlightedObject == 0, "hover enabled an object outline");
            for (const auto &draw : scene.draws)
                if (draw.flags & graphics::Highlight) {
                    require(draw.flags & graphics::SelectionOnly, "hover outlined a world object");
                    ++count;
                }
            return count;
        };
        for (auto kind : {WorldPick::Kind::Tile, WorldPick::Kind::Edge, WorldPick::Kind::Tree, WorldPick::Kind::Item,
                          WorldPick::Kind::Player, WorldPick::Kind::Wall}) {
            selected.kind = kind;
            world.setHighlight(selected);
            for (uint8_t tool : {uint8_t(ItemType::Shovel), uint8_t(46), uint8_t(52), uint8_t(45), uint8_t(51),
                                 uint8_t(ItemType::Stick)}) {
                world.setHeldItem(ItemType(tool), true);
                const bool expected = (tool == 11 || tool == 46 || tool == 52) &&
                                      (kind == WorldPick::Kind::Tile || kind == WorldPick::Kind::Edge);
                require(outlines(world.extract(camera)) == size_t(expected),
                        "equipped-tool tile outline policy failed");
                world.setHeldItem(ItemType(tool), false);
                require(outlines(world.extract(camera)) == 0, "unequipping retained a stale outline");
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
        world.shutdown();
        std::cout << "PASS world streaming, stale epochs, terrain edits, building plans, partial walls, paving and "
                     "stump picking\n";
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
