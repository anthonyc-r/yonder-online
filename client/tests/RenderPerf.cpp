#include "WorldView.h"
#include "AssetPreview.h"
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
        if (std::getenv("YONDER_PERF_1440P")) {
            int pixelsX, pixelsY, windowX, windowY;
            SDL_Vulkan_GetDrawableSize(window, &pixelsX, &pixelsY);
            SDL_GetWindowSize(window, &windowX, &windowY);
            SDL_SetWindowSize(window, int(std::round(2560.0 * windowX / pixelsX)),
                              int(std::round(1440.0 * windowY / pixelsY)));
            SDL_PumpEvents();
        }
        if (std::getenv("YONDER_PERF_FULLSCREEN")) {
            if (SDL_SetWindowFullscreen(window, SDL_WINDOW_FULLSCREEN_DESKTOP))
                throw std::runtime_error(SDL_GetError());
            SDL_PumpEvents();
        }
        {
            graphics::Renderer renderer(window, std::getenv("YONDER_VALIDATE") != nullptr);
            WorldView world;
            world.init();
            const char *crawlerOption = std::getenv("YONDER_PERF_CRAWLERS");
            const char *wildlifeOption = std::getenv("YONDER_PERF_WILDLIFE");
            const bool wildlifeShore = wildlifeOption && std::string(wildlifeOption) == "shore";
            const bool plantCloseup = std::getenv("YONDER_PERF_PLANTS") != nullptr;
            const char *felledOption = std::getenv("YONDER_PERF_FELLED");
            const char *ecologyOption=std::getenv("YONDER_PERF_ECOLOGY");
            uint8_t ecologyMaterial=6;
            const char *densityOption=std::getenv("YONDER_PERF_ECOLOGY_DENSITY");
            const int ecologyDensity=densityOption ? std::stoi(densityOption) : 2;
            if(ecologyDensity<0 || ecologyDensity>2)throw std::runtime_error("Ecological density must be 0, 1 or 2");
            if(ecologyOption && std::string(ecologyOption)!="forest-floor") {
                ecologyMaterial=255;
                for(unsigned i=6;i<terrainMaterialCount;++i)
                    if(std::string(ecologyOption)==terrainTraits[i].texture)ecologyMaterial=uint8_t(i);
                if(ecologyMaterial==255)throw std::runtime_error("Unknown ecological terrain");
            }
            const bool groundCloseup = std::getenv("YONDER_PERF_GROUND") != nullptr || ecologyOption;
            const bool waterCloseup = std::getenv("YONDER_PERF_WATER") != nullptr;
            const char *surfaceCloseup = std::getenv("YONDER_PERF_SURFACE");
            const bool flatRockCloseup = surfaceCloseup && std::string(surfaceCloseup) == "rock-flat";
            const bool rockCloseup = surfaceCloseup && (std::string(surfaceCloseup) == "rock" || flatRockCloseup);
            const bool grassCloseup = std::getenv("YONDER_PERF_GRASS_VOLUME") != nullptr;
            const char *mineOption = std::getenv("YONDER_PERF_MINE");
            const bool mineHillside = mineOption && std::string(mineOption) == "hillside";
            const bool mineInterior = mineOption && std::string(mineOption) != "entrance" && !mineHillside;
            Material mineMaterial = mineHillside ? Material::Rock : Material::Grass;
            if (const char* material = std::getenv("YONDER_PERF_MINE_MATERIAL")) {
                const std::string name(material);
                if (name == "rock") mineMaterial = Material::Rock;
                else if (name == "limestone") mineMaterial = Material(12);
                else if (name == "slate") mineMaterial = Material(13);
                else if (name == "dirt") mineMaterial = Material::Dirt;
                else throw std::runtime_error("Unknown mine terrain material");
            }
            const bool mineDark = mineOption && std::string(mineOption) == "dark";
            const bool mineExit = mineOption && std::string(mineOption) == "exit";
            const bool biome = std::getenv("YONDER_PERF_BIOME") != nullptr || waterCloseup || groundCloseup || surfaceCloseup || wildlifeShore;
            const char* distantOption = std::getenv("YONDER_PERF_DISTANT");
            const bool distantView = distantOption != nullptr;
            const bool mixedView = distantOption && std::string(distantOption) == "mixed";
            const bool cliffView = distantOption && std::string(distantOption) == "cliffs";
            auto landscape = [cliffView, mixedView](int x, int y) {
                if (cliffView) {
                    float rim = std::max(std::abs(x - 270.f) / 100, std::abs(y - 520.f) / 115);
                    float rise = std::clamp((1 - rim) * 12, 0.f, 1.f);
                    float h = -12 + rise * (285 + 14 * std::sin(x / 23.f) + 9 * std::sin(y / 17.f));
                    return Corner{int32_t(std::round(h * 10)), h < 2 ? Material::Sand :
                        rim > .91f ? Material::Rock : Material::Grass};
                }
                if (mixedView) {
                    float coast = x - 230.f - 12 * std::sin(y / 50.f);
                    float h = std::clamp(coast * 1.8f, -22.f, 45.f);
                    h += 22 * std::exp(-((x-265.f)*(x-265.f)+(y-272.f)*(y-272.f))/95.f);
                    h += 130 * std::exp(-((x-290.f)*(x-290.f)+(y-390.f)*(y-390.f))/3000.f);
                    float rim = std::max(std::abs(x-285.f)/55, std::abs(y-520.f)/85);
                    h += std::clamp((1-rim)*10,0.f,1.f)*240;
                    return Corner{int32_t(std::round(h*10)), h < 2 ? Material::Sand :
                        h > 62 ? Material::Rock : Material::Grass};
                }
                float coast = x - 230.f - 18 * std::sin(y / 130.f);
                float h = std::clamp(coast * 1.25f, -22.f, 65.f);
                h += 90 * std::exp(-((x-320.f)*(x-320.f) + (y-640.f)*(y-640.f)) / 18000.f);
                h += 170 * std::exp(-((x-380.f)*(x-380.f) + (y-1000.f)*(y-1000.f)) / 28000.f);
                h += 120 * std::exp(-((x-165.f)*(x-165.f) + (y-850.f)*(y-850.f)) / 1600.f);
                return Corner{int32_t(std::round(h * 10)), h < 2 ? Material::Sand : h > 160 ? Material::Rock : Material::Grass};
            };
            ZoneSnapshot snapshot;
            snapshot.width = snapshot.height = distantView ? 8000 : 512;
            snapshot.chunkSize = 32;
            snapshot.waterHeight = distantView ? 0 : mineExit ? -60 : biome ? -3 : -100;
            world.applySnapshot(snapshot);
            if (distantView) {
                DistantTerrain overview;
                overview.stride = 16;
                overview.samplesX = overview.samplesY = 501;
                for (int y = 0; y <= 500; ++y) for (int x = 0; x <= 500; ++x) {
                    overview.corners.push_back(landscape(x * 16, y * 16));
                    const auto corner = overview.corners.back();
                    overview.treeOccupancy.push_back(corner.material == Material::Grass ?
                        uint8_t(20 + (x * 13 + y * 7) % 90) : 0);
                }
                world.applyDistant(overview);
            }
            for (uint16_t y = 4; y < 12; ++y)
                for (uint16_t x = 4; x < 12; ++x) {
                    ChunkData chunk;
                    chunk.x = x;
                    chunk.y = y;
                    chunk.tileW = chunk.tileH = 32;
                    chunk.corners.resize(33 * 33, {0, Material::Grass});
                    if (mineOption)
                        for (int cy=0; cy<=32; ++cy) for (int cx=0; cx<=32; ++cx)
                            chunk.corners[cy*33+cx] = {
                                mineHillside ? std::clamp((int(y)*32+cy-256)*50,0,100) : 0, mineMaterial};
                    if (felledOption && std::string(felledOption) == "slope")
                        for (int cy = 0; cy <= 32; ++cy) for (int cx = 0; cx <= 32; ++cx)
                            chunk.corners[cy * 33 + cx].height =
                                int32_t(std::round(((y * 32 + cy - 257.5f) * .8f + (x * 32 + cx - 256.5f) * .12f) * 10));
                    if (mineExit)
                        for (int cy = 0; cy <= 32; ++cy) for (int cx = 0; cx <= 32; ++cx) {
                            const int ty = y * 32 + cy;
                            chunk.corners[cy * 33 + cx] = {ty < 250 ? -80 : ty < 253 ? -64 : ty < 255 ? -40 : 0,
                                                         ty < 255 ? Material::Sand : Material::Grass};
                        }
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
                    if (rockCloseup)
                        for (int cy = 0; cy <= 32; ++cy) for (int cx = 0; cx <= 32; ++cx) {
                            int ty = y * 32 + cy;
                            float height = flatRockCloseup ? 0 : std::clamp((ty - 256.f) * 8, 0.f, 16.f);
                            // Two steep rows span resident chunk boundaries.
                            chunk.corners[cy * 33 + cx] = {int32_t(height * 10),
                                ty >= 256 && ty <= 258 ? Material::Rock : Material::Grass};
                        }
                    if (distantView)
                        for (int cy = 0; cy <= 32; ++cy) for (int cx = 0; cx <= 32; ++cx)
                            chunk.corners[cy * 33 + cx] = landscape(x * 32 + cx, y * 32 + cy);
                    if(waterCloseup || wildlifeShore)chunk.habitat.fill(255);
                    if (!distantView || std::string(distantOption) != "overview") world.applyChunk(chunk);
                    if(ecologyOption) {
                        Incoming ecology;ecology.chunk.x=x;ecology.chunk.y=y;
                        ecology.ecology.resize(1034);ecology.ecology[0]=1;ecology.ecology[2]=1;
                        for(int cy=0;cy<32;++cy) for(int cx=0;cx<32;++cx)
                            if(x*32+cx<256) ecology.ecology[10+cy*32+cx]=ecologyMaterial|(ecologyDensity<<5);
                        if(ecologyMaterial==15) {
                            ecology.ecology.resize(1164);ecology.ecology[1034]='S';ecology.ecology[1035]='P';
                            for(int cy=0;cy<32;++cy)for(int cx=0;cx<32;++cx)if(x*32+cx==255 && y*32+cy==255) {
                                const auto i=cy*32+cx;ecology.ecology[1036+i/8]|=1u<<(i%8);
                            }
                        }
                        world.applyEcology(ecology);
                    }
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
            if (mineOption) {
                const int cells = mineInterior ? 7 : 6;
                for (int i = 0; i < cells; ++i) {
                    GroundItem mine;
                    mine.id = 9800000 + i;
                    mine.type = ItemType(145);
                    mine.tileX = 256; mine.tileY = 256 + i;
                    mine.mine.present = true; mine.mine.status = 1;
                    mine.mine.entrance = i < (mineHillside ? 1 : 4);
                    mine.mine.floor = mineHillside ? 0 : -float(std::min(i, 4));
                    mine.mine.rise = mine.mine.entrance && !mineHillside ? -1 : 0;
                    mine.mine.openFaces = i == 0 ? 1 : i == cells-1 ? 4 : 5;
                    mine.mine.supported = true;
                    world.spawnItem(mine);
                }
            }
            if (std::getenv("YONDER_PERF_TORCH"))
                world.updateLighting(256, 256, 2, 600, 0);
            const bool fireCloseup = std::getenv("YONDER_PERF_FIRE") != nullptr;
            if (fireCloseup) {
                GroundItem candle;
                candle.id = 9900001;
                candle.type = ItemType(133);
                candle.tileX = candle.tileY = 256;
                candle.ox = candle.oy = 0;
                candle.lightSeconds = 600;
                RenderPart body;
                body.type = 133;
                RenderPart legacy = body;
                legacy.y = .3f;
                legacy.sx = legacy.sy = legacy.sz = 2;
                legacy.g = .5f; legacy.b = .1f;
                candle.renderParts = {body, legacy};
                world.spawnItem(candle);
            }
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
            constexpr uint64_t felledId = 9900042;
            if (felledOption) {
                WorldTree stump;
                stump.id = felledId + 1; stump.tileX = stump.tileY = 256;
                stump.ox = stump.oy = .5f; stump.scale = 128; stump.stage = 4;
                world.spawnTree(stump);
                GroundItem tree;
                tree.id = felledId; tree.type = ItemType::FelledTree;
                tree.tileX = 256; tree.tileY = 257; tree.ox = tree.oy = .5f;
                RenderPart trunk; trunk.type = uint16_t(ItemType::FelledTree);
                tree.renderParts.push_back(trunk);
                world.spawnItem(tree);
            }
            if (crawlerOption) {
                WorldTree tree; tree.id = 9812345; tree.tileX = tree.tileY = 256;
                tree.ox = tree.oy = .5f; tree.scale = 128; tree.stage = 3;
                world.spawnTree(tree);
            }
            while (!world.assetsReady()) {
                // Asset loading speed must not change wind, sun or weather in comparisons.
                world.tick(0);
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
            }
            graphics::Camera camera;
            std::shared_ptr<graphics::Mesh> legacyFelled;
            if (felledOption && std::string(felledOption) == "legacy") {
                legacyFelled = graphics::readYms(std::string(YONDER_ASSET_DIR) + "/model_felled_pine.yms");
                legacyFelled->material.normal = graphics::readTexture(std::string(YONDER_ASSET_DIR) + "/model_felled_pine_normal.png", false);
                legacyFelled->material.orm = graphics::readTexture(std::string(YONDER_ASSET_DIR) + "/model_felled_pine_orm.png", false);
                legacyFelled->material.metallic = legacyFelled->material.roughness = 1;
            }
            camera.position = {1024, 2, -1024};
            camera.pitch = -.05f;
            int width, height;
            SDL_Vulkan_GetDrawableSize(window, &width, &height);
            camera.aspect = float(width) / height;
            AssetPreview gardenPreview;
            if (const char *kit = std::getenv("YONDER_PERF_GARDEN"))
                gardenPreview.load(world,camera,std::string(kit)=="baseline"?3:7);
            const bool equipmentDensity=std::getenv("YONDER_PERF_EQUIPMENT")!=nullptr;
            const bool bareEquipmentBaseline=equipmentDensity && std::string(std::getenv("YONDER_PERF_EQUIPMENT"))=="bare";
            if(equipmentDensity) {
                gardenPreview.load(world,camera,10);
                gardenPreview.reviewAnimation(world,"walk",-1);
                if(bareEquipmentBaseline)gardenPreview.reviewOutfit(world,"base");
                else if(std::string(std::getenv("YONDER_PERF_EQUIPMENT"))=="goldsmith")gardenPreview.reviewOutfit(world,"goldsmith-armored");
            }
            const auto equipmentCamera=camera;
            using Clock = std::chrono::steady_clock;
            std::vector<double> elapsed;
            std::ofstream trace;
            if (const char *path = std::getenv("YONDER_PERF_TRACE")) {
                trace.open(path);
                trace
                    << "frame,cpu_ms,prepare_ms,gpu_shadows_ms,gpu_opaque_ms,gpu_cull_ms,gpu_main_ms,shadow_updates,"
                       "gpu_early_cull_ms,gpu_opaque_draw_ms,gpu_opaque_copy_ms,gpu_late_draw_ms,gpu_atmosphere_ms,gpu_composite_ms\n";
            }
            double extractMs = 0, drawMs = 0, upload = 0;
            double cpuPrepare = 0, packedInstances = 0, wildlifeBirds = 0, wildlifeInsects = 0, crawlers = 0;
            uint64_t wildlifeFocusKey = 0;
            double gpuLocalShadows = 0, gpuShadows = 0, gpuMain = 0, gpuCull = 0, gpuOpaque = 0;
            double gpuEarlyCull = 0, gpuOpaqueDraw = 0, gpuOpaqueCopy = 0;
            double gpuLateDraw = 0, gpuAtmosphere = 0, gpuComposite = 0;
            std::array<double, 3> cascades{};
            size_t distantBatches = 0, distantTriangles = 0;
            std::shared_ptr<graphics::StaticPage> showcase;
            const int warmupFrames = std::getenv("YONDER_PERF_WARMUP") ? std::clamp(std::atoi(std::getenv("YONDER_PERF_WARMUP")), 0, 2000) : 80;
            const int sampleFrames = std::getenv("YONDER_PERF_SAMPLES") ? std::clamp(std::atoi(std::getenv("YONDER_PERF_SAMPLES")), 1, 2000) : 120;
            const int totalFrames = warmupFrames + sampleFrames;
            const double targetMs = 1000.0/60;
            const double maxFrameMs = std::getenv("YONDER_PERF_MAX_FRAME_MS") ? std::atof(std::getenv("YONDER_PERF_MAX_FRAME_MS")) : 0;
            for (int frame = 0; frame < totalFrames; ++frame) {
                SDL_Event event;
                while (SDL_PollEvent(&event)) {
                    if (event.type == SDL_QUIT || (event.type == SDL_KEYDOWN && event.key.keysym.sym == SDLK_ESCAPE)) {
                        std::cout << "Benchmark cancelled\n";
                        return 0;
                    }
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
                    camera.position = {1024, 2.2, -1020.8};
                    camera.yaw = 0;
                    camera.pitch = -.40f;
                    if (const char *kind = std::getenv("YONDER_PERF_PLANT_KIND")) {
                        int index = std::clamp(std::atoi(kind), 0, graphics::groundcoverKindCount - 1);
                        camera.position = {1022.8 + (index % 5) * .65, .72, -1023.1 - (index / 5) * 1.2};
                        camera.pitch = -.43f;
                    }
                }
                if (fireCloseup) {
                    camera.position = {1024, .70, -1022.4};
                    camera.yaw = 0;
                    camera.pitch = -.24f;
                }
                if (groundCloseup) {
                    camera.position = {1029, .8, -1023};
                    camera.yaw = -.65f;
                    camera.pitch = -.43f;
                }
                if(ecologyOption) {
                    camera.position={1022,1.3,-1021.8};camera.yaw=0;camera.pitch=-.60f;
                    world.updateLighting(float(camera.position.x/4),float(-camera.position.z/4),0,
                        std::getenv("YONDER_PERF_TORCH") ? 600.f : 0.f,.016f);
                }
                if (grassCloseup) {
                    camera.position = {1024, 1.6, -1021.8};
                    camera.yaw = 0;
                    camera.pitch = -.38f;
                }
                if (surfaceCloseup) {
                    double x = std::string(surfaceCloseup) == "sand" ? 1034 : 1029;
                    camera.position = {x, 1.3, -1021};
                    camera.yaw = 0;
                    camera.pitch = -.62f;
                    // Actual player-foot updates, rather than artificial shader-only marks.
                    world.updateLighting(float(x / 4), 256.5f - frame * .004f, 0, 0, .016f);
                    if (frame == 60 && std::getenv("YONDER_PERF_RAIN")) world.tick(30);
                }
                if (rockCloseup) {
                    camera.position = {1023, 2.4, -1022.5};
                    camera.yaw = .52f; camera.pitch = flatRockCloseup ? -.4f : .12f;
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
                if (felledOption) {
                    camera.position = {1037, 5.5, -1025};
                    camera.yaw = -.66f; camera.pitch = -.28f;
                    if (std::string(felledOption) == "cut") {
                        camera.position = {1027.0, 1.35, -1028.3};
                        camera.yaw = -.52f; camera.pitch = -.36f;
                    }
                }
                if (distantView) {
                    camera.position = {1024, landscape(256, 256).height * .1 + 2, -1024};
                    camera.yaw = 0; camera.pitch = -.05f;
                    if (cliffView) {
                        camera.position = {700, 100, -1100};
                        camera.yaw = .35f; camera.pitch = .04f;
                    }
                }
                if (mineOption) {
                    camera.position = mineInterior ? glm::dvec3(1025.6, -2.35, -1040.5) : glm::dvec3(1025.3, 1.6, -1023.2);
                    camera.yaw = -.055f; camera.pitch = mineInterior ? -.06f : -.48f;
                    if (mineHillside) { camera.position={1026,1.65,-1020};camera.yaw=0;camera.pitch=.06f; }
                    if (mineDark) camera.position.z = -1045;
                    if (mineExit) { camera.yaw = 3.14159265f; camera.pitch = .32f; }
                    if (mineInterior && !mineDark && !mineExit) world.updateLighting(float(camera.position.x / 4), float(-camera.position.z / 4), -4, 600, .016f);
                }
                if (wildlifeOption) {
                    camera.position = wildlifeShore ? glm::dvec3(1020, 2, -1038) : glm::dvec3(1040, 2, -1030);
                    camera.yaw = wildlifeShore ? .8f : 0;
                    camera.pitch = .12f;
                }
                if (crawlerOption) {
                    camera.position = {1026, 1.65, -1024.6}; camera.yaw = 0; camera.pitch = 0;
                    if (std::string(crawlerOption) == "plants") {
                        camera.position = {1023.5, 1.65, -1024}; camera.pitch = -.8f;
                    }
                }
                if (const char *yaw = std::getenv("YONDER_PERF_YAW"))
                    camera.yaw = std::atof(yaw);
                if (const char *pitch = std::getenv("YONDER_PERF_PITCH"))
                    camera.pitch = std::atof(pitch);
                if (const char *route = std::getenv("YONDER_PERF_ROUTE")) {
                    // Fixed simulation steps make before/after camera paths identical.
                    const double t = frame / 60.0;
                    camera.position.x += 24 * std::sin(t * .35);
                    camera.position.z -= t * 4;
                    if (distantView) {
                        const double tx = camera.position.x / 4, ty = -camera.position.z / 4;
                        const int ix = int(std::floor(tx)), iy = int(std::floor(ty));
                        const double a = tx-ix, b = ty-iy;
                        camera.position.y = ((1-a)*(1-b)*landscape(ix,iy).height +
                            a*(1-b)*landscape(ix+1,iy).height + (1-a)*b*landscape(ix,iy+1).height +
                            a*b*landscape(ix+1,iy+1).height)*.1 + 2;
                    }
                    camera.yaw += std::sin(t*.3)*.8;
                    if (std::string(route) == "coast") camera.yaw -= .8f;
                }
                if (const char *elevation = std::getenv("YONDER_PERF_ELEVATION"))
                    camera.position.y += std::atof(elevation);
                auto start = Clock::now();
                if (streaming) {
                    const size_t end = std::min(pendingTrees.size(), size_t(frame + 1) * pageSize);
                    for (size_t i = size_t(frame) * pageSize; i < end; ++i)
                        world.spawnTree(pendingTrees[i]);
                }
                world.tick(.016f);
                // Let supplied rain reach a wet surface during prototype review.
                if(ecologyOption && frame==60) world.tick(30);
                if (std::getenv("YONDER_PERF_GARDEN")) { camera.position={112,13,-79};camera.yaw=0;camera.pitch=-.55f; }
                if(equipmentDensity)camera=equipmentCamera;
                auto scene = world.extract(camera);
                if (legacyFelled) {
                    // Keep the shipped model available for an identical-camera art comparison.
                    scene.draws.erase(std::remove_if(scene.draws.begin(), scene.draws.end(), [felledId](const auto& draw) {
                        return draw.object == felledId;
                    }), scene.draws.end());
                    graphics::Draw old;
                    old.mesh = legacyFelled; old.object = felledId; old.position = {1026, 0, -1030};
                    scene.draws.push_back(old);
                }
                if (felledOption && frame == warmupFrames) {
                    size_t parts = 0, triangles = 0;
                    for (const auto& draw : scene.draws) if (draw.object == felledId) {
                        ++parts; triangles += draw.mesh->indices.size() / 3;
                    }
                    if (!parts) throw std::runtime_error("Missing felled tree in review scene");
                    std::cout << "FELLED parts=" << parts << " triangles=" << triangles << '\n';
                }
                if(equipmentDensity && frame==warmupFrames) {
                    size_t pieces=0,decorations=0;
                    for(const auto& draw:scene.draws)if(draw.object>=900000 && draw.object<900050 && !draw.pose)++decorations;
                    const bool adorned=std::string(std::getenv("YONDER_PERF_EQUIPMENT"))=="goldsmith";
                    if(decorations!=(adorned?2800u:0u))throw std::runtime_error("Equipment benchmark has incomplete jewelry");
                    for(const auto& draw:scene.draws)if(draw.object>=900000 && draw.object<900050 && draw.pose)++pieces;
                    if(pieces!=(bareEquipmentBaseline?50u:550u))throw std::runtime_error("Equipment benchmark has an incomplete avatar fixture");
                    std::cout << "EQUIPMENT avatars=50 pieces=" << (bareEquipmentBaseline?0:500) << " accessory_draws=" << decorations << " families=5 resolution=" << width << 'x' << height << '\n';
                }
                if (crawlerOption && std::getenv("YONDER_PERF_CRAWLER_FOCUS")) {
                    const graphics::Draw *target = nullptr;
                    const bool plant = std::string(crawlerOption) == "plants";
                    for (const auto &draw : scene.draws) if ((draw.ambientKey & wildlife::crawlerTag) &&
                        bool(draw.ambientKey & wildlife::plantCrawlerTag) == plant && !draw.bones.empty()) {
                        if (draw.ambientKey == wildlifeFocusKey) { target=&draw; break; }
                        if (!target || draw.ambientKey < target->ambientKey) target=&draw;
                    }
                    if (target) {
                        wildlifeFocusKey=target->ambientKey;
                        const auto p=target->position+glm::dvec3(target->rotation*(glm::vec3(target->bones[0][3])*target->scale));
                        const auto normal=target->rotation*glm::vec3(target->bones[0][1]);
                        camera.position=p+glm::dvec3(normal)*.25;
                        const auto forward=glm::normalize(p-camera.position);
                        camera.yaw=float(std::atan2(forward.x,-forward.z)); camera.pitch=float(std::asin(forward.y));
                        scene=world.extract(camera);
                    }
                }
                if (const char *focus = std::getenv("YONDER_PERF_WILDLIFE_FOCUS")) {
                    const unsigned species = unsigned(std::clamp(std::atoi(focus), 0, 3));
                    const graphics::Draw *target = nullptr;
                    for (const auto &draw : scene.draws) if ((draw.flags & graphics::AmbientWildlife) &&
                        ((draw.ambientKey >> 3) & 3) == species) {
                        if (draw.ambientKey == wildlifeFocusKey) { target = &draw; break; }
                        if (!target || glm::length(draw.position - camera.position) < glm::length(target->position - camera.position)) target = &draw;
                    }
                    if (target) {
                        wildlifeFocusKey = target->ambientKey;
                        camera.position = target->position + glm::dvec3(0, species < 2 ? .35 : .08, species < 2 ? 2 : .35);
                        camera.yaw = 0; camera.pitch = species < 2 ? -.16f : -.22f;
                        scene = world.extract(camera);
                    }
                }
                if (plantCloseup) {
                    if (!showcase && frame > 40) {
                        // Share the production atlas and geometry generators so
                        // every species can be reviewed regardless of habitat.
                        std::map<graphics::Id, graphics::Draw> species;
                        for (const auto &page : scene.staticPages)
                            for (const auto &draw : page->draws)
                                if ((draw.flags & graphics::Groundcover) && draw.lodRange.x == 0)
                                    species.emplace(draw.mesh->id, draw);
                        if (!species.empty()) {
                            showcase = std::make_shared<graphics::StaticPage>();
                            const auto material = species.begin()->second.mesh->material;
                            for (int index = 0; index < graphics::groundcoverKindCount; ++index) {
                                auto draw = species.begin()->second;
                                draw.position = {1022.8 + (index % 5) * .65, 0, -1024.0 - (index / 5) * 1.2};
                                draw.rotation = glm::quat(1, 0, 0, 0);
                                draw.scale = glm::vec3(1);
                                draw.color = glm::vec4(1);
                                for (int lod = 0; lod < 2; ++lod) {
                                    draw.mesh = graphics::groundcoverMesh(index, lod == 0, material);
                                    draw.lodRange = lod == 0 ? glm::vec2(0, 12) : glm::vec2(12, 42);
                                    showcase->draws.push_back(draw);
                                }
                            }
                        }
                    }
                    scene.staticPages.clear();
                    scene.draws.erase(std::remove_if(scene.draws.begin(), scene.draws.end(), [](const auto &draw) {
                        return draw.flags & graphics::GrassBlades;
                    }), scene.draws.end());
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
                if (distantView && frame == totalFrames - 1) {
                    distantBatches = distantTriangles = 0;
                    auto countTerrain = [&](const auto& draws) {
                        for (const auto& draw : draws) if (draw.flags & graphics::DistantGround) {
                            ++distantBatches; distantTriangles += draw.mesh->indices.size() / 3;
                        }
                    };
                    countTerrain(scene.draws);
                    for (const auto& page : scene.staticPages) countTerrain(page->draws);
                }
                if (maxFrameMs > 0 && frame >= 2 && std::chrono::duration<double, std::milli>(done - start).count() > maxFrameMs)
                    throw std::runtime_error("Benchmark stopped: frame-time safety limit exceeded");
                if (trace) {
                    const auto timing = renderer.stats();
                    trace << frame << ',' << std::chrono::duration<double, std::milli>(done - start).count() << ','
                          << timing.cpuPrepareMs << ',' << timing.gpuShadowsMs << ',' << timing.gpuOpaqueMs << ','
                          << timing.gpuCullMs << ',' << timing.gpuMainMs << ',' << timing.shadowCacheUpdates << ','
                          << timing.gpuEarlyCullMs << ',' << timing.gpuOpaqueDrawMs << ',' << timing.gpuOpaqueCopyMs << ','
                          << timing.gpuLateDrawMs << ',' << timing.gpuAtmosphereMs << ',' << timing.gpuCompositeMs << '\n';
                }
                if (frame >= (coldStreaming ? 0 : warmupFrames)) {
                    for (const auto &draw : scene.draws) if (draw.flags & graphics::AmbientWildlife) {
                        if (draw.ambientKey & wildlife::crawlerTag) ++crawlers;
                        else if ((draw.ambientKey >> 37) & 1) ++wildlifeBirds; else ++wildlifeInsects;
                    }
                    extractMs += std::chrono::duration<double, std::milli>(extracted - start).count();
                    drawMs += std::chrono::duration<double, std::milli>(done - extracted).count();
                    elapsed.push_back(std::chrono::duration<double, std::milli>(done - start).count());
                    upload += renderer.stats().uploadedBytes;
                    cpuPrepare += renderer.stats().cpuPrepareMs;
                    packedInstances += renderer.stats().sceneryPackedInstances;
                    gpuShadows += renderer.stats().gpuShadowsMs;
                    gpuLocalShadows += renderer.stats().gpuLocalShadowsMs;
                    gpuMain += renderer.stats().gpuMainMs;
                    gpuOpaque += renderer.stats().gpuOpaqueMs;
                    gpuCull += renderer.stats().gpuCullMs;
                    gpuEarlyCull += renderer.stats().gpuEarlyCullMs;
                    gpuOpaqueDraw += renderer.stats().gpuOpaqueDrawMs;
                    gpuOpaqueCopy += renderer.stats().gpuOpaqueCopyMs;
                    gpuLateDraw += renderer.stats().gpuLateDrawMs;
                    gpuAtmosphere += renderer.stats().gpuAtmosphereMs;
                    gpuComposite += renderer.stats().gpuCompositeMs;
                    for (int i = 0; i < 3; ++i)
                        cascades[i] += renderer.stats().gpuCascadeMs[i];
                }
                if (frame == totalFrames - 1 && capture) {
                    renderer.draw(scene, nullptr, capture);
                    if (const char *motion = std::getenv("YONDER_PERF_MOTION"))
                        for (int i = 0; i < 16; ++i) {
                            if (wildlifeOption) { world.tick(.125f); scene = world.extract(camera); }
                            else scene.time += .125f;
                            renderer.draw(scene, nullptr, std::string(motion) + std::to_string(i) + ".bmp");
                        }
                }
            }
            std::sort(elapsed.begin(), elapsed.end());
            auto stats = renderer.stats();
            if (distantView) std::cout << "DISTANT batches=" << distantBatches << " triangles=" << distantTriangles << '\n';
            std::cout << "PERF trees=" << treeCount << " streaming=" << streaming << " cold=" << coldStreaming
                      << " resolution=" << width << 'x' << height << " median_ms=" << elapsed[elapsed.size() / 2]
                      << " p95_ms=" << elapsed[elapsed.size() * 95 / 100]
                      << " p99_ms=" << elapsed[elapsed.size() * 99 / 100]
                      << " target_fps=" << 1000.0/targetMs
                      << " over_budget_pct=" << 100.0 * std::count_if(elapsed.begin(), elapsed.end(), [targetMs](double ms) { return ms > targetMs; }) / elapsed.size()
                      << " extract_ms=" << extractMs / elapsed.size() << " renderer_ms=" << drawMs / elapsed.size()
                      << " prepare_ms=" << cpuPrepare / elapsed.size()
                      << " packed_instances=" << packedInstances / elapsed.size()
                      << " upload_bytes=" << upload / elapsed.size() << " candidates=" << stats.candidates
                      << " triangles=" << stats.visibleTriangles << " visible=" << stats.visible
                      << " validation_errors=" << renderer.validationErrors() << '\n';
            if (wildlifeOption || crawlerOption) std::cout << "WILDLIFE birds=" << wildlifeBirds / elapsed.size()
                                         << " insects=" << wildlifeInsects / elapsed.size() << " crawlers=" << crawlers / elapsed.size() << '\n';
            std::cout << "GPU local_shadows_ms=" << gpuLocalShadows / elapsed.size() << " shadows_ms=" << gpuShadows / elapsed.size() << " main_ms=" << gpuMain / elapsed.size()
                      << " opaque_ms=" << gpuOpaque / elapsed.size() << " cull_ms=" << gpuCull / elapsed.size()
                      << " early_cull_ms=" << gpuEarlyCull / elapsed.size()
                      << " opaque_draw_ms=" << gpuOpaqueDraw / elapsed.size() << " opaque_copy_ms=" << gpuOpaqueCopy / elapsed.size()
                      << " late_draw_ms=" << gpuLateDraw / elapsed.size() << " atmosphere_ms=" << gpuAtmosphere / elapsed.size()
                      << " composite_ms=" << gpuComposite / elapsed.size() << '\n';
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
