#include "WorldView.h"
#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <algorithm>
#include <chrono>
#include <iostream>
#include <thread>
using namespace yonder;
int main(int argc, char **argv) {
    try {
        const unsigned treeCount = argc > 1 ? std::stoul(argv[1]) : 100000;
        SDL_SetMainReady();
        if (SDL_Init(SDL_INIT_VIDEO) || SDL_Vulkan_LoadLibrary(argc > 2 ? argv[2] : nullptr))
            throw std::runtime_error(SDL_GetError());
        auto *window = SDL_CreateWindow("Yonder forest performance", 50, 50, 1280, 800,
                                        SDL_WINDOW_VULKAN | SDL_WINDOW_ALLOW_HIGHDPI);
        if (!window)
            throw std::runtime_error(SDL_GetError());
        {
            graphics::Renderer renderer(window, std::getenv("YONDER_VALIDATE") != nullptr);
            WorldView world;
            world.init();
            ZoneSnapshot snapshot;
            snapshot.width = snapshot.height = 512;
            snapshot.chunkSize = 32;
            snapshot.waterHeight = -100;
            world.applySnapshot(snapshot);
            for (uint16_t y = 4; y < 12; ++y)
                for (uint16_t x = 4; x < 12; ++x) {
                    ChunkData chunk;
                    chunk.x = x;
                    chunk.y = y;
                    chunk.tileW = chunk.tileH = 32;
                    chunk.corners.resize(33 * 33, {0, Material::Grass});
                    world.applyChunk(chunk);
                }
            uint32_t random = 12345;
            auto next = [&] {
                random = random * 1664525u + 1013904223u;
                return random;
            };
            for (uint32_t i = 0; i < treeCount; ++i) {
                WorldTree tree;
                tree.id = i + 1;
                tree.tileX = (next() >> 16) % 512;
                tree.tileY = (next() >> 16) % 512;
                tree.ox = (next() >> 16) / 65536.f;
                tree.oy = (next() >> 16) / 65536.f;
                tree.yaw = next() >> 24;
                tree.scale = 100 + (next() >> 24) % 70;
                world.spawnTree(tree);
            }
            Climate climate;
            climate.timeOfDayMs = climate.dayLengthMs / 2;
            world.applyClimate(climate);
            while (!world.assetsReady()) {
                world.tick(.016f);
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
            }
            graphics::Camera camera;
            camera.position = {1024, 2, -1024};
            camera.pitch = -.05f;
            int width, height;
            SDL_Vulkan_GetDrawableSize(window, &width, &height);
            camera.aspect = float(width) / height;
            using Clock = std::chrono::steady_clock;
            std::vector<double> elapsed;
            double extractMs = 0, drawMs = 0, upload = 0;
            double gpuShadows = 0, gpuMain = 0, gpuCull = 0, gpuOpaque = 0;
            std::array<double, 3> cascades{};
            for (int frame = 0; frame < 200; ++frame) {
                SDL_Event event;
                while (SDL_PollEvent(&event)) {
                }
                // Rotate and translate within the same origin cell: culling must stay dynamic.
                camera.yaw = frame * .001f;
                camera.position.x = 1024 + frame * .015;
                auto start = Clock::now();
                world.tick(.016f);
                auto scene = world.extract(camera);
                scene.occlusion = std::getenv("YONDER_NO_OCCLUSION") == nullptr;
                scene.cacheShadows = std::getenv("YONDER_NO_SHADOW_CACHE") == nullptr;
                auto extracted = Clock::now();
                const char *capture = std::getenv("YONDER_PERF_CAPTURE");
                renderer.draw(scene);
                auto done = Clock::now();
                if (frame >= 80) {
                    extractMs += std::chrono::duration<double, std::milli>(extracted - start).count();
                    drawMs += std::chrono::duration<double, std::milli>(done - extracted).count();
                    elapsed.push_back(std::chrono::duration<double, std::milli>(done - start).count());
                    upload += renderer.stats().uploadedBytes;
                    gpuShadows += renderer.stats().gpuShadowsMs;
                    gpuMain += renderer.stats().gpuMainMs;
                    gpuOpaque += renderer.stats().gpuOpaqueMs;
                    gpuCull += renderer.stats().gpuCullMs;
                    for (int i = 0; i < 3; ++i)
                        cascades[i] += renderer.stats().gpuCascadeMs[i];
                }
                if (frame == 199 && capture)
                    renderer.draw(scene, nullptr, capture);
            }
            std::sort(elapsed.begin(), elapsed.end());
            auto stats = renderer.stats();
            std::cout << "PERF trees=" << treeCount << " resolution=" << width << 'x' << height
                      << " median_ms=" << elapsed[elapsed.size() / 2]
                      << " p95_ms=" << elapsed[elapsed.size() * 95 / 100]
                      << " extract_ms=" << extractMs / elapsed.size() << " renderer_ms=" << drawMs / elapsed.size()
                      << " upload_bytes=" << upload / elapsed.size() << " candidates=" << stats.candidates
                      << " visible=" << stats.visible << " validation_errors=" << renderer.validationErrors() << '\n';
            std::cout << "GPU shadows_ms=" << gpuShadows / elapsed.size() << " main_ms=" << gpuMain / elapsed.size()
                      << " opaque_ms=" << gpuOpaque / elapsed.size() << " cull_ms=" << gpuCull / elapsed.size() << '\n';
            std::cout << "CASCADE ms=" << cascades[0] / elapsed.size() << ',' << cascades[1] / elapsed.size() << ','
                      << cascades[2] / elapsed.size() << '\n';
            if (renderer.validationErrors())
                throw std::runtime_error("GPU validation errors");
        }
        SDL_DestroyWindow(window);
        SDL_Quit();
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
