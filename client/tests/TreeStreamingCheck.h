#pragma once

#include <limits>

namespace yonder {
struct TreeStreamingCheck {
    static void checkLodDistanceUnits(WorldView& world) {
        // Physical distances must survive changes to the tile size. This caught
        // dense woodland retaining the highest-detail mesh out to 48 metres.
        WorldTree tree;
        tree.id = std::numeric_limits<EntityId>::max();
        tree.tileX = tree.tileY = 240;
        tree.ox = tree.oy = 0.f;
        auto lodAt = [&](float metres) {
            return world.treeMeshLod(tree, 240.f + metres / kTileMetres, 240.f);
        };
        auto nearAt = [&](float metres) {
            return world.treeNear(tree, 240.f + metres / kTileMetres, 240.f);
        };
        if (lodAt(8.f) != 0 || lodAt(20.f) != 1 || lodAt(60.f) != 2 ||
            !nearAt(60.f) || nearAt(100.f))
            throw std::runtime_error("Tree detail ranges no longer match physical distances");
        world.nearTreeLods_[tree.id] = 0;
        if (lodAt(12.f) != 0)
            throw std::runtime_error("High-detail tree lost its LOD hysteresis");
        world.nearTreeLods_[tree.id] = 1;
        if (lodAt(12.f) != 1)
            throw std::runtime_error("Tree oscillates between detail levels at the boundary");
        world.nearTreeLods_.erase(tree.id);
        world.nearTreeIds_.insert(tree.id);
        if (!nearAt(84.f) || nearAt(100.f))
            throw std::runtime_error("Mesh/card transition lost its hysteresis");
        world.nearTreeIds_.erase(tree.id);
        std::cout << "TREE_LOD physical distance and hysteresis checks PASS\n";
    }

    static void checkWideIdentities(WorldView& world) {
        const EntityId a = (EntityId(4) << 56) | (EntityId(1) << 32) | 7;
        const EntityId b = (EntityId(4) << 56) | (EntityId(2) << 32) | 7;
        WorldTree first; first.id = a; first.tileX = 231; first.tileY = 231;
        WorldTree second = first; second.id = b; second.tileX = 233;
        world.spawnTree(first); world.spawnTree(second);
        if (!world.trees_.count(a) || !world.trees_.count(b) ||
            world.treeAt_.at(world.tileKey(231,231)) != a ||
            world.treeAt_.at(world.tileKey(233,231)) != b)
            throw std::runtime_error("Tree identity truncated in a renderer index");
        world.removeTree(a);
        if (world.trees_.count(a) || !world.trees_.count(b))
            throw std::runtime_error("Tree removal aliased a different 64-bit identity");
        world.removeTree(b);
        GroundItem item; item.id = a; item.tileX = item.tileY = 231;
        world.spawnItem(item); item.id = b; world.spawnItem(item);
        world.removeItem(a);
        if (world.items_.count(a) || !world.items_.count(b))
            throw std::runtime_error("Item removal aliased a different 64-bit identity");
        world.removeItem(b);
        PlayerState player; player.id = a; player.x = player.y = 231;
        world.addPlayer(player,false); player.id = b; world.addPlayer(player,false);
        world.movePlayer(b,232,231,0,0); world.removePlayer(a);
        if (world.players_.count(a) || !world.players_.count(b))
            throw std::runtime_error("Player removal aliased a different 64-bit identity");
        world.removePlayer(b);
    }
    static void checkScheduling(WorldView& world, const ChunkData& chunk) {
        world.applyChunk(chunk);
        world.tick(1.f / 60.f);
        if (!world.distantDirty_)
            throw std::runtime_error("Distant refresh ran in the chunk construction frame");
        world.applyChunk(chunk);
        world.tick(1.f / 60.f);
        if (world.distantDirty_)
            throw std::runtime_error("Continuous chunk arrivals starved the distant refresh");
    }
    static void checkCornerCoverage(WorldView& world) {
        for (int y = 0; y <= world.height_; ++y)
            for (int x = 0; x <= world.width_; ++x) {
                const bool expected = world.tileLoaded(x - 1, y - 1) || world.tileLoaded(x - 1, y) ||
                    world.tileLoaded(x, y - 1) || world.tileLoaded(x, y);
                if (world.cornerHasData(x, y) != expected)
                    throw std::runtime_error("Cached corner coverage differs at a chunk boundary");
            }
    }
    static void reportDistantCosts(WorldView& world) {
        using Clock = std::chrono::steady_clock;
        world.distantTreeCells_.clear();
        const auto start = Clock::now();
        world.rebuildDistantTrees();
        const auto cold = Clock::now();
        world.rebuildDistantTrees();
        const auto cached = Clock::now();
        std::cout << "STREAM distant_trees full_ms="
                  << std::chrono::duration<double, std::milli>(cold - start).count()
                  << " cached_ms=" << std::chrono::duration<double, std::milli>(cached - cold).count() << '\n';
    }
    static void compareWithFullRebuild(WorldView& world) {
        const auto cached = world.distantTreeCells_;
        const auto positions = world.treePositions_;
        const auto morph = world.distantMorphCells_;
        auto* mesh = world.distantTreeMesh_;
        if (cached.size() > yonder::TerrainQuadtree::maxLeaves)
            throw std::runtime_error("Distant tree residency exceeded the quadtree budget");
        for (const auto& entry : cached)
            if (!entry.second.valid || !entry.second.count || entry.second.count > 48)
                throw std::runtime_error("Distant tree leaf was not fully populated");
        world.refreshTreePlacement();
        world.markDistantDirty();
        world.rebuildDistant();
        if (world.distantTreeMesh_ != mesh)
            throw std::runtime_error("Distant tree rebuild replaced the GPU object");
        for (const auto& entry : world.distantMorphCells_) {
            auto old = morph.find(entry.first);
            if (old == morph.end() || !old->second.valid)
                throw std::runtime_error("Distant seam was not cached after a rebuild");
            for (size_t i = 0; i < entry.second.heights.size(); ++i) {
                if (std::abs(entry.second.heights[i] - old->second.heights[i]) > 0.0001f ||
                    !entry.second.normals[i].positionEquals(old->second.normals[i], 0.0001f) ||
                    entry.second.splat[i] != old->second.splat[i])
                    throw std::runtime_error("Cached seam differs from a fresh rebuild");
            }
        }
        if (cached.size() != world.distantTreeCells_.size())
            throw std::runtime_error("Fresh rebuild changed distant tree leaf selection");
        for (const auto& entry : cached) {
            const auto fresh = world.distantTreeCells_.find(entry.first);
            if (fresh == world.distantTreeCells_.end() || fresh->second.count != entry.second.count)
                throw std::runtime_error("Fresh rebuild changed distant tree count");
            for (int k = 0; k < entry.second.count; ++k)
                if (!entry.second.positions[k].positionEquals(fresh->second.positions[k], 0.0001f))
                    throw std::runtime_error("Cached distant tree moved after a full rebuild");
        }
        for (const auto& entry : positions) {
            auto tree = world.trees_.find(entry.first);
            if (tree != world.trees_.end() &&
                !entry.second.positionEquals(world.treeOgrePos(tree->second), 0.0001f))
                throw std::runtime_error("Cached chunk tree moved after a full rebuild");
        }
    }
    static void checkLocalInvalidation(WorldView& world) {
        if (world.dirtyTreeChunks_.count(world.chunkKey(7, 7)))
            throw std::runtime_error("Distant streaming dirtied the nearby forest");
    }
    static void checkReset(WorldView& world) {
        if (!world.treePositions_.empty() || !world.distantTreeCells_.empty() || world.distantTreeMesh_)
            throw std::runtime_error("Snapshot retained trees from the previous zone");
    }
};
} // namespace yonder

// Stream a dense chunk while the surrounding forest is already rendered.
inline void checkTreeStreaming(yonder::WorldView& world, Ogre::Root* root) {
    using Clock = std::chrono::steady_clock;
    yonder::ZoneSnapshot snapshot;
    snapshot.width = snapshot.height = 512;
    snapshot.waterHeight = -20;
    world.applySnapshot(snapshot);
    yonder::DistantTerrain distant;
    distant.samplesX = distant.samplesY = 33;
    distant.corners.assign(33 * 33, {0, yonder::Material::Sand});
    distant.treeOccupancy.assign(33 * 33, 12);
    world.applyDistant(distant);
    world.cameraPivot()->setPosition(world.playerOgrePos(240, 240, 4));
    auto chunkAt = [](int cx, int cy) {
        yonder::ChunkData chunk;
        chunk.x = cx; chunk.y = cy;
        chunk.tileW = chunk.tileH = 32;
        chunk.corners.assign(33 * 33, {0, yonder::Material::Sand});
        for (int y = 0; y < 32; y += 2) {
            for (int x = 0; x < 32; x += 2) {
                yonder::WorldTree t;
                t.tileX = cx * 32 + x; t.tileY = cy * 32 + y;
                t.id = (yonder::EntityId(4) << 56) | (yonder::EntityId(1) << 32) |
                    (yonder::EntityId(t.tileY) * 512 + t.tileX + 1);
                t.ox = t.oy = 0.5f;
                t.scale = 128; t.yaw = uint8_t(t.id * 73);
                chunk.trees.push_back(t);
            }
        }
        return chunk;
    };
    for (int cy = 6; cy <= 8; ++cy)
        for (int cx = 6; cx <= 8; ++cx) world.applyChunk(chunkAt(cx, cy));
    yonder::TreeStreamingCheck::checkLodDistanceUnits(world);
    yonder::TreeStreamingCheck::checkWideIdentities(world);
    for (int i = 0; i < 40; ++i) { world.tick(1.f / 60.f); root->renderOneFrame(); }
    yonder::TreeStreamingCheck::reportDistantCosts(world);
    for (int pass = 0; pass < 4; ++pass) {
        auto chunk = chunkAt(10, 7);
        const auto start = Clock::now();
        world.applyChunk(chunk);
        yonder::TreeStreamingCheck::checkLocalInvalidation(world);
        const auto applied = Clock::now();
        double maxTick = 0, totalTick = 0, maxFrame = 0;
        for (int i = 0; i < 25; ++i) {
            const auto begin = Clock::now();
            world.tick(1.f / 60.f);
            const auto ticked = Clock::now();
            root->renderOneFrame();
            const auto end = Clock::now();
            const double ms = std::chrono::duration<double, std::milli>(ticked - begin).count();
            maxTick = std::max(maxTick, ms); totalTick += ms;
            // The client applies network chunks before tick in the same frame.
            maxFrame = std::max(maxFrame,
                std::chrono::duration<double, std::milli>(end - (i == 0 ? start : begin)).count());
        }
        std::cout << "STREAM pass=" << pass
                  << " apply_ms=" << std::chrono::duration<double, std::milli>(applied - start).count()
                  << " max_tick_ms=" << maxTick << " total_tick_ms=" << totalTick
                  << " max_frame_ms=" << maxFrame << '\n';
        world.unloadChunk(10, 7);
        for (int i = 0; i < 25; ++i) { world.tick(1.f / 60.f); root->renderOneFrame(); }
    }
    // Seam planting must agree with a fresh calculation after load, replacement,
    // unload and an edited corner, including non-flat ground and tree roots
    // crossing a chunk boundary.
    auto seam = chunkAt(9, 7);
    for (auto& corner : seam.corners) corner.height = 24;
    for (auto& tree : seam.trees) tree.ox = tree.oy = 0.02f;
    auto settle = [&] {
        for (int i = 0; i < 30; ++i) { world.tick(1.f / 60.f); root->renderOneFrame(); }
        yonder::TreeStreamingCheck::checkCornerCoverage(world);
        yonder::TreeStreamingCheck::compareWithFullRebuild(world);
    };
    yonder::TreeStreamingCheck::checkScheduling(world, seam); settle();
    for (auto& corner : seam.corners) corner.height = 40;
    world.applyChunk(seam); settle();
    world.setCorner(288, 224, 64, yonder::Material::Rock); settle();
    world.unloadChunk(9, 7); settle();
    distant.treeOccupancy.assign(33 * 33, 2);
    world.applyDistant(distant); settle();
    world.applySnapshot(snapshot);
    yonder::TreeStreamingCheck::checkReset(world);
    yonder::TreeStreamingCheck::checkCornerCoverage(world);
    std::cout << "STREAM local invalidation, seam placement, replacement, unload, occupancy, and reset passed\n";
}
