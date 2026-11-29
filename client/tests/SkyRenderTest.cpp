#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <algorithm>
#include <cmath>
#include <filesystem>
#include <iostream>
#include <memory>
#include <stdexcept>

using namespace yonder::graphics;
void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}
using Capture = std::unique_ptr<SDL_Surface, decltype(&SDL_FreeSurface)>;
int main(int argc, char** argv) {
    try {
        SDL_SetMainReady();
        require(SDL_Init(SDL_INIT_VIDEO) == 0, SDL_GetError());
        require(SDL_Vulkan_LoadLibrary(argc > 1 ? argv[1] : nullptr) == 0, SDL_GetError());
        auto* window = SDL_CreateWindow("Yonder sky checks", 50, 50, 800, 500, SDL_WINDOW_VULKAN);
        require(window, SDL_GetError());
        {
            Renderer renderer(window, true);
            Scene scene;
            scene.occlusion = false;
            scene.fog = 0;
            scene.camera.aspect = 1.6f;
            scene.camera.pitch = .35f;
            scene.camera.position = {0, 0, 0};
            scene.sky = {.45f, .64f, .8f};
            scene.ambient = {.075f, .105f, .13f};
            scene.sunColor = {1.2f, 1.08f, .86f};
            scene.sunSky = {glm::normalize(glm::vec3(.4f, .8f, .3f)), 1};
            scene.sunDirection = glm::vec3(scene.sunSky);
            auto mesh = boxMesh({1, 1, 1});
            for (auto& vertex : mesh->vertices) vertex.position.y -= .5f;
            mesh->bounds();
            Draw sky;
            sky.mesh = mesh;
            sky.flags = Sky | ViewModel;
            scene.draws = {sky};
            const std::filesystem::path out = argc > 2 ? argv[2] : "/tmp/yonder-sky-captures";
            std::filesystem::create_directories(out);
            auto capture = [&](const char* name) {
                SDL_PumpEvents();
                const auto path = out / name;
                require(renderer.draw(scene, nullptr, path.string()), "sky frame did not render");
                Capture bmp(SDL_LoadBMP(path.string().c_str()), SDL_FreeSurface);
                require(bool(bmp), "sky capture failed");
                Capture rgba(SDL_ConvertSurfaceFormat(bmp.get(), SDL_PIXELFORMAT_RGBA32, 0), SDL_FreeSurface);
                require(bool(rgba), "sky capture conversion failed");
                return rgba;
            };
            auto difference = [](const Capture& a, const Capture& b) {
                double sum = 0;
                for (int y = 0; y < a->h; ++y) {
                    auto* p = static_cast<uint8_t*>(a->pixels) + y * a->pitch;
                    auto* q = static_cast<uint8_t*>(b->pixels) + y * b->pitch;
                    for (int x = 0; x < a->w; ++x)
                        for (int c = 0; c < 3; ++c) sum += std::abs(int(p[x * 4 + c]) - int(q[x * 4 + c]));
                }
                return sum / (a->w * a->h * 3);
            };
            auto brightness = [](const Capture& a) {
                double sum = 0;
                for (int y = 0; y < a->h; ++y) {
                    auto* p = static_cast<uint8_t*>(a->pixels) + y * a->pitch;
                    for (int x = 0; x < a->w; ++x)
                        sum += p[x * 4] * .2126 + p[x * 4 + 1] * .7152 + p[x * 4 + 2] * .0722;
                }
                return sum / (a->w * a->h);
            };
            const Scene clearScene = scene;
            {
                // A shore-level reflection is insufficient coverage for the
                // usual view from a cliff: all visible water is hundreds of
                // metres away and the sun is often behind the camera.
                auto luminance = [](const Capture& image, int x, int y) {
                    const auto* p = static_cast<const uint8_t*>(image->pixels) + y * image->pitch + x * 4;
                    return p[0] * .2126 + p[1] * .7152 + p[2] * .0722;
                };
                auto localContrast = [&](const Capture& image, float top, float bottom, int radius) {
                    double sum = 0; unsigned count = 0;
                    for (int y = int(image->h * top); y < int(image->h * bottom); ++y)
                        for (int x = image->w / 8; x < image->w * 7 / 8; ++x) {
                            const double neighbours = (luminance(image, x - radius, y) + luminance(image, x + radius, y) +
                                luminance(image, x, y - radius) + luminance(image, x, y + radius)) * .25;
                            sum += std::abs(luminance(image, x, y) - neighbours); ++count;
                        }
                    return sum / count;
                };
                auto waterFrameChange = [&](const Capture& a, const Capture& b) {
                    double sum = 0; unsigned count = 0;
                    for (int y = a->h * 49 / 100; y < a->h * 78 / 100; ++y)
                        for (int x = a->w / 8; x < a->w * 7 / 8; ++x) {
                            sum += std::abs(luminance(a, x, y) - luminance(b, x, y)); ++count;
                        }
                    return sum / count;
                };
                double leastMiddleDetail = 1e9, leastFarDetail = 1e9;
                double leastFsrRetention = 1, largestNativeFraction = 0, largestFsrFraction = 0, largestFrameChange = 0;
                for (const float height : {100.f, 200.f}) {
                    const float shoreDistance = height * 1.5f;
                    auto cliffSea = std::make_shared<Mesh>();
                    for (const auto p : {glm::vec3(-12000, 0, -shoreDistance), glm::vec3(12000, 0, -shoreDistance),
                                         glm::vec3(12000, 0, -12000), glm::vec3(-12000, 0, -12000)}) {
                        Vertex v; v.position = p; v.uv = {p.x * .5f, -p.z * .5f};
                        cliffSea->vertices.push_back(v);
                    }
                    cliffSea->indices = {0, 1, 2, 0, 2, 3}; cliffSea->bounds();
                    Draw waterDraw; waterDraw.mesh = cliffSea; waterDraw.flags = Water | NoShadowCast;
                    auto cliffMesh = std::make_shared<Mesh>();
                    for (const auto p : {glm::vec3(-12000, height - 2, 0), glm::vec3(12000, height - 2, 0),
                                         glm::vec3(12000, 0, -shoreDistance), glm::vec3(-12000, 0, -shoreDistance)}) {
                        Vertex v; v.position = p;
                        v.normal = glm::normalize(glm::vec3(0, shoreDistance, -(height - 2)));
                        v.color = {.22f, .17f, .10f, 1}; cliffMesh->vertices.push_back(v);
                    }
                    cliffMesh->indices = {0, 1, 2, 0, 2, 3}; cliffMesh->bounds();
                    Draw cliff; cliff.mesh = cliffMesh;
                    for (const bool twilight : {false, true}) {
                        Scene cliffScene = clearScene;
                        cliffScene.camera.position = {0, height, 0}; cliffScene.camera.pitch = -.08f;
                        cliffScene.camera.farPlane = 16000; cliffScene.waterHeight = 0;
                        cliffScene.wind = .7f; cliffScene.fog = .00025f;
                        Draw cliffSky = sky; cliffSky.position = cliffScene.camera.position;
                        cliffScene.draws = {waterDraw, cliff, cliffSky};
                        cliffScene.sunDirection = glm::normalize(glm::vec3(.4f, .75f, .6f));
                        cliffScene.sunSky = {cliffScene.sunDirection, 1};
                        if (twilight) {
                            cliffScene.sky = {.12f, .15f, .25f}; cliffScene.ambient = {.052f, .037f, .039f};
                            cliffScene.sunColor = {.46f, .15f, .045f};
                            cliffScene.sunDirection = glm::normalize(glm::vec3(.9f, .10f, .7f));
                            cliffScene.sunSky = {cliffScene.sunDirection, .4f};
                        }
                        double nativeMiddle = 0;
                        for (const auto scale : {1.f, 2.f / 3, .5f}) {
                            if (scale < 1 && !renderer.capabilities().fsr2) continue;
                            renderer.setRenderScale(scale); scene = cliffScene;
                            for (int frame = 0; frame < 8; ++frame) {
                                SDL_PumpEvents();
                                require(renderer.draw(scene), "high-cliff ocean warmup did not render");
                            }
                            const std::string name = "cliff-" + std::to_string(int(height)) +
                                (twilight ? "m-twilight-" : "m-daylight-") +
                                (scale == 1 ? "native" : scale > .6f ? "quality" : "performance");
                            auto cliffWater = capture((name + ".bmp").c_str());
                            // Both bands exclude the horizon and shoreline. A
                            // 1–2 pixel residual rejects broad cloud reflections
                            // that made a flat sea pass the old large-radius
                            // measure. FSR must retain this resolved structure.
                            const double middle = localContrast(cliffWater, .59f, .78f, 2);
                            const double far = localContrast(cliffWater, .49f, .57f, 1);
                            leastMiddleDetail = std::min(leastMiddleDetail, middle);
                            leastFarDetail = std::min(leastFarDetail, far);
                            if (scale == 1) nativeMiddle = middle;
                            else leastFsrRetention = std::min(leastFsrRetention, middle / nativeMiddle);
                            double frameChange = 0, temporalFraction = 0;
                            double previousContrast = localContrast(cliffWater, .49f, .78f, 2);
                            for (int frame = 1; frame <= 3; ++frame) {
                                scene.time += 1.f / 60;
                                // A slow pan and walk change the projected wave
                                // footprint; Z crosses the origin boundary on
                                // the first step without resetting the view.
                                scene.camera.position += glm::dvec3(.075, 0, -.075);
                                scene.camera.yaw += .0003f;
                                scene.draws[2].position = scene.camera.position;
                                auto nextWater = capture((name + "-next-" + std::to_string(frame) + ".bmp").c_str());
                                const double change = waterFrameChange(cliffWater, nextWater);
                                const double nextContrast = localContrast(nextWater, .49f, .78f, 2);
                                // Measure change against resolved detail in the
                                // same pixels of both frames. Brighter, sharper
                                // water should not fail merely from more contrast.
                                const double contrast = std::max(.1, (previousContrast + nextContrast) * .5);
                                frameChange = std::max(frameChange, change);
                                temporalFraction = std::max(temporalFraction, change / contrast);
                                previousContrast = nextContrast;
                                cliffWater = std::move(nextWater);
                            }
                            largestFrameChange = std::max(largestFrameChange, frameChange);
                            if (scale == 1) largestNativeFraction = std::max(largestNativeFraction, temporalFraction);
                            else largestFsrFraction = std::max(largestFsrFraction, temporalFraction);
                            std::cout << name << ": middle water detail=" << middle << ", far detail=" << far
                                      << ", native retention=" << middle / nativeMiddle << ", frame delta=" << frameChange
                                      << ", temporal fraction=" << temporalFraction << '\n';
                        }
                    }
                }
                renderer.setRenderScale(1); scene = clearScene;
                require(leastMiddleDetail > 1, "cliff-height ocean loses resolved surface structure away from the sun");
                require(leastFarDetail > .35, "far ocean becomes a flat gradient when seen from a high cliff");
                require(leastFsrRetention > .60, "FSR erases resolved waves when viewing water from a cliff");
                // Native isolates the underlying wave/filter continuity. FSR
                // additionally reconstructs a different jitter sample each frame.
                require(largestFrameChange < 4 && largestNativeFraction < .25 && largestFsrFraction < 1.5,
                        "resolved ocean waves flash between frames when viewed from a cliff");
            }
            auto clear = capture("clear.bmp");
            scene.time = 1.f / 60;
            auto next = capture("clear-next-frame.bmp");
            scene.time = 8;
            auto drifting = capture("clear-eight-seconds.bmp");
            require(difference(clear, drifting) > 1, "clouds move too slowly to see during ordinary play");
            scene.time = 45;
            auto later = capture("clear-later.bmp");
            const double drift = difference(clear, later);
            require(drift > 1, "clear-weather clouds do not visibly drift");
            require(difference(clear, next) < drift * .1, "cloud movement jumps between frames");
            scene.camera.position = {8192512, 0, -8192512};
            scene.draws[0].position = scene.camera.position;
            auto rebased = capture("clear-rebased.bmp");
            require(difference(later, rebased) < .01, "clouds jump with camera movement or origin rebasing");
            scene = clearScene;
            scene.rain = 1;
            scene.sky = {.33f, .354f, .372f};
            scene.ambient *= .35f;
            scene.sunColor *= .19f;
            scene.sunSky.w = .19f;
            scene.celestial.z = .04f;
            auto storm = capture("storm.bmp");
            require(brightness(storm) < brightness(clear) * .8, "storm sky is not darker than clear weather");
            scene.time = 45;
            auto movingStorm = capture("storm-later.bmp");
            require(difference(storm, movingStorm) > .5, "storm cloud cover is static");
            scene.rain = 0;
            scene.snow = 1;
            auto snow = capture("snow.bmp");
            require(difference(movingStorm, snow) < .01, "heavy snow lacks matching cloud cover");
            scene = clearScene;
            scene.celestial.z = .06f;
            scene.sunColor *= .35f;
            auto fog = capture("fog.bmp");
            require(difference(clear, fog) > 5, "fog does not change cloud cover");
            scene.sky = {.004f, .006f, .012f};
            scene.ambient = {.005f, .007f, .01f};
            scene.sunColor = {0, 0, 0};
            scene.sunSky = {0, -1, 0, 0};
            scene.celestial = {0, 0, 1, 1};
            auto night = capture("night.bmp");
            require(brightness(night) < brightness(clear) * .25, "clouds glow in an unlit night sky");
            scene.moonSky = {glm::normalize(glm::vec3(.2f, .7f, -.6f)), .8f};
            scene.celestial.x = .5f;
            auto moonlit = capture("moonlit.bmp");
            scene.time += 8;
            auto moonlitLater = capture("moonlit-later.bmp");
            require(difference(moonlit, moonlitLater) > .05, "moonlit clouds do not move across the night sky");

            // Zoom only this fixture so the terminator and surface survive in
            // a small capture. The 24-day calendar is new at 0, full at .5.
            // Subtract each phase's matching sky to isolate the lunar disc from
            // twilight, clouds and stars; the lit limb must face the actual sun.
            Scene lunarScene = clearScene;
            // Horizon cloud fading keeps every phase visible; an opaque cloud
            // directly over the test disc would measure weather instead.
            lunarScene.camera.pitch = .08f; lunarScene.camera.fov = glm::radians(12.f);
            lunarScene.sky = {.003f, .005f, .01f}; lunarScene.ambient = {.005f, .007f, .01f};
            lunarScene.sunColor = {0, 0, 0}; lunarScene.celestial = {0, 0, 1, 0};
            const glm::vec3 lunarAxis{0, std::sin(.08f), -std::cos(.08f)};
            struct LunarDisc { double light = 0, centreX = 0; unsigned pixels = 0; };
            auto measureMoon = [](const Capture& image, const Capture& background) {
                LunarDisc result;
                const int radius = std::min(image->w, image->h) / 5;
                for (int y = image->h / 2 - radius; y < image->h / 2 + radius; ++y) {
                    const auto* p = static_cast<const uint8_t*>(image->pixels) + y * image->pitch;
                    const auto* q = static_cast<const uint8_t*>(background->pixels) + y * background->pitch;
                    for (int x = image->w / 2 - radius; x < image->w / 2 + radius; ++x) {
                        const double light = std::max(0., (int(p[x * 4]) - int(q[x * 4])) * .2126 +
                            (int(p[x * 4 + 1]) - int(q[x * 4 + 1])) * .7152 +
                            (int(p[x * 4 + 2]) - int(q[x * 4 + 2])) * .0722);
                        result.light += light;
                        result.centreX += (x + .5 - image->w * .5) * light;
                        result.pixels += light > 12;
                    }
                }
                result.centreX /= std::max(1., result.light);
                return result;
            };
            auto lunarPhase = [&](const char* name, float phase) {
                scene = lunarScene; scene.celestial.x = phase;
                const float angle = phase * 6.28318531f;
                const auto solarAxis = lunarAxis * std::cos(angle) + glm::vec3(1, 0, 0) * std::sin(angle);
                scene.sunSky = {solarAxis, 0}; scene.sunDirection = solarAxis;
                scene.moonSky = {lunarAxis, 0};
                auto background = capture((std::string("moon-") + name + "-background.bmp").c_str());
                scene.moonSky.w = .8f;
                auto disc = capture((std::string("moon-") + name + ".bmp").c_str());
                return measureMoon(disc, background);
            };
            const auto newMoon = lunarPhase("new", 0);
            const auto crescentMoon = lunarPhase("waxing-crescent", .125f);
            const auto firstQuarter = lunarPhase("first-quarter", .25f);
            const auto fullMoon = lunarPhase("full", .5f);
            const auto lastQuarter = lunarPhase("last-quarter", .75f);
            const auto waningCrescent = lunarPhase("waning-crescent", .875f);
            require(fullMoon.pixels > 100, "full moon does not show a resolved lunar disc");
            require(newMoon.light < fullMoon.light * .12, "new moon retains a bright full disc");
            require(crescentMoon.light < firstQuarter.light * .7 &&
                    waningCrescent.light < lastQuarter.light * .7 &&
                    firstQuarter.light < fullMoon.light * .85 && lastQuarter.light < fullMoon.light * .85,
                    "lunar brightness does not follow crescent, quarter and full phases");
            require(firstQuarter.centreX > 5 && lastQuarter.centreX < -5,
                    "waxing and waning lunar limbs do not face their projected sun directions");
            scene = lunarScene; scene.camera.pitch = glm::radians(90.f);
            scene.celestial.x = .5f; scene.sunSky = {0, -1, 0, 0}; scene.moonSky = {0, 1, 0, 0};
            auto polarBackground = capture("moon-zenith-background.bmp");
            scene.moonSky.w = .8f;
            auto polarMoon = capture("moon-zenith.bmp");
            require(measureMoon(polarMoon, polarBackground).pixels > 100,
                    "lunar basis becomes invalid when the moon is directly overhead");

            // A water plane beginning 100 m away isolates distant shading from
            // close geometry/ripples, with stable light and no moving sky draw.
            auto plane = std::make_shared<Mesh>();
            for (const auto p : {glm::vec3(-1000, 0, -100), glm::vec3(1000, 0, -100),
                                 glm::vec3(1000, 0, -2400), glm::vec3(-1000, 0, -2400)}) {
                Vertex v; v.position = p; v.uv = {p.x * .5f, -p.z * .5f};
                plane->vertices.push_back(v);
            }
            plane->indices = {0, 1, 2, 0, 2, 3}; plane->bounds();
            Draw distantWater; distantWater.mesh = plane;
            distantWater.flags = Water | NoShadowCast;
            scene = clearScene;
            scene.draws = {distantWater}; scene.waterHeight = 0;
            scene.camera.position = {0, 40, 0}; scene.camera.pitch = -.12f;
            scene.wind = .9f;
            auto water = capture("distant-water.bmp");
            scene.time = 1.f / 60;
            auto waterNext = capture("distant-water-next.bmp");
            scene.time = 8;
            auto waterLater = capture("distant-water-later.bmp");
            const double waterDrift = difference(water, waterLater);
            require(waterDrift > .4, "distant water loses all moving swell and reflections");
            require(difference(water, waterNext) < waterDrift * .15, "distant water shimmers between frames");
            scene.camera.position.x += 8192512;
            scene.draws[0].position.x += 8192512;
            auto waterRebased = capture("distant-water-rebased.bmp");
            require(difference(waterLater, waterRebased) < .02, "distant swell jumps across floating-origin changes");

            // Keep the comparison region entirely over deep water. This catches
            // invalid lighting values that become black pixels before FSR can
            // spread them into larger temporal speckles.
            auto oceanPlane = std::make_shared<Mesh>();
            for (const auto p : {glm::vec3(-6000, 0, -1), glm::vec3(6000, 0, -1),
                                 glm::vec3(6000, 0, -11000), glm::vec3(-6000, 0, -11000)}) {
                Vertex v; v.position = p; v.uv = {p.x * .5f, -p.z * .5f};
                oceanPlane->vertices.push_back(v);
            }
            oceanPlane->indices = {0, 1, 2, 0, 2, 3}; oceanPlane->bounds();
            Draw ocean; ocean.mesh = oceanPlane; ocean.flags = Water | NoShadowCast;
            Scene morning = clearScene;
            morning.waterHeight = 0;
            morning.camera.position = {511.8, 22, 0}; morning.camera.pitch = -.05f;
            Draw oceanSky = sky; oceanSky.position = morning.camera.position;
            morning.draws = {ocean, oceanSky};
            morning.sky = {.12f, .15f, .25f}; morning.ambient = {.052f, .037f, .039f};
            morning.sunColor = {.46f, .15f, .045f};
            morning.sunDirection = glm::normalize(glm::vec3(.12f, .10f, -1));
            morning.sunSky = {morning.sunDirection, .4f}; morning.wind = .65f;
            auto waterColor = [](const Capture& a) {
                glm::dvec3 sum(0); unsigned count = 0;
                for (int y = a->h * 3 / 5; y < a->h * 19 / 20; ++y) {
                    const auto* row = static_cast<const uint8_t*>(a->pixels) + y * a->pitch;
                    for (int x = a->w / 10; x < a->w * 9 / 10; ++x) {
                        const auto* p = row + x * 4;
                        sum += glm::dvec3(p[0], p[1], p[2]); ++count;
                    }
                }
                return sum / double(count);
            };
            auto cleanWater = [](const Capture& a) {
                auto value = [&](int x, int y) {
                    const auto* p = static_cast<const uint8_t*>(a->pixels) + y * a->pitch + x * 4;
                    return std::max({p[0], p[1], p[2]});
                };
                unsigned speckles = 0;
                for (int y = a->h * 3 / 5; y < a->h * 19 / 20; ++y)
                    for (int x = a->w / 10; x < a->w * 9 / 10; ++x) {
                        if (value(x, y) >= 8) continue;
                        unsigned brightNeighbours = 0;
                        for (int dy : {-3, 0, 3}) for (int dx : {-3, 0, 3})
                            if (dx || dy) brightNeighbours += value(x + dx, y + dy) > 32;
                        speckles += brightNeighbours >= 5;
                    }
                if (speckles) std::cerr << "Isolated black water pixels: " << speckles << '\n';
                require(speckles == 0, "lit ocean contains isolated black pixels");
            };
            auto settleWater = [&] {
                for (int frame = 0; frame < 8; ++frame) {
                    SDL_PumpEvents();
                    require(renderer.draw(scene), "ocean temporal warmup did not render");
                }
            };
            scene = morning;
            auto sunrise = capture("ocean-sunrise-native.bmp");
            cleanWater(sunrise);
            scene.sunDirection.z *= -1; scene.sunSky = {scene.sunDirection, .4f};
            auto awayFromSun = capture("ocean-sunrise-away-from-sun.bmp");
            const auto toward = waterColor(sunrise), away = waterColor(awayFromSun);
            require(toward.r > away.r + 3, "low morning sun has no visible reflection path on the ocean");
            require(toward.r - away.r > toward.b - away.b,
                    "morning reflection loses the warm colour of the sun");

            struct WaterScale { const char* name; float scale; };
            for (const auto mode : {WaterScale{"native", 1}, WaterScale{"quality", 2.f / 3},
                                    WaterScale{"balanced", 1.f / 1.7f}, WaterScale{"performance", .5f}}) {
                if (mode.scale < 1 && !renderer.capabilities().fsr2) {
                    std::cout << "Skipping ocean " << mode.name << ": FSR 2 unsupported\n";
                    continue;
                }
                renderer.setRenderScale(mode.scale);
                scene = morning; settleWater();
                const std::string prefix = std::string("ocean-") + mode.name;
                auto still = capture((prefix + "-still.bmp").c_str());
                cleanWater(still);
                require(difference(sunrise, still) < 12, "FSR 2 changes the ocean's overall colour or coverage");
                scene.time += 1.f / 60;
                auto animated = capture((prefix + "-next.bmp").c_str());
                cleanWater(animated);
                require(difference(still, animated) < 3, "ocean highlights flash between adjacent frames");
                // Cross the real 512 m floating-origin boundary without a camera
                // cut. The water stays fixed while the camera turns and walks.
                for (int frame = 0; frame < 8; ++frame) {
                    scene.camera.position.x += .075;
                    scene.camera.yaw += .001f;
                    scene.draws[1].position = scene.camera.position;
                    scene.time += 1.f / 60;
                    SDL_PumpEvents();
                    require(renderer.draw(scene), "moving ocean frame did not render");
                }
                auto moving = capture((prefix + "-moving-rebased.bmp").c_str());
                cleanWater(moving);
                require(difference(animated, moving) < 12, "ocean jumps during camera movement or origin rebasing");
                std::cout << "Ocean " << mode.name << ": frame delta=" << difference(still, animated)
                          << ", moving delta=" << difference(animated, moving) << '\n';
            }
            renderer.setRenderScale(1);
            // Near-normal incidence stresses the Fresnel dot-product domain;
            // the reversed light also makes the specular half-vector nearly
            // zero. Both views must retain finite, continuous ambient lighting.
            scene = clearScene; scene.draws = {ocean, oceanSky}; scene.waterHeight = 0;
            scene.camera.position = {0, 22, -128}; scene.camera.pitch = glm::radians(-90.f);
            scene.draws[1].position = scene.camera.position;
            scene.sunDirection = {0, 1, 0}; scene.sunSky = {0, 1, 0, 1};
            auto overheadWater = capture("ocean-overhead.bmp");
            cleanWater(overheadWater);
            scene.sunDirection = {0, -1, 0}; scene.sunSky = {0, -1, 0, 0};
            auto antiparallelWater = capture("ocean-antiparallel-light.bmp");
            cleanWater(antiparallelWater);
            require(glm::length(waterColor(antiparallelWater)) > 10,
                    "opposing view and light directions discard the ocean's ambient light");

            scene = clearScene; scene.draws = {ocean, oceanSky}; scene.waterHeight = 0;
            scene.camera = morning.camera; scene.wind = .65f;
            auto daylightWater = capture("ocean-daylight.bmp");
            cleanWater(daylightWater);
            scene.rain = 1; scene.wind = 1; scene.celestial.z = .04f;
            scene.sky = {.33f, .354f, .372f}; scene.ambient *= .35f;
            scene.sunColor *= .19f; scene.sunSky.w = .19f;
            auto stormWater = capture("ocean-storm.bmp");
            cleanWater(stormWater);
            require(glm::dot(waterColor(stormWater), glm::dvec3(.2126, .7152, .0722)) <
                    glm::dot(waterColor(daylightWater), glm::dvec3(.2126, .7152, .0722)) * .85,
                    "storm ocean stays as bright as clear daylight");
            scene.rain = 0; scene.sky = {.004f, .006f, .012f}; scene.ambient = {.005f, .007f, .01f};
            scene.sunColor = {0, 0, 0}; scene.sunSky = {0, -1, 0, 0}; scene.celestial = {0, 0, 1, 1};
            auto nightWater = capture("ocean-night.bmp");
            require(glm::dot(waterColor(nightWater), glm::dvec3(.2126, .7152, .0722)) <
                    glm::dot(waterColor(daylightWater), glm::dvec3(.2126, .7152, .0722)) * .25,
                    "ocean glows in an unlit night");
            scene.sunDirection = glm::normalize(glm::vec3(.35f, .25f, -1));
            scene.sunColor = {.12f, .17f, .25f}; scene.moonSky = {scene.sunDirection, .8f};
            scene.celestial = {.5f, 1, 1, 1}; scene.sky = {.015f, .029f, .06f};
            scene.ambient = {.0295f, .04f, .059f};
            auto moonlitWater = capture("ocean-moonlit.bmp");
            require(glm::dot(waterColor(moonlitWater) - waterColor(nightWater), glm::dvec3(.2126, .7152, .0722)) > 2,
                    "full moon does not illuminate the ocean");
            // A real sloping seabed crosses the water surface on the right;
            // an island interrupts the moon's reflected path and casts across
            // foreground water. This also captures the depth-based shoreline.
            auto coast = std::make_shared<Mesh>();
            for (const auto p : {glm::vec3(-160, -60, -1), glm::vec3(160, 20, -1),
                                 glm::vec3(160, 20, -500), glm::vec3(-160, -60, -500)}) {
                Vertex v; v.position = p; v.normal = glm::normalize(glm::vec3(-.25f, 1, 0));
                v.color = {.21f, .15f, .09f, 1}; coast->vertices.push_back(v);
            }
            coast->indices = {0, 1, 2, 0, 2, 3}; coast->bounds();
            Draw coastDraw; coastDraw.mesh = coast; coastDraw.position.x = scene.camera.position.x;
            Draw island; island.mesh = boxMesh({24, 18, 14}, {.15f, .13f, .1f, 1});
            island.position = {scene.camera.position.x + 18, 0, -120};
            scene.draws.push_back(coastDraw); scene.draws.push_back(island);
            auto moonlitCoast = capture("ocean-moonlit-coast.bmp");
            scene.draws.back().flags = NoShadowCast;
            auto unshadowedCoast = capture("ocean-moonlit-coast-no-island-shadow.bmp");
            require(difference(moonlitCoast, unshadowedCoast) > .02,
                    "island geometry does not occlude moonlight on the coast");

            // Constant-colour material proves broad terrain shading survives
            // minification independently of an authored texture or extra meshes.
            auto grassPlane = std::make_shared<Mesh>(*plane); grassPlane->id = resourceId();
            auto grass = std::make_shared<Texture>(); grass->array = true; grass->rgba = {76, 118, 40, 255};
            auto detail = std::make_shared<Texture>(); detail->array = true; detail->srgb = false;
            detail->rgba = {128, 128, 230, 128};
            auto materialIds = std::make_shared<Texture>(); materialIds->srgb = false; materialIds->rgba = {0, 0, 0, 255};
            grassPlane->material.albedo = materialIds;
            grassPlane->material.terrainArray = grass; grassPlane->material.terrainDetail = detail;
            scene = clearScene; scene.draws = {Draw{}};
            scene.draws[0].mesh = grassPlane; scene.draws[0].flags = DistantGround | NoShadowCast;
            scene.camera.position = {0, 40, 0}; scene.camera.pitch = -.12f; scene.wind = .9f;
            auto meadow = capture("distant-meadow.bmp");
            scene.time = 8;
            auto meadowLater = capture("distant-meadow-wind.bmp");
            require(difference(meadow, meadowLater) > .1, "wind does not brush the distant meadow");
            scene.vegetationPhase = 6.28318f;
            auto meadowBeforeWrap = capture("distant-meadow-before-phase-wrap.bmp");
            scene.vegetationPhase = .00001f;
            auto meadowAfterWrap = capture("distant-meadow-after-phase-wrap.bmp");
            require(difference(meadowBeforeWrap, meadowAfterWrap) < .01,
                    "terrain wind jumps when the wildlife animation phase wraps");
            scene.camera.position.x += 8192512;
            scene.draws[0].position.x += 8192512;
            auto meadowRebased = capture("distant-meadow-rebased.bmp");
            require(difference(meadowLater, meadowRebased) < .02, "broad terrain shading jumps on origin rebasing");
            // A black tunnel wall isolates weather extinction from mine lighting
            // and dust. Compare its centre to an ordinary wall at the portal.
            auto centreBrightness = [](const Capture& image) {
                double sum = 0;
                for (int y = image->h / 2 - 2; y <= image->h / 2 + 2; ++y) {
                    auto* p = static_cast<uint8_t*>(image->pixels) + y * image->pitch;
                    for (int x = image->w / 2 - 2; x <= image->w / 2 + 2; ++x)
                        for (int c = 0; c < 3; ++c) sum += p[x * 4 + c];
                }
                return sum / 75;
            };
            scene = Scene{};
            scene.occlusion = false;
            scene.camera.position = {0, 0, 0};
            scene.camera.aspect = 1.6f;
            Draw wall;
            wall.mesh = boxMesh({4, 3, .1f}, {0, 0, 0, 1});
            wall.position = {0, -1.5, -25};
            wall.flags = Underground | Unlit | NoShadowCast;
            scene.draws = {wall};
            scene.mineAir = {{{0, -1.5, -24}, {0, 0}}};
            scene.fog = 0;
            auto dryMine = capture("mine-clear.bmp");
            scene.fog = .04f;
            auto foggyMine = capture("mine-outdoor-fog.bmp");
            require(centreBrightness(foggyMine) > centreBrightness(dryMine) + 30,
                    "underground walls bypass outdoor weather fog");
            scene.draws[0].flags = Unlit | NoShadowCast;
            scene.draws[0].position.z = -21.79; // Front face at the covered air boundary, -21.74 m.
            auto portalFog = capture("mine-portal-reference.bmp");
            require(std::abs(centreBrightness(foggyMine) - centreBrightness(portalFog)) < 2,
                    "weather fog extends into the covered mine interior");
            scene.draws[0] = wall;
            scene.mineAir[0].slope = {0, .25f};
            auto slopedMine = capture("mine-sloped-fog.bmp");
            require(std::abs(centreBrightness(foggyMine) - centreBrightness(slopedMine)) < 2,
                    "sloping mine air changes fog before the portal");
            scene.camera.position.z = -24;
            auto insideMine = capture("mine-inside-fog.bmp");
            require(std::abs(centreBrightness(insideMine) - centreBrightness(dryMine)) < 1,
                    "outdoor fog brightens a camera already inside the mine");
            scene.camera.position.z = 0;
            scene.mineAir[0].floorCenter.x = 8;
            auto missedMine = capture("mine-off-ray-fog.bmp");
            scene.draws[0].flags = Unlit | NoShadowCast;
            auto fullFog = capture("mine-full-distance-reference.bmp");
            require(std::abs(centreBrightness(missedMine) - centreBrightness(fullFog)) < 2,
                    "a mine beside the view ray removes foreground fog");
            require(renderer.validationErrors() == 0, "scenery rendering has Vulkan validation errors");
            std::cout << "Sky checks passed; clear drift=" << drift << ", storm drift="
                      << difference(storm, movingStorm) << "; captures: " << out << '\n';
        }
        SDL_DestroyWindow(window);
        SDL_Quit();
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
