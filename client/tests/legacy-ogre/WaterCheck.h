#pragma once

// Measure actual framebuffer transmission through the production water shader.
// Black/white backgrounds stand in for contrasting lakebeds; their difference
// isolates transparency from surface lighting, reflections, and water colour.
inline void checkWater(yonder::WorldView& world, Ogre::SceneManager* scene,
                       Ogre::SceneNode* view, Ogre::RenderWindow* window, Ogre::Root* root) {
    scene->getSceneNode("sky")->setVisible(false);
    auto water = Ogre::MaterialManager::getSingleton().getByName("YonderWater");
    auto params = water->getTechnique(0)->getPass(0)->getFragmentProgramParameters();
    params->clearNamedAutoConstant("time");
    params->setNamedConstant("time", 0.f);
    params->setNamedConstant("reflectAmount", 0.f);
    params->setNamedConstant("fogParams", Ogre::Vector4(0.f, 0.048f, 0.f, 0.f));
    params->setNamedConstant("shadowStrength", 0.f);
    auto* sheet = scene->createManualObject("waterTransmissionCheck");
    sheet->setCastShadows(false);
    scene->getRootSceneNode()->attachObject(sheet);
    auto* viewport = window->getViewport(0);
    auto sample = [&](const Ogre::ColourValue& background) {
        viewport->setBackgroundColour(background);
        root->renderOneFrame();
        const unsigned w = window->getWidth(), h = window->getHeight();
        std::vector<uint8_t> pixels(size_t(w) * h * 4);
        const Ogre::PixelBox box(w, h, 1, Ogre::PF_BYTE_RGBA, pixels.data());
        window->copyContentsToMemory(Ogre::Box(0, 0, w, h), box, Ogre::RenderTarget::FB_FRONT);
        float sum = 0.f;
        for (unsigned y = h / 2 - 2; y < h / 2 + 2; ++y)
            for (unsigned x = w / 2 - 2; x < w / 2 + 2; ++x)
                for (unsigned c = 0; c < 3; ++c)
                    sum += pixels[(size_t(y) * w + x) * 4 + c] / 255.f;
        return sum / 48.f;
    };
    int failures = 0;
    for (float angle : {90.f, 20.f}) {
        const float radians = angle * 3.14159265f / 180.f;
        world.cameraPivot()->setPosition(0.f, std::sin(radians) * 10.f, std::cos(radians) * 10.f);
        view->setOrientation(Ogre::Quaternion(Ogre::Degree(-angle), Ogre::Vector3::UNIT_X));
        float previous = 1.f;
        for (float depth : {0.25f, 2.f, 5.f, 15.f, 50.f}) {
            sheet->clear();
            sheet->begin("YonderWater", Ogre::RenderOperation::OT_TRIANGLE_LIST);
            for (const auto& pos : {Ogre::Vector3(-100, 0, -100), Ogre::Vector3(100, 0, -100),
                                   Ogre::Vector3(-100, 0, 100), Ogre::Vector3(100, 0, 100)}) {
                sheet->position(pos);
                sheet->normal(Ogre::Vector3::UNIT_Y);
                sheet->textureCoord(depth, 0.f);
            }
            sheet->triangle(0, 2, 1);
            sheet->triangle(1, 2, 3);
            sheet->end();
            const float dark = sample(Ogre::ColourValue::Black);
            const float bright = sample(Ogre::ColourValue::White);
            const float transmission = bright - dark;
            const bool ok = transmission >= -0.005f && transmission <= previous + 0.005f &&
                (depth > 0.25f || transmission > 0.25f) &&
                (depth < 5.f || transmission < 0.03f) &&
                (depth < 15.f || transmission < 0.005f);
            if (!ok) ++failures;
            std::cout << "WATER angle=" << angle << " depth_m=" << depth
                      << " lakebed_transmission=" << transmission << (ok ? " PASS\n" : " FAIL\n");
            previous = transmission;
        }
    }
    // A constant reflection must stay constant at the texture boundaries.
    // Vary only projected UVs, keeping the water/view/lighting identical so
    // Fresnel and the waves cannot mask a screen-edge reflection fade.
    Ogre::Image reflection;
    reflection.create(Ogre::PF_BYTE_RGB, 2, 2);
    for (unsigned y = 0; y < 2; ++y)
        for (unsigned x = 0; x < 2; ++x)
            reflection.setColourAt(Ogre::ColourValue(0.1f, 0.1f, 0.1f), x, y, 0);
    auto texture = Ogre::TextureManager::getSingleton().loadImage(
        "waterReflectionCheck", Ogre::RGN_DEFAULT, reflection);
    auto* pass = water->getTechnique(0)->getPass(0);
    pass->getTextureUnitState(1)->setTexture(texture);
    params->setNamedConstant("reflectAmount", 1.f);
    params->setNamedConstant("fogColour", Ogre::Vector4(1.f, 1.f, 1.f, 1.f));
    auto vertexParams = pass->getVertexProgramParameters();
    float centre = 0.f;
    for (const auto& uv : {Ogre::Vector2(0.5f, 0.5f), Ogre::Vector2(0.f, 0.5f),
                           Ogre::Vector2(0.01f, 0.5f), Ogre::Vector2(0.99f, 0.5f),
                           Ogre::Vector2(1.f, 0.5f), Ogre::Vector2(0.5f, 0.f),
                           Ogre::Vector2(0.5f, 1.f)}) {
        Ogre::Matrix4 projection = Ogre::Matrix4::ZERO;
        projection[0][3] = uv.x;
        projection[1][3] = uv.y;
        projection[3][3] = 1.f;
        vertexParams->setNamedConstant("reflectViewProj", projection);
        const float value = sample(Ogre::ColourValue::Black);
        if (uv == Ogre::Vector2(0.5f, 0.5f)) centre = value;
        const bool ok = std::abs(value - centre) < 0.005f;
        if (!ok) ++failures;
        std::cout << "WATER reflection_uv=" << uv.x << "," << uv.y
                  << " edge_brightness_delta=" << value - centre << (ok ? " PASS\n" : " FAIL\n");
    }
    scene->destroyManualObject(sheet);
    if (failures) throw std::runtime_error("Water transmission or reflection checks failed");
}
