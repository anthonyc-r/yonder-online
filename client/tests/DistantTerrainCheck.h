#pragma once

#include <OgreHardwareBufferManager.h>
#include <unordered_map>

// The other landscape checks only load detailed chunks. Exercise the coarse
// join-time lattice and its boundary with the streamed 3x3 chunk window too.
inline void checkDistantTerrain(yonder::WorldView& world, Ogre::SceneManager* scene,
                                Ogre::Camera* camera, Ogre::SceneNode* view,
                                Ogre::RenderWindow* window, Ogre::Root* root) {
    yonder::ZoneSnapshot snapshot;
    snapshot.width = snapshot.height = 768;
    snapshot.waterHeight = 0;
    world.applySnapshot(snapshot);
    auto corner = [](int x, int y) {
        const float valley = std::abs(float(x) - 384.f - 52.f * std::sin(float(y) * 0.009f));
        const float ridge = 0.5f + 0.5f * std::sin(float(y) * 0.026f + float(x) * 0.004f);
        const float h = -6.f + valley * (0.28f + ridge * 0.48f)
            + std::max(0.f, float(y) - 410.f) * 0.28f;
        return yonder::Corner{int32_t(std::lround(h / yonder::kMetresPerStep)), h < 3.f ? yonder::Material::Sand :
            (h > 150.f ? yonder::Material::Rock : yonder::Material::Grass)};
    };
    yonder::DistantTerrain distant;
    distant.stride = 16;
    distant.samplesX = distant.samplesY = 49;
    for (int y = 0; y <= 768; y += 16)
        for (int x = 0; x <= 768; x += 16)
            distant.corners.push_back(corner(x, y));
    world.applyDistant(distant);
    auto loadChunk = [&](int cx, int cy) {
        yonder::ChunkData chunk;
        chunk.x = uint16_t(cx); chunk.y = uint16_t(cy);
        chunk.tileW = chunk.tileH = 32;
        for (int y = 0; y <= 32; ++y)
            for (int x = 0; x <= 32; ++x)
                chunk.corners.push_back(corner(cx * 32 + x, cy * 32 + y));
        world.applyChunk(chunk);
    };
    for (int cy = 1; cy <= 3; ++cy)
        for (int cx = 9; cx <= 11; ++cx) loadChunk(cx, cy);
    world.cameraPivot()->setPosition(world.playerOgrePos(336.f, 72.f, 65.f));
    view->pitch(Ogre::Degree(-5));
    for (int i = 0; i < 60; ++i) world.tick(0.f);
    auto capture = [&](const char* name, float hour, float northEdge = 128.f) {
        yonder::Climate climate;
        climate.calendarDay = 12;
        climate.timeOfDayMs = uint32_t(hour / 24.f * float(climate.dayLengthMs));
        world.applyClimate(climate);
        for (int i = 0; i < 4; ++i) {
            world.tick(1.f / 60.f);
            world.updateReflection(camera);
            window->getViewport(0)->setBackgroundColour(world.horizonColour());
            root->renderOneFrame();
        }
        auto* mesh = scene->getManualObject("terrain_distant");
        if (!mesh || mesh->getNumSections() == 0 ||
            mesh->getSection(0)->getMaterialName() != "YonderTerrainDistant")
            throw std::runtime_error("Distant terrain did not use the textured render path");
        auto material = Ogre::MaterialManager::getSingleton().getByName("YonderTerrainDistant");
        if (!material->getTechnique(0)->isSupported())
            throw std::runtime_error("Distant terrain shader is unsupported");
        // Inspect the geometry that was actually uploaded: every eighth-tile
        // sample along each fine/coarse join must exist at the detailed height.
        // Check the middle of each side, away from separate fine-chunk corners.
        auto* vertices = mesh->getSection(0)->getRenderOperation()->vertexData;
        const auto* position = vertices->vertexDeclaration->findElementBySemantic(Ogre::VES_POSITION);
        auto buffer = vertices->vertexBufferBinding->getBuffer(position->getSource());
        const auto* bytes = static_cast<const unsigned char*>(buffer->lock(Ogre::HardwareBuffer::HBL_READ_ONLY));
        auto key = [](int x, int y) { return (uint64_t(uint32_t(x)) << 32) | uint32_t(y); };
        std::unordered_map<uint64_t, float> heights;
        for (size_t i = 0; i < vertices->vertexCount; ++i) {
            const float* p = reinterpret_cast<const float*>(bytes +
                (vertices->vertexStart + i) * buffer->getVertexSize() + position->getOffset());
            const auto xy=key(int(std::lround(p[0]*8.f/yonder::kTileMetres)),int(std::lround(-p[2]*8.f/yonder::kTileMetres)));
            const auto existing=heights.find(xy);
            if(existing!=heights.end() && std::abs(existing->second-p[1])>0.002f)
                throw std::runtime_error("Adaptive leaves disagree at a shared vertex");
            heights[xy]=p[1];
        }
        buffer->unlock();
        auto checkEdge = [&](float x, float y) {
            const auto it = heights.find(key(int(std::lround(x * 8.f)), int(std::lround(y * 8.f))));
            if (it == heights.end() || std::abs(it->second - world.terrainY(x, y)) > 0.002f)
                throw std::runtime_error("Distant edge gap at " + std::to_string(x) + "," + std::to_string(y) + " expected " + std::to_string(world.terrainY(x,y)) + " actual " + (it==heights.end()?"missing":std::to_string(it->second)));
        };
        for (int i = 0; i <= 224; ++i) {
            const float t = float(i) / 8.f;
            checkEdge(322.f + t, 32.f);
            checkEdge(322.f + t, northEdge);
            checkEdge(288.f, 66.f + t);
            checkEdge(384.f, 66.f + t);
        }
        window->writeContentsToFile((std::filesystem::temp_directory_path() /
            (std::string("yonder-distant-") + name + ".png")).string());
        std::cout << "DISTANT " << name << " triangles=" << window->getStatistics().triangleCount << '\n';
    };
    capture("day", 12.f);
    capture("sunset", 18.f);
    capture("night", 0.f);
    // Stream the north edge out and back to exercise rebuilding the coarse hole.
    for (int cx = 9; cx <= 11; ++cx) world.unloadChunk(uint16_t(cx), 3);
    capture("unloaded", 12.f, 96.f);
    for (int cx = 9; cx <= 11; ++cx) loadChunk(cx, 3);
    capture("reloaded", 12.f);
    // The target world must use the same bounded renderer, with no full-grid
    // 8x subdivision or unbounded distant tree cards.
    for (int extent:{8000,8192}) {
        snapshot.width=snapshot.height=uint16_t(extent); world.applySnapshot(snapshot);
        distant.samplesX=distant.samplesY=uint16_t(extent/16+1);
        distant.corners.clear();distant.treeOccupancy.clear();
        for(int y=0;y<=extent;y+=16) for(int x=0;x<=extent;x+=16) {
            distant.corners.push_back(corner(x,y));distant.treeOccupancy.push_back(12);
        }
        world.applyDistant(distant);
        for(int cy=1;cy<=3;++cy) for(int cx=9;cx<=11;++cx) loadChunk(cx,cy);
        for(int i=0;i<4;++i) world.tick(0.f);
        auto* mesh=scene->getManualObject("terrain_distant");
        const auto count=mesh->getSection(0)->getRenderOperation()->vertexData->vertexCount;
        if(count>400000) throw std::runtime_error("Distant quadtree vertex budget exceeded");
        auto* trees=scene->getManualObject("trees_distant");
        if(trees->getSection(0)->getRenderOperation()->vertexData->vertexCount>4096*4)
            throw std::runtime_error("Distant tree card budget exceeded");
        std::cout << "DISTANT extent=" << extent << " vertices=" << count << '\n';
        capture(extent==8000?"8000":"8192",12.f);
    }
    // Render an elevated forest vista twice with identical geometry. The old
    // material exposes bright grass wherever the silhouette budget runs out.
    snapshot.width = snapshot.height = 1024;
    snapshot.waterHeight = -100;
    world.applySnapshot(snapshot);
    distant.samplesX = distant.samplesY = 65;
    distant.corners.clear();
    distant.treeOccupancy.assign(65 * 65, 64);
    auto forestCorner = [](int x, int y) {
        const float h = 12.f + 10.f * std::sin(x * 0.015f) * std::sin(y * 0.009f);
        return yonder::Corner{int32_t(std::lround(h / yonder::kMetresPerStep)), yonder::Material::Grass};
    };
    for (int y = 0; y <= 1024; y += 16) for (int x = 0; x <= 1024; x += 16)
        distant.corners.push_back(forestCorner(x, y));
    // A substantial clearing must survive the density texture and its mipmaps.
    for (int y = 22; y < 32; ++y) for (int x = 18; x < 26; ++x)
        distant.treeOccupancy[y * 65 + x] = 0;
    world.applyDistant(distant);
    for (int cy = 6; cy <= 8; ++cy) for (int cx = 6; cx <= 8; ++cx) {
        yonder::ChunkData chunk;
        chunk.x = cx; chunk.y = cy; chunk.tileW = chunk.tileH = 32;
        for (int y = 0; y <= 32; ++y) for (int x = 0; x <= 32; ++x)
            chunk.corners.push_back(forestCorner(cx * 32 + x, cy * 32 + y));
        for (int y = 0; y < 32; y += 2) for (int x = 0; x < 32; x += 2) {
            yonder::WorldTree tree;
            tree.tileX = cx * 32 + x; tree.tileY = cy * 32 + y;
            tree.id = tree.tileY * 1024 + tree.tileX + 1;
            tree.ox = tree.oy = 0.5f; tree.scale = 128;
            chunk.trees.push_back(tree);
        }
        world.applyChunk(chunk);
    }
    world.cameraPivot()->setPosition(world.playerOgrePos(240, 180, 90));
    view->setOrientation(Ogre::Quaternion::IDENTITY);
    view->pitch(Ogre::Degree(-9));
    camera->setFOVy(Ogre::Degree(60));
    yonder::Climate climate;
    climate.timeOfDayMs = climate.dayLengthMs / 2;
    world.applyClimate(climate);
    for (int i = 0; i < 40; ++i) world.tick(0.f);
    auto texture = Ogre::TextureManager::getSingleton().getByName("YonderDistantForest");
    if (!texture || texture->getWidth() != 64 || texture->getHeight() != 64 || texture->getNumMipmaps() != 6)
        throw std::runtime_error("Distant forest density texture is missing or not mipmapped");
    for (unsigned level : {0u, 2u, 6u}) {
        auto buffer = texture->getBuffer(0, level);
        std::vector<uint8_t> density(buffer->getWidth() * buffer->getHeight());
        buffer->blitToMemory(Ogre::PixelBox(buffer->getWidth(), buffer->getHeight(), 1, Ogre::PF_R8, density.data()));
        if (density.front() < 220 || (level == 0 && density[26 * 64 + 22] != 0))
            throw std::runtime_error("Forest coverage or clearing was lost in the density mipmaps");
    }
    auto* land = scene->getManualObject("terrain_distant");
    auto frame = [&](const char* material, const char* name) {
        land->setMaterialName(0, material);
        for (int i = 0; i < 6; ++i) {
            world.tick(1.f / 60.f);
            world.updateReflection(camera);
            window->getViewport(0)->setBackgroundColour(world.horizonColour());
            root->renderOneFrame();
        }
        window->writeContentsToFile((std::filesystem::temp_directory_path() / name).string());
        std::vector<uint8_t> pixels(size_t(window->getWidth()) * window->getHeight() * 4);
        window->copyContentsToMemory(Ogre::Box(0, 0, window->getWidth(), window->getHeight()),
            Ogre::PixelBox(window->getWidth(), window->getHeight(), 1, Ogre::PF_BYTE_RGBA, pixels.data()));
        return pixels;
    };
    const auto before = frame("YonderTerrainSplat", "yonder-distant-forest-before.png");
    const auto triangles = window->getStatistics().triangleCount;
    const auto batches = window->getStatistics().batchCount;
    const auto after = frame("YonderTerrainDistant", "yonder-distant-forest-after.png");
    size_t darker = 0;
    for (size_t i = 0; i < before.size(); i += 4) darker += int(before[i + 1]) - int(after[i + 1]) > 12;
    if (darker < before.size() / 4 / 100 || triangles != window->getStatistics().triangleCount ||
        batches != window->getStatistics().batchCount)
        throw std::runtime_error("Distant forest did not fill the vista with unchanged geometry and draw calls");
    auto frameCost = [&](const char* material) {
        land->setMaterialName(0, material);
        for (int i = 0; i < 8; ++i) root->renderOneFrame();
        const auto start = std::chrono::steady_clock::now();
        for (int i = 0; i < 48; ++i) root->renderOneFrame();
        return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count() / 48;
    };
    // Alternate order to reduce warm-up/thermal bias; geometry stays fixed.
    double baseMs = frameCost("YonderTerrainSplat");
    double forestMs = frameCost("YonderTerrainDistant");
    forestMs += frameCost("YonderTerrainDistant");
    baseMs += frameCost("YonderTerrainSplat");
    land->setMaterialName(0, "YonderTerrainDistant");
    std::cout << "DISTANT forest baseline_frame_ms=" << baseMs / 2
              << " canopy_frame_ms=" << forestMs / 2 << '\n';
    const auto retainedTexture = texture.get();
    world.unloadChunk(8, 8);
    for (int i = 0; i < 8; ++i) world.tick(0.f);
    if (Ogre::TextureManager::getSingleton().getByName("YonderDistantForest").get() != retainedTexture)
        throw std::runtime_error("Chunk streaming reallocated the density texture");
    distant.treeOccupancy.clear(); // Missing/empty occupancy must not leave a stale forest.
    world.applyDistant(distant);
    for (int i = 0; i < 8; ++i) world.tick(0.f);
    const auto emptyBase = frame("YonderTerrainSplat", "yonder-distant-empty-baseline.png");
    const auto emptyForest = frame("YonderTerrainDistant", "yonder-distant-empty.png");
    size_t changed = 0;
    for (size_t i = 0; i < emptyBase.size(); ++i) changed += std::abs(int(emptyBase[i]) - int(emptyForest[i])) > 2;
    if (changed > emptyBase.size() / 1000)
        throw std::runtime_error("Empty occupancy changed distant ground shading");
    world.applySnapshot(snapshot);
    if (Ogre::TextureManager::getSingleton().resourceExists("YonderDistantForest"))
        throw std::runtime_error("Zone reset retained the forest density texture");
    std::cout << "DISTANT forest changed_pixels=" << darker << " triangles=" << triangles
              << " batches=" << batches << " density, mipmaps, clearings, empty occupancy and reset PASS\n";
    std::cout << "DISTANT coarse mesh, shader, and streaming checks passed\n";
}
