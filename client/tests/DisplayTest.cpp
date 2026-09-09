#include "ClientApp.h"
#include <OgreCompositorManager.h>
#include <OgreCompositorChain.h>
#include <OgreCompositorInstance.h>
#include <OgreHardwarePixelBuffer.h>
#include <OgreOverlaySystem.h>
#include <OgreRectangle2D.h>
#include <SDL.h>
#include <algorithm>
#include <chrono>
#include <filesystem>
#include <iostream>
#include <fstream>
#include <stdexcept>

static void require(bool ok, const char* message) {
    if (!ok) throw std::runtime_error(message);
}

// Exercise the actual client/HUD without a server or the user's saved settings.
class DisplayApp : public ClientApp {
    std::string plugins_;
    bool standard_;
public:
    explicit DisplayApp(std::string plugins, bool standard) : ClientApp("127.0.0.1", 1, "", "", false), plugins_(std::move(plugins)), standard_(standard) {}
    void createRoot() override {
        mRoot = OGRE_NEW Ogre::Root("", "", (std::filesystem::temp_directory_path() / "yonder-display.log").string());
        mRoot->loadPlugin(plugins_ + "/RenderSystem_GL3Plus");
        mRoot->loadPlugin(plugins_ + "/Codec_STBI");
        mOverlaySystem = OGRE_NEW Ogre::OverlaySystem();
    }
    bool oneTimeConfig() override {
        if (!ClientApp::oneTimeConfig()) return false;
        mRoot->getRenderSystem()->setConfigOption("VSync", "No");
#ifdef __APPLE__
        if (standard_) mRoot->getRenderSystem()->setConfigOption("Content Scaling Factor", "1.0");
#endif
        return true;
    }
    void locateResources() override {
        auto& resources = Ogre::ResourceGroupManager::getSingleton();
        for (const auto& path : {std::string(OGRE_MEDIA_DIR "/Main"),
                std::string(OGRE_MEDIA_DIR "/RTShaderLib"), std::string(YONDER_ASSET_DIR)})
            resources.addResourceLocation(path, "FileSystem", Ogre::RGN_DEFAULT);
    }
    bool frameStarted(const Ogre::FrameEvent& event) override {
        if (!ClientApp::frameStarted(event)) return false;
        // Alternating single-pixel UI stripes must survive at native resolution.
        auto* draw = ImGui::GetForegroundDrawList();
        for (int x = 30; x < 94; ++x)
            draw->AddRectFilled(ImVec2(float(x), 70), ImVec2(float(x + 1), 90),
                x % 2 ? IM_COL32_WHITE : IM_COL32_BLACK);
        return true;
    }
    void resizeLogical(unsigned width, unsigned height) {
        SDL_SetWindowSize(mWindows.front().native, width, height);
        getRenderWindow()->windowMovedOrResized();
        windowResized(getRenderWindow());
    }
    void moveMouse(int x, int y) {
        OgreBites::Event event{};
        event.type = OgreBites::MOUSEMOTION;
        event.motion.x = x; event.motion.y = y;
        _fireInputEvent(event, SDL_GetWindowID(mWindows.front().native));
    }
};

struct ClientDisplayCheck {
    static void prepare(DisplayApp& app) {
        app.uiScale_ = 1.f;
        app.applyUiScale();
        app.loginVisible_ = false;
        app.invVisible_ = true;
        app.skillsVisible_ = true;
        app.localX_ = 48.f; app.localY_ = 28.f;
        yonder::ZoneSnapshot snapshot;
        snapshot.width = snapshot.height = 96;
        snapshot.waterHeight = -100;
        app.world_.applySnapshot(snapshot);
        yonder::EntityId id = 1;
        for (int cy = 0; cy < 3; ++cy) for (int cx = 0; cx < 3; ++cx) {
            yonder::ChunkData chunk;
            chunk.x = cx; chunk.y = cy; chunk.tileW = chunk.tileH = 32;
            chunk.corners.assign(33 * 33, {0, yonder::Material::Grass});
            for (int y = 0; y < 32; ++y) for (int x = 0; x < 32; ++x) {
                yonder::WorldTree tree;
                tree.id = id++; tree.tileX = cx * 32 + x; tree.tileY = cy * 32 + y;
                tree.yaw = uint8_t(tree.id * 73); tree.scale = uint8_t(100 + tree.id % 55);
                chunk.trees.push_back(tree);
            }
            app.world_.applyChunk(chunk);
        }
        app.world_.cameraPivot()->setPosition(app.world_.playerOgrePos(48, 28, 1.7f));
        // Different sky and ground colours make upside-down/empty blits apparent.
        app.vp_->setBackgroundColour(app.world_.horizonColour());
    }
    static void frame(DisplayApp& app) {
        app.pollEvents();
        app.world_.tick(1.f / 60.f);
        app.tickPost();
        require(app.getRoot()->renderOneFrame(), "Display frame failed");
    }
    static void verify(DisplayApp& app) {
        auto* window = app.getRenderWindow();
        const float dpi = window->getViewPointToPixelScale();
        const unsigned width = window->getWidth(), height = window->getHeight();
        auto* instance = Ogre::CompositorManager::getSingleton().getCompositorChain(app.vp_)
            ->getCompositor("Yonder/SceneScale");
        if (dpi > 1.f) {
            require(instance && instance->getEnabled(), "Retina scene compositor is disabled");
            const auto& texture = instance->getTextureInstance("scene", 0);
            require(texture->getWidth() == unsigned(width / dpi) &&
                    texture->getHeight() == unsigned(height / dpi), "World is rendering at Retina resolution");
            require(texture->getFSAA() == window->getFSAA(), "World lost MSAA");
            require(!instance->getRenderTarget("scene")->getViewport(0)->getOverlaysEnabled(),
                    "UI is being rendered into the low-resolution world");
            std::cout << "DISPLAY scene=" << texture->getWidth() << "x" << texture->getHeight()
                      << " ui=" << width << "x" << height << " msaa=" << texture->getFSAA() << '\n';
        }
        require(std::abs(ImGui::GetIO().FontDefault->FontSize * ImGui::GetIO().FontGlobalScale - 13.f * dpi) < .1f,
                "UI font size changed in logical window units");
        auto reflection = Ogre::TextureManager::getSingleton().getByName("YonderReflect");
        require(reflection->getWidth() == std::max(256u, unsigned(width / dpi) / 2),
                "Reflection follows the Retina UI instead of world resolution");
        app.moveMouse(100, 120);
        require(app.mouseX_ == int(100 * dpi) && app.mouseY_ == int(120 * dpi),
                "Picking coordinates do not match the native viewport");
        frame(app);
        require(std::abs(ImGui::GetIO().MousePos.x - app.mouseX_) < .1f &&
                std::abs(ImGui::GetIO().MousePos.y - app.mouseY_) < .1f,
                "UI and world mouse coordinates disagree");
        Ogre::Image image;
        image.create(Ogre::PF_BYTE_RGBA, width, height);
        window->copyContentsToMemory(Ogre::Box(0, 0, width, height), image.getPixelBox());
        for (unsigned x = 32; x < 92; ++x) {
            const auto pixel = image.getColourAt(x, 80, 0);
            require(x % 2 ? pixel.r > .95f : pixel.r < .05f,
                    "Native single-pixel UI stripes were blurred or scaled");
        }
        image.save((std::filesystem::temp_directory_path() / "yonder-display.png").string());
    }
    static void checkSceneCopy(DisplayApp& app) {
        app.world_.ensurePostMaterials();
        auto material = Ogre::MaterialManager::getSingleton().getByName("Yonder/Upscale")->clone("DisplayMarker");
        auto texture = Ogre::TextureManager::getSingleton().createManual("DisplayMarkerTex", Ogre::RGN_DEFAULT,
            Ogre::TEX_TYPE_2D, 2, 2, 0, Ogre::PF_BYTE_RGBA);
        uint8_t pixels[] = {64,32,0,255, 0,128,32,255, 32,0,192,255, 192,128,64,255};
        texture->getBuffer()->blitFromMemory(Ogre::PixelBox(2, 2, 1, Ogre::PF_BYTE_RGBA, pixels));
        auto* unit = material->getTechnique(0)->getPass(0)->getTextureUnitState(0);
        unit->setTexture(texture);
        unit->setTextureFiltering(Ogre::TFO_NONE);
        Ogre::Rectangle2D marker(true);
        marker.setCorners(-.2f, .5f, .2f, -.5f);
        marker.setBoundingBox(Ogre::AxisAlignedBox::BOX_INFINITE);
        marker.setCastShadows(false);
        marker.setMaterial(material);
        marker.setRenderQueueGroup(Ogre::RENDER_QUEUE_OVERLAY - 1);
        auto* node = app.scn_->getRootSceneNode()->createChildSceneNode();
        node->attachObject(&marker);
        unsigned captureIndex = 0;
        auto capture = [&] {
            for (int i = 0; i < 3; ++i) frame(app);
            auto* window = app.getRenderWindow();
            Ogre::Image image;
            image.create(Ogre::PF_BYTE_RGBA, window->getWidth(), window->getHeight());
            window->copyContentsToMemory(Ogre::Box(0, 0, window->getWidth(), window->getHeight()), image.getPixelBox());
            image.save((std::filesystem::temp_directory_path() / (captureIndex++ ? "yonder-copy-scaled.png" : "yonder-copy-direct.png")).string());
            std::vector<Ogre::ColourValue> samples;
            for (float y : {.35f, .65f}) for (float x : {.45f, .55f})
                samples.push_back(image.getColourAt(unsigned(x * image.getWidth()), unsigned(y * image.getHeight()), 0));
            return samples;
        };
        require(app.world_.setupSceneScaling(app.vp_, 1.f), "Could not disable scene scaling");
        auto direct = capture();
        require(app.world_.setupSceneScaling(app.vp_, 1.f / app.displayScale_), "Could not re-enable scene scaling");
        auto scaled = capture();
        for (size_t i = 0; i < direct.size(); ++i)
            std::cout << "DISPLAY copy sample=" << i << " direct=" << direct[i] << " scaled=" << scaled[i] << "\n";
        for (size_t i = 0; i < direct.size(); ++i)
            for (int c = 0; c < 3; ++c)
                require(std::abs(direct[i][c] - scaled[i][c]) < .025f,
                        "Scene upscale changed orientation, colour or gamma");
        require(std::abs(direct[0].r - direct[1].r) > .15f && std::abs(direct[0].b - direct[2].b) > .15f,
                "Scene copy calibration marker was not visible");
        node->detachObject(&marker);
        app.scn_->destroySceneNode(node);
        Ogre::MaterialManager::getSingleton().remove("DisplayMarker");
        Ogre::TextureManager::getSingleton().remove("DisplayMarkerTex");
        std::cout << "DISPLAY world copy orientation and sRGB match native rendering PASS\n";
    }
    static void run(DisplayApp& app) {
        prepare(app);
        const int dpi = int(app.displayScale_);
        const std::string expected = "Pos=" + std::to_string(100 * dpi) + "," + std::to_string(120 * dpi) +
            "\nSize=" + std::to_string(300 * dpi) + "," + std::to_string(200 * dpi);
        require(std::string(ImGui::SaveIniSettingsToMemory()).find(expected) != std::string::npos,
                "Saved window layout did not migrate to native display density");
        for (int i = 0; i < 45; ++i) frame(app);
        // ImGui falls back to the first atlas font when FontDefault is unset.
        ImGui::GetIO().FontDefault = ImGui::GetIO().Fonts->Fonts.front();
        verify(app);
        checkSceneCopy(app);
        for (int i = 0; i < 10; ++i) frame(app);
        std::vector<double> times;
        for (int i = 0; i < 240; ++i) {
            auto start = std::chrono::steady_clock::now();
            frame(app);
            times.push_back(std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count());
        }
        std::sort(times.begin(), times.end());
        double total = 0; for (double time : times) total += time;
        std::cout << "DISPLAY forest_with_hud mean_ms=" << total / times.size()
                  << " p95_ms=" << times[times.size() * 95 / 100] << " max_ms=" << times.back() << '\n';
        for (unsigned width : {960u, 800u, 1280u}) {
            app.resizeLogical(width, width * 9 / 16);
            for (int i = 0; i < 5; ++i) frame(app);
            verify(app);
        }
        std::cout << "DISPLAY native UI, scene resolution, input, MSAA and repeated resize PASS\n";
    }
};

int main(int argc, char** argv) {
    if (argc < 2 || argc > 3) return 1;
    try {
        std::filesystem::create_directories("display-test-config");
        std::ofstream("display-test-config/settings.cfg") << "ui_scale 1\nui_display_scale 1\n";
        std::ofstream("display-test-config/imgui.ini") << "[Window][LayoutProbe]\nPos=100,120\nSize=300,200\nCollapsed=0\n";
        DisplayApp app(argv[1], argc == 3 && std::string(argv[2]) == "--standard");
        app.initApp();
        ClientDisplayCheck::run(app);
        app.closeApp();
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n'; return 1;
    }
}
