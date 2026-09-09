#pragma once

// Exercise the real climate -> material -> draw path, including reflected draws.
// A setter-only test misses Ogre auto constants overwriting uniforms at render time.
inline void checkAtmosphere(yonder::WorldView& world, Ogre::SceneManager* scene,
                            Ogre::Camera* camera, Ogre::SceneNode* view,
                            Ogre::RenderWindow* window, Ogre::Root* root) {
    yonder::ZoneSnapshot snapshot;
    snapshot.width = 192;
    snapshot.height = 256;
    snapshot.waterHeight = 0;
    world.applySnapshot(snapshot);
    auto height = [](float x, float y) {
        const float bank = std::max(0.f, std::abs(x - 96.f) - 20.f);
        const float ridge = std::max(0.f, y - 145.f);
        return -8.f + bank * 0.7f + ridge * (0.8f + 0.4f * std::sin(x * 0.075f));
    };
    uint32_t id = 1;
    for (int cy = 0; cy < 8; ++cy) {
        for (int cx = 0; cx < 6; ++cx) {
            yonder::ChunkData chunk;
            chunk.x = cx; chunk.y = cy;
            chunk.tileW = chunk.tileH = 32;
            for (int y = 0; y <= 32; ++y) {
                for (int x = 0; x <= 32; ++x) {
                    const float h = height(float(cx * 32 + x), float(cy * 32 + y));
                    chunk.corners.push_back({int32_t(h / yonder::kMetresPerStep), h < 3.f ? yonder::Material::Sand :
                        (h > 55.f ? yonder::Material::Rock : yonder::Material::Grass)});
                }
            }
            for (int y = 3; y < 32; y += 9) {
                for (int x = 3; x < 32; x += 9) {
                    const int tx = cx * 32 + x, ty = cy * 32 + y;
                    if (height(float(tx), float(ty)) < 4.f || ty > 170) continue;
                    yonder::WorldTree tree;
                    tree.id = id++; tree.tileX = tx; tree.tileY = ty;
                    tree.yaw = uint8_t(tree.id * 73); tree.scale = 120;
                    chunk.trees.push_back(tree);
                }
            }
            world.applyChunk(chunk);
        }
    }
    world.cameraPivot()->setPosition(world.playerOgrePos(96.f, 24.f, 5.f));
    view->pitch(Ogre::Degree(6));
    // Drain streamed foliage work so every capture has the same tree LODs.
    for (int i = 0; i < 60; ++i) world.tick(0.f);
    struct Case { const char* name; float hour; uint32_t day; yonder::WeatherKind kind; uint8_t intensity; };
    const Case cases[] = {
        {"clear-day", 12.f, 12, yonder::WeatherKind::Fog, 0},
        {"clear-night", 0.f, 0, yonder::WeatherKind::Fog, 0},
        {"moonlit-night", 0.f, 12, yonder::WeatherKind::Fog, 0},
        {"sunset", 18.f, 12, yonder::WeatherKind::Fog, 0},
        {"fog-day", 12.f, 12, yonder::WeatherKind::Fog, 180},
        {"fog-night", 0.f, 0, yonder::WeatherKind::Fog, 180},
        {"rain-day", 12.f, 12, yonder::WeatherKind::Rain, 220},
        {"rain-night", 0.f, 0, yonder::WeatherKind::Rain, 220},
        {"wind-day", 12.f, 12, yonder::WeatherKind::Wind, 255},
        {"rain-5", 12.f, 12, yonder::WeatherKind::Rain, 5},
        {"rain-100", 12.f, 12, yonder::WeatherKind::Rain, 100},
        {"fog-5", 12.f, 12, yonder::WeatherKind::Fog, 5},
        {"fog-100", 12.f, 12, yonder::WeatherKind::Fog, 100},
        {"wind-5", 12.f, 12, yonder::WeatherKind::Wind, 5},
        {"wind-100", 12.f, 12, yonder::WeatherKind::Wind, 100},
        {"clear-again", 12.f, 12, yonder::WeatherKind::Fog, 0},
    };
    int failures = 0;
    float clearDensity = 0.f;
    float lowDensity = 0.f;
    for (const auto& c : cases) {
        yonder::Climate climate;
        climate.calendarDay = c.day;
        climate.timeOfDayMs = uint32_t(c.hour / 24.f * float(climate.dayLengthMs));
        if (c.intensity)
            climate.systems.push_back({c.kind, c.intensity, 96.f, 24.f, 10000.f, 0.f, 0.f});
        world.applyClimate(climate);
        for (int i = 0; i < 4; ++i) {
            world.tick(1.f / 60.f);
            world.updateReflection(camera);
            window->getViewport(0)->setBackgroundColour(world.horizonColour());
            root->renderOneFrame();
        }
        window->writeContentsToFile((std::filesystem::temp_directory_path() /
            (std::string("yonder-atmosphere-") + c.name + ".png")).string());
        auto require = [&](bool ok, const std::string& why) {
            if (!ok) { ++failures; std::cerr << "ATMOSPHERE " << c.name << ": " << why << '\n'; }
        };
        auto& mm = Ogre::MaterialManager::getSingleton();
        // Include every loaded shader material, not just the currently visible LOD.
        auto materials = mm.getResourceIterator();
        unsigned checked = 0;
        while (materials.hasMoreElements()) {
            auto mat = Ogre::static_pointer_cast<Ogre::Material>(materials.getNext());
            if (!mat->getNumTechniques()) continue;
            auto* pass = mat->getTechnique(0)->getPass(0);
            if (!pass->hasFragmentProgram()) continue;
            auto params = pass->getFragmentProgramParameters();
            const auto* def = params->_findNamedConstantDefinition("fogParams", false);
            if (!def) continue;
            ++checked;
            require(!params->findAutoConstantEntry("fogColour") &&
                    !params->findAutoConstantEntry("fogParams"),
                    mat->getName() + " climate uniforms are bound to Ogre auto constants");
            const float* values = params->getFloatPointer(def->physicalIndex);
            require(std::abs(values[0] - scene->getFogDensity()) < 1e-6f,
                    mat->getName() + " density was overwritten during rendering");
            require(values[1] > 0.f && values[1] < 1.f && values[2] >= 0.f && values[2] <= 1.f,
                    mat->getName() + " has invalid height fog parameters");
            def = params->_findNamedConstantDefinition("fogColour", false);
            require(def != nullptr, mat->getName() + " is missing fog colour");
            if (!def) continue;
            values = params->getFloatPointer(def->physicalIndex);
            const auto colour = world.horizonColour();
            require(std::abs(values[0] - colour.r) < 1e-6f &&
                    std::abs(values[1] - colour.g) < 1e-6f &&
                    std::abs(values[2] - colour.b) < 1e-6f,
                    mat->getName() + " fog colour differs from the sky after rendering");
        }
        require(checked >= 10, "too few shader materials exercised");
        const float density = scene->getFogDensity();
        if (!c.intensity) {
            if (!clearDensity) clearDensity = density;
            require(std::abs(density - clearDensity) < 1e-6f, "clear air density changes with time of day");
            require(1.f - std::exp(-1000.f * 1000.f * density * density) < 0.15f,
                    "clear weather obscures more than 15% of a view at 1 km");
        } else if (c.intensity >= 100 && c.kind != yonder::WeatherKind::Wind) {
            require(density > clearDensity * 5.f, "wet weather does not reduce visibility");
        }
        // Verify the intensity survives climate sampling and reaches the sky,
        // as well as changing surface visibility between the reported levels.
        auto skyParams = mm.getByName("YonderSky")->getTechnique(0)->getPass(0)
            ->getFragmentProgramParameters();
        const auto* weatherDef = skyParams->_findNamedConstantDefinition("weather", false);
        require(weatherDef != nullptr, "sky is missing weather parameters");
        if (weatherDef) {
            const float* weather = skyParams->getFloatPointer(weatherDef->physicalIndex);
            const int channel = int(c.kind) - 1;
            require(std::abs(weather[channel] - float(c.intensity) / 255.f) < 1e-6f,
                    "weather intensity differs from the requested value");
        }
        if (c.intensity == 5) lowDensity = density;
        if (c.intensity == 100)
            require(density - clearDensity > (lowDensity - clearDensity) * 10.f,
                    "levels 5 and 100 do not produce distinct extinction");
        if (c.hour == 0.f && c.day == 0) {
            const auto h = world.horizonColour();
            require(std::max({h.r, h.g, h.b}) < 0.025f, "unlit night fog glows");
        }
        std::cout << "ATMOSPHERE " << c.name << " materials=" << checked << " density=" << density << '\n';
    }
    if (failures) throw std::runtime_error(std::to_string(failures) + " atmosphere checks failed");
    std::cout << "ATMOSPHERE all day/night, weather, and rendered material checks passed\n";
}
