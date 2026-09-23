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
// Inspect both cached sectors and residency-dependent streamed fallbacks.
std::vector<graphics::Draw> terrainDraws(graphics::Scene scene) {
    for (const auto& page : scene.staticPages)
        scene.draws.insert(scene.draws.end(), page->draws.begin(), page->draws.end());
    return scene.draws;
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
        Wall locked; locked.kind=EdgeKind::Vertical; locked.x=11; locked.y=10;
        world.applyLockEdges({locked});
        require(world.predictMove({10.8f,10.5f},{11.2f,10.5f},1.05f).x<11, "private lock did not block movement");
        require(world.predictMove({11.2f,10.5f},{10.8f,10.5f},1.05f).x>11, "private lock allowed reverse passage");
        world.applyLockEdges({});
        require(world.predictMove({10.8f,10.5f},{11.2f,10.5f},1.05f).x>11, "key acquisition left stale collision");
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
                if(network)world.combatPhase(combat);else world.playAttack(attacker.id);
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
            world.removeItem(shaft.id);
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
            world.spawnItem(entrance);
            const auto entered = world.predictMove(old,next,1.05f,{});
            require(entered.x == old.x && entered.y == old.y, "mine entry predicts climbing over the opening");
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
        GroundItem mine;
        mine.id = 404;
        mine.tileX = mine.tileY = 6;
        mine.mine.present = true;
        mine.mine.status = 1;
        world.spawnItem(mine);
        // Exercise real objects: an empty world cannot catch item draw highlights.
        for (const auto &object : {plan, wall, paving, mine}) {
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
        candle.lightSeconds = 0; // An old server may briefly retain the marker after fuel expires.
        world.spawnItem(candle);
        for (const auto &draw : world.extract(camera).draws)
            require(!(draw.flags & graphics::Flame), "extinguished candle retained fire");
        world.removeItem(candle.id);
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
        // Overview alone must cover the entire map, without any detailed pages.
        snapshot.width = 128; snapshot.height = 96; snapshot.waterHeight = 0;
        world.applySnapshot(snapshot);
        DistantTerrain far;
        far.stride = 16; far.samplesX = 9; far.samplesY = 7;
        far.corners.resize(63, {-100, Material::Sand});
        far.corners[4 * 9 + 6] = {1200, Material::Grass};
        world.applyDistant(far);
        camera.position = {16, 30, -16};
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
        // Last stride cell is shortened on non-power-of-two worlds.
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
        // Rock replacement coverage extends well beyond the local effects,
        // on flat material tiles as well as exposed non-rock slopes.
        snapshot.width = 64; snapshot.height = 32; snapshot.waterHeight = -100;
        world.applySnapshot(snapshot);
        ChunkData rockChunk;
        rockChunk.tileW = rockChunk.tileH = 32;
        rockChunk.corners.assign(33*33, {100,Material::Grass});
        for (int x : {8,16,20}) rockChunk.corners[4*33+x].material = Material::Rock;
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
        world.tickVessels(.02f);
        require(std::string(world.playerAnimation(passenger.id))=="walk","Deck movement did not select walking");
        world.tickVessels(.2f);world.tickVessels(.02f);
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
        world.shutdown();
        std::cout << "PASS world streaming, stale epochs, terrain edits, building plans, partial walls, paving and "
                     "stump picking\n";
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
