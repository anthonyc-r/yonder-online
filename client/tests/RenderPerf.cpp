#include "WorldView.h"
#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <iostream>
#include <limits>
#include <map>
#include <fstream>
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
            const bool plantCloseup = std::getenv("YONDER_PERF_PLANTS") != nullptr;
            const bool groundCloseup = std::getenv("YONDER_PERF_GROUND") != nullptr;
            const bool waterCloseup = std::getenv("YONDER_PERF_WATER") != nullptr;
            const bool biome = std::getenv("YONDER_PERF_BIOME") != nullptr || waterCloseup || groundCloseup;
            ZoneSnapshot snapshot;
            snapshot.width = snapshot.height = 512;
            snapshot.chunkSize = 32;
            snapshot.waterHeight = biome ? -3 : -100;
            world.applySnapshot(snapshot);
            for (uint16_t y = 4; y < 12; ++y)
                for (uint16_t x = 4; x < 12; ++x) {
                    ChunkData chunk;
                    chunk.x = x;
                    chunk.y = y;
                    chunk.tileW = chunk.tileH = 32;
                    chunk.corners.resize(33 * 33, {0, Material::Grass});
                    if (biome)
                        for (int cy = 0; cy <= 32; ++cy)
                            for (int cx = 0; cx <= 32; ++cx) {
                                int tx = x * 32 + cx, ty = y * 32 + cy;
                                auto &corner = chunk.corners[cy * 33 + cx];
                                corner.material = tx < 256   ? Material::Grass
                                                  : tx < 258 ? Material::Dirt
                                                             : Material::Sand;
                                corner.height = tx >= 261 ? -18 : tx >= 260 ? -4 : 0;
                                if (ty >= 258 && tx < 256)
                                    corner.material = Material::Peat;
                            }
                    world.applyChunk(chunk);
                }
            uint32_t random = 12345;
            auto next = [&] {
                random = random * 1664525u + 1013904223u;
                return random;
            };
            std::vector<WorldTree> pendingTrees;
            uint64_t highlightedTree = 0;
            float highlightDistance = std::numeric_limits<float>::max();
            const char *streamingOption = std::getenv("YONDER_PERF_STREAMING");
            const bool streaming = streamingOption != nullptr;
            const bool coldStreaming = streaming && std::string(streamingOption) == "cold";
            const size_t pageSize = coldStreaming ? 512 : 128;
            for (uint32_t i = 0; i < treeCount; ++i) {
                WorldTree tree;
                tree.id = i + 1;
                tree.tileX = (next() >> 16) % 512;
                tree.tileY = (next() >> 16) % 512;
                tree.ox = (next() >> 16) / 65536.f;
                tree.oy = (next() >> 16) / 65536.f;
                tree.yaw = next() >> 24;
                tree.scale = 100 + (next() >> 24) % 70;
                const float distance = std::hypot(tree.tileX + tree.ox - 256, tree.tileY + tree.oy - 260);
                if (distance < highlightDistance) {
                    highlightDistance = distance;
                    highlightedTree = tree.id;
                }
                if (streaming && i >= treeCount - (coldStreaming ? treeCount : std::min(treeCount, 25600u)))
                    pendingTrees.push_back(tree);
                else
                    world.spawnTree(tree);
            }
            std::stable_sort(pendingTrees.begin(), pendingTrees.end(), [coldStreaming](const auto &a, const auto &b) {
                if (coldStreaming) {
                    auto distance = [](const auto &tree) {
                        int x = int(tree.tileX / 32) - 8, y = int(tree.tileY / 32) - 8;
                        return x * x + y * y;
                    };
                    if (distance(a) != distance(b))
                        return distance(a) < distance(b);
                }
                return std::make_pair(a.tileX / 32, a.tileY / 32) < std::make_pair(b.tileX / 32, b.tileY / 32);
            });
            Climate climate;
            climate.timeOfDayMs = climate.dayLengthMs / 2;
            if (const char *hour = std::getenv("YONDER_PERF_HOUR"))
                climate.timeOfDayMs = uint32_t(std::clamp(std::atof(hour), 0., 23.999) / 24 * climate.dayLengthMs);
            if (const char *day = std::getenv("YONDER_PERF_MOON_DAY"))
                climate.calendarDay = uint32_t(std::max(0, std::atoi(day)));
            for (const auto &[name, kind] :
                 {std::pair{"YONDER_PERF_RAIN", WeatherKind::Rain}, std::pair{"YONDER_PERF_FOG", WeatherKind::Fog}})
                if (const char *intensity = std::getenv(name)) {
                    WeatherSystem weather;
                    weather.kind = kind;
                    weather.x = weather.y = 256;
                    weather.radius = 10000;
                    weather.intensity = uint8_t(std::clamp(std::atoi(intensity), 0, 255));
                    climate.systems.push_back(weather);
                }
            world.applyClimate(climate);
            if (std::getenv("YONDER_PERF_TORCH"))
                world.updateLighting(256, 256, 2, 600, 0);
            const bool stumpCloseup = std::getenv("YONDER_PERF_STUMP") != nullptr;
            const bool barkCloseup = std::getenv("YONDER_PERF_BARK") != nullptr || stumpCloseup;
            if (barkCloseup) {
                WorldTree tree;
                tree.id = uint64_t(treeCount) + 1;
                tree.tileX = tree.tileY = 256;
                tree.ox = tree.oy = .5f;
                tree.scale = 128;
                tree.stage = stumpCloseup ? 4 : 0;
                world.spawnTree(tree);
            }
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
            std::ofstream trace;
            if (const char *path = std::getenv("YONDER_PERF_TRACE")) {
                trace.open(path);
                trace
                    << "frame,cpu_ms,prepare_ms,gpu_shadows_ms,gpu_opaque_ms,gpu_cull_ms,gpu_main_ms,shadow_updates\n";
            }
            double extractMs = 0, drawMs = 0, upload = 0;
            double cpuPrepare = 0, packedInstances = 0;
            double gpuShadows = 0, gpuMain = 0, gpuCull = 0, gpuOpaque = 0;
            std::array<double, 3> cascades{};
            std::shared_ptr<graphics::StaticPage> showcase;
            for (int frame = 0; frame < 200; ++frame) {
                SDL_Event event;
                while (SDL_PollEvent(&event)) {
                }
                // Rotate and translate within the same origin cell: culling must stay dynamic.
                camera.yaw = frame * .001f;
                camera.position.x = 1024 + frame * .015;
                if (biome) {
                    camera.position = {1023, 3.5, -1018};
                    camera.yaw = .40f;
                    camera.pitch = -.30f;
                }
                if (plantCloseup) {
                    camera.position = {1024, 1.25, -1021.8};
                    camera.yaw = 0;
                    camera.pitch = -.40f;
                    if (const char *kind = std::getenv("YONDER_PERF_PLANT_KIND")) {
                        int index = std::clamp(std::atoi(kind), 0, 4);
                        camera.position = {1022.8 + index * .65, .72, -1023.1};
                        camera.pitch = -.43f;
                    }
                }
                if (groundCloseup) {
                    camera.position = {1029, .8, -1023};
                    camera.yaw = -.65f;
                    camera.pitch = -.43f;
                }
                if (waterCloseup) {
                    camera.position = {1039, 1.25, -1024};
                    camera.yaw = 1.1f;
                    camera.pitch = -.16f;
                }
                if (barkCloseup) {
                    camera.position = {1026.05 + frame * .0005, 1.5, -1024.7};
                    camera.yaw = camera.pitch = 0;
                    if (stumpCloseup) {
                        camera.position = {1026, 1.05, -1025.25};
                        camera.pitch = -.78f;
                    }
                }
                if (const char *yaw = std::getenv("YONDER_PERF_YAW"))
                    camera.yaw = std::atof(yaw);
                if (const char *pitch = std::getenv("YONDER_PERF_PITCH"))
                    camera.pitch = std::atof(pitch);
                auto start = Clock::now();
                if (streaming) {
                    const size_t end = std::min(pendingTrees.size(), size_t(frame + 1) * pageSize);
                    for (size_t i = size_t(frame) * pageSize; i < end; ++i)
                        world.spawnTree(pendingTrees[i]);
                }
                world.tick(.016f);
                auto scene = world.extract(camera);
                if (plantCloseup) {
                    if (!showcase && frame > 40) {
                        // Use the actual world's resident species, not a separate art-only implementation.
                        std::map<graphics::Id, graphics::Draw> species;
                        for (const auto &page : scene.staticPages)
                            for (const auto &draw : page->draws)
                                if ((draw.flags & graphics::Groundcover) && draw.lodRange.x == 0)
                                    species.emplace(draw.mesh->id, draw);
                        if (species.size() == 5) {
                            showcase = std::make_shared<graphics::StaticPage>();
                            int index = 0;
                            for (auto [id, draw] : species) {
                                draw.position = {1022.8 + index * .65, 0, -1024};
                                draw.rotation = glm::quat(1, 0, 0, 0);
                                draw.scale = glm::vec3(1);
                                draw.color = glm::vec4(1);
                                showcase->draws.push_back(draw);
                                ++index;
                            }
                        }
                    }
                    scene.staticPages.clear();
                    if (showcase)
                        scene.staticPages.push_back(showcase);
                }
                if (std::getenv("YONDER_PERF_HIGHLIGHT"))
                    scene.highlightedObject = highlightedTree;
                scene.occlusion = std::getenv("YONDER_NO_OCCLUSION") == nullptr;
                scene.cacheShadows = std::getenv("YONDER_NO_SHADOW_CACHE") == nullptr;
                auto extracted = Clock::now();
                const char *capture = std::getenv("YONDER_PERF_CAPTURE");
                renderer.draw(scene);
                auto done = Clock::now();
                if (trace) {
                    const auto timing = renderer.stats();
                    trace << frame << ',' << std::chrono::duration<double, std::milli>(done - start).count() << ','
                          << timing.cpuPrepareMs << ',' << timing.gpuShadowsMs << ',' << timing.gpuOpaqueMs << ','
                          << timing.gpuCullMs << ',' << timing.gpuMainMs << ',' << timing.shadowCacheUpdates << '\n';
                }
                if (frame >= (coldStreaming ? 0 : 80)) {
                    extractMs += std::chrono::duration<double, std::milli>(extracted - start).count();
                    drawMs += std::chrono::duration<double, std::milli>(done - extracted).count();
                    elapsed.push_back(std::chrono::duration<double, std::milli>(done - start).count());
                    upload += renderer.stats().uploadedBytes;
                    cpuPrepare += renderer.stats().cpuPrepareMs;
                    packedInstances += renderer.stats().sceneryPackedInstances;
                    gpuShadows += renderer.stats().gpuShadowsMs;
                    gpuMain += renderer.stats().gpuMainMs;
                    gpuOpaque += renderer.stats().gpuOpaqueMs;
                    gpuCull += renderer.stats().gpuCullMs;
                    for (int i = 0; i < 3; ++i)
                        cascades[i] += renderer.stats().gpuCascadeMs[i];
                }
                if (frame == 199 && capture) {
                    renderer.draw(scene, nullptr, capture);
                    if (const char *motion = std::getenv("YONDER_PERF_MOTION"))
                        for (int i = 0; i < 16; ++i) {
                            scene.time += .125f;
                            renderer.draw(scene, nullptr, std::string(motion) + std::to_string(i) + ".bmp");
                        }
                }
            }
            std::sort(elapsed.begin(), elapsed.end());
            auto stats = renderer.stats();
            std::cout << "PERF trees=" << treeCount << " streaming=" << streaming << " cold=" << coldStreaming
                      << " resolution=" << width << 'x' << height << " median_ms=" << elapsed[elapsed.size() / 2]
                      << " p95_ms=" << elapsed[elapsed.size() * 95 / 100]
                      << " extract_ms=" << extractMs / elapsed.size() << " renderer_ms=" << drawMs / elapsed.size()
                      << " prepare_ms=" << cpuPrepare / elapsed.size()
                      << " packed_instances=" << packedInstances / elapsed.size()
                      << " upload_bytes=" << upload / elapsed.size() << " candidates=" << stats.candidates
                      << " triangles=" << stats.visibleTriangles << " visible=" << stats.visible
                      << " validation_errors=" << renderer.validationErrors() << '\n';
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
