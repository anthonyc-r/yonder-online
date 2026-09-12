#pragma once

inline void checkTreeCards(yonder::WorldView& world, Ogre::SceneManager* scene,
                           Ogre::Camera* camera, Ogre::SceneNode* view,
                           Ogre::RenderWindow* window, Ogre::Root* root) {
    yonder::ZoneSnapshot snapshot;
    snapshot.width = snapshot.height = 160;
    snapshot.waterHeight = -20;
    world.applySnapshot(snapshot);
    auto baked = Ogre::TextureManager::getSingleton().getByName("YonderPineCardBaked");
    if (!baked || baked->getNumMipmaps() < 6)
        throw std::runtime_error("Pine billboard was not baked with mipmaps");
    float baseCoverage = 0.f;
    for (unsigned level = 0; level <= 6; ++level) {
        auto buffer = baked->getBuffer(0, level);
        std::vector<uint8_t> pixels(buffer->getWidth() * buffer->getHeight() * 4);
        buffer->blitToMemory(Ogre::PixelBox(buffer->getWidth(), buffer->getHeight(), 1,
            Ogre::PF_BYTE_RGBA, pixels.data()));
        size_t visible = 0;
        for (size_t i = 3; i < pixels.size(); i += 4) visible += pixels[i] >= 77;
        const float coverage = float(visible) / float(pixels.size() / 4);
        if (!level) baseCoverage = coverage;
        if (baseCoverage < 0.02f || baseCoverage > 0.65f || std::abs(coverage - baseCoverage) > 0.04f)
            throw std::runtime_error("Pine needles disappear or fill the card in mipmaps");
        std::cout << "TREE_CARD mip=" << level << " coverage=" << coverage << '\n';
    }
    for (int cy = 1; cy <= 3; ++cy) {
        for (int cx = 1; cx <= 3; ++cx) {
            yonder::ChunkData chunk;
            chunk.x = cx; chunk.y = cy;
            chunk.tileW = chunk.tileH = 32;
            chunk.corners.assign(33 * 33, {0, yonder::Material::Grass});
            if (cx == 2 && cy == 2) {
                for (int i = 0; i < 3; ++i) {
                    yonder::WorldTree tree;
                    tree.id = i + 1; tree.tileX = 68 + i * 12; tree.tileY = 80;
                    tree.yaw = uint8_t(i * 73); tree.scale = 128;
                    chunk.trees.push_back(tree);
                }
            }
            world.applyChunk(chunk);
        }
    }
    camera->setFOVy(Ogre::Degree(40));
    auto capture = [&](const char* name, float radius, float angle, float hour) {
        const float a = angle * Ogre::Math::PI / 180.f;
        world.cameraPivot()->setPosition(world.playerOgrePos(
            80.f + radius * std::sin(a), 80.f - radius * std::cos(a), 4.f));
        view->setOrientation(Ogre::Quaternion::IDENTITY);
        view->yaw(Ogre::Degree(angle));
        view->pitch(Ogre::Degree(4));
        yonder::Climate climate;
        climate.calendarDay = 12;
        climate.timeOfDayMs = uint32_t(hour / 24.f * climate.dayLengthMs);
        world.applyClimate(climate);
        for (int i = 0; i < 30; ++i) {
            world.tick(1.f / 60.f);
            world.updateReflection(camera);
            window->getViewport(0)->setBackgroundColour(world.horizonColour());
            root->renderOneFrame();
        }
        auto material = Ogre::MaterialManager::getSingleton().getByName("YonderSpritePine");
        if (!material || !material->getTechnique(0)->isSupported())
            throw std::runtime_error("Pine billboard material is unsupported");
        float trunkLuminance = 0.f;
        if (hour == 12.f) {
            Ogre::Image frame;
            frame.create(Ogre::PF_BYTE_RGBA, window->getWidth(), window->getHeight());
            window->copyContentsToMemory(Ogre::Box(0, 0, window->getWidth(), window->getHeight()),
                frame.getPixelBox());
            size_t needles = 0;
            // This band contains crowns against the sky, above all ground.
            for (unsigned y = window->getHeight() * 0.40f; y < window->getHeight() * 0.60f; ++y)
                for (unsigned x = 0; x < window->getWidth(); ++x) {
                    const auto c = frame.getColourAt(x, y, 0);
                    needles += c.g > c.b * 1.2f && c.b < 0.35f;
                }
            if (needles < window->getWidth() * window->getHeight() / 1000)
                throw std::runtime_error("Pine crowns disappeared from a rendered view");
            if (angle == 0.f) {
                // Compare exposed bark on the central tree, excluding grass and
                // foliage. Project a fixed trunk-height band at either distance.
                const auto vp = camera->getProjectionMatrix() * camera->getViewMatrix();
                const auto bottom = vp * world.playerOgrePos(78.f, 80.f, 1.f);
                const auto top = vp * world.playerOgrePos(82.f, 80.f, 5.f);
                const int x0 = std::max(0, int((bottom.x * 0.5f + 0.5f) * frame.getWidth()));
                const int x1 = std::min(int(frame.getWidth()), int((top.x * 0.5f + 0.5f) * frame.getWidth()));
                const int y0 = std::max(0, int((0.5f - top.y * 0.5f) * frame.getHeight()));
                const int y1 = std::min(int(frame.getHeight()), int((0.5f - bottom.y * 0.5f) * frame.getHeight()));
                size_t barkPixels = 0;
                for (int y = y0; y < y1; ++y) for (int x = x0; x < x1; ++x) {
                    const auto c = frame.getColourAt(x, y, 0);
                    if (c.r > c.g * 1.1f && c.g > c.b * 1.1f) {
                        trunkLuminance += c.r * 0.2126f + c.g * 0.7152f + c.b * 0.0722f;
                        ++barkPixels;
                    }
                }
                if (barkPixels) trunkLuminance /= float(barkPixels);
            }
        }
        window->writeContentsToFile((std::filesystem::temp_directory_path() /
            (std::string("yonder-tree-card-") + name + ".png")).string());
        std::cout << "TREE_CARD " << name << " triangles=" << window->getStatistics().triangleCount
                  << " bark_luminance=" << trunkLuminance << '\n';
        return trunkLuminance;
    };
    capture("front", 56.f, 0.f, 12.f);
    capture("diagonal", 56.f, 45.f, 12.f);
    capture("side", 56.f, 90.f, 12.f);
    capture("mesh", 36.f / yonder::kTileMetres, 0.f, 12.f);
    const float meshBark = capture("transition-mesh", 78.f / yonder::kTileMetres, 0.f, 12.f);
    const float cardBark = capture("transition", 92.f / yonder::kTileMetres, 0.f, 12.f);
    // Allow mesh-normal, mip filtering and fog differences; reject the old
    // greater-than-twofold jump caused by skyward normals and added backlight.
    if (meshBark <= 0.f || cardBark <= 0.f || cardBark > meshBark * 1.5f)
        throw std::runtime_error("Pine billboard bark becomes brighter at the mesh/card transition");
    capture("night", 56.f, 0.f, 0.f);
    yonder::DistantTerrain distant;
    distant.samplesX = distant.samplesY = 11;
    distant.corners.assign(121, {0, yonder::Material::Grass});
    distant.treeOccupancy.assign(121, 0);
    distant.treeOccupancy[8 * 11 + 5] = 4;
    world.applyDistant(distant);
    capture("distant", 70.f, 0.f, 12.f);
    auto* farTrees = scene->getManualObject("trees_distant");
    if (!farTrees || farTrees->getNumSections() == 0)
        throw std::runtime_error("Distant occupancy did not produce pine billboards");
    std::cout << "TREE_CARD view angles, mesh/card brightness, and night captures passed\n";
}
