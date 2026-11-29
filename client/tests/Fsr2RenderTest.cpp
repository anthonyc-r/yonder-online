#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <imgui.h>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <functional>
#include <iostream>
#include <memory>
#include <stdexcept>

using namespace yonder::graphics;

static void require(bool value, const char* message) {
    if (!value) throw std::runtime_error(message);
}
using Surface = std::unique_ptr<SDL_Surface, decltype(&SDL_FreeSurface)>;

// The opaque panel makes UI pixels independent of world lighting and temporal
// history. Its text and alternating one-pixel lines must remain identical at
// native and reduced world resolutions.
static void drawUi(Renderer& renderer) {
    renderer.beginUi();
    auto* list = ImGui::GetForegroundDrawList();
    list->AddRectFilled({8, 8}, {280, 80}, IM_COL32(0, 0, 0, 255));
    list->AddText({16, 16}, IM_COL32(255, 255, 255, 255), "Yonder: full-resolution UI");
    for (int x = 16; x < 264; x += 2)
        list->AddRectFilled({float(x), 40}, {float(x + 1), 64}, IM_COL32(255, 0, 255, 255));
    ImGui::Render();
}

static void sameUi(const Surface& native, const Surface& scaled, float sx, float sy) {
    const int left = int(10 * sx), right = int(278 * sx);
    const int top = int(10 * sy), bottom = int(78 * sy);
    require(native->w >= right && scaled->w >= right && native->h >= bottom && scaled->h >= bottom,
            "UI comparison region is outside the capture");
    unsigned white = 0, magenta = 0;
    for (int y = top; y < bottom; ++y) {
        const auto* a = static_cast<const uint8_t*>(native->pixels) + y * native->pitch + left * 4;
        const auto* b = static_cast<const uint8_t*>(scaled->pixels) + y * scaled->pitch + left * 4;
        require(std::memcmp(a, b, (right - left) * 4) == 0,
                "FSR 2 altered native-resolution UI text or one-pixel lines");
        for (int x = 0; x < right - left; ++x) {
            white += a[x * 4] > 240 && a[x * 4 + 1] > 240 && a[x * 4 + 2] > 240;
            magenta += a[x * 4] > 240 && a[x * 4 + 1] < 20 && a[x * 4 + 2] > 240;
        }
    }
    require(white > 10 && magenta > 100, "UI text and thin lines did not appear in the capture");
}

static void sameWorld(const Surface& native, const Surface& scaled) {
    require(native->w == scaled->w && native->h == scaled->h, "World comparison dimensions differ");
    uint64_t difference = 0;
    for (int y = native->h / 3; y < native->h; ++y) {
        const auto* a = static_cast<const uint8_t*>(native->pixels) + y * native->pitch;
        const auto* b = static_cast<const uint8_t*>(scaled->pixels) + y * scaled->pitch;
        for (int x = 0; x < native->w * 4; ++x)
            if (x % 4 != 3) difference += std::abs(int(a[x]) - int(b[x]));
    }
    const double mean = double(difference) / (native->w * (native->h - native->h / 3) * 3);
    require(mean < 12, "FSR 2 world color or coverage differs excessively from the native reference");
}

static void sameMovingSubjects(const Surface& native, const Surface& scaled) {
    // Isolate the red rigid actor and green skinned actor from blue scenery.
    // A stale camera/model/pose palette leaves a trail that shifts the subject's
    // measured center even when its area is small in the full-world comparison.
    auto center = [](const Surface& image, int channel) {
        glm::dvec2 sum(0);
        unsigned count = 0;
        for (int y = image->h / 5; y < image->h; ++y) {
            const auto* pixels = static_cast<const uint8_t*>(image->pixels) + y * image->pitch;
            for (int x = 0; x < image->w; ++x) {
                const auto* p = pixels + x * 4;
                if (p[channel] > p[1 - channel] + 35 && p[channel] > p[2] + 45) {
                    sum += glm::dvec2(x, y);
                    ++count;
                }
            }
        }
        require(count > 40, "Moving rigid or skinned subject disappeared");
        return sum / double(count);
    };
    for (int channel : {0, 1})
        require(glm::length(center(native, channel) - center(scaled, channel)) < 2.5,
                "FSR 2 camera/object/bone motion left a displaced subject or temporal trail");
}

static void checkAnonymousTerrainHistory(Renderer& renderer, SDL_Window* window) {
    // Identity comes from terrain ownership and placement, not a shared mesh
    // or vector index. Keep these fixtures small so every draw is packed on
    // every frame, even when its procedural terrain geometry is culled.
    Scene scene;
    scene.occlusion = false;
    scene.fog = scene.wind = 0;
    scene.camera.position = {511.75, 0, 0};
    int width = 0, height = 0;
    SDL_Vulkan_GetDrawableSize(window, &width, &height);
    scene.camera.aspect = float(width) / height;
    const auto mesh = boxMesh({1, 1, 1});
    const auto page = [] {
        auto result = std::make_shared<TerrainPage>();
        result->width = 2;
        result->height = 1;
        result->minimum = -.5f;
        result->maximum = 1.f;
        result->revision = 1;
        return result;
    };
    const auto firstPage = page(), secondPage = page(), replacedPage = page(), effectsPage = page();
    const auto append = [&](const std::shared_ptr<TerrainPage>& terrain, double x,
                            uint32_t flags = Unlit, float tile = 0) {
        Draw draw;
        draw.mesh = mesh;
        draw.terrain = terrain;
        draw.position = {x, -.5, -8};
        draw.flags = flags;
        draw.color = {tile, 0, 1, 1};
        scene.draws.push_back(draw);
    };
    append(firstPage, 508);
    append(secondPage, 508); // Same mesh/position, different owning page.
    append(firstPage, 510);
    append(firstPage, 512); // Same page/mesh, different placements.
    append(replacedPage, 514);
    append(effectsPage, 510, Unlit | Terrain | GroundClutter, 0);
    append(effectsPage, 510, Unlit | Terrain | GroundClutter, 1); // Different source tile.
    append(effectsPage, 510, Unlit | Terrain | GrassBlades, 0); // Different effect on the same tile.
    const auto count = uint32_t(scene.draws.size());
    const auto frame = [&] {
        SDL_PumpEvents();
        scene.time += 1.f / 60.f;
        drawUi(renderer);
        require(renderer.draw(scene, ImGui::GetDrawData()), "Anonymous terrain history frame did not render");
        return renderer.stats();
    };
    const auto expect = [&](uint32_t reused, uint32_t rejected, const char* message) {
        const auto stats = frame();
        if (stats.temporalHistoryInstances != reused || stats.temporalRejectedInstances != rejected) {
            std::cerr << message << ": history=" << stats.temporalHistoryInstances
                      << " rejected=" << stats.temporalRejectedInstances << "; expected "
                      << reused << '/' << rejected << '\n';
            throw std::runtime_error(message);
        }
    };
    renderer.setRenderScale(.5f);
    for (int warmup = 0; warmup < 3; ++warmup) frame();
    expect(count, 0, "Distinct anonymous terrain draws collided after warmup");
    std::reverse(scene.draws.begin(), scene.draws.end());
    expect(count, 0, "Reordering anonymous terrain draws discarded history");

    auto mover = std::find_if(scene.draws.begin(), scene.draws.end(), [&](const Draw& draw) {
        return draw.terrain == effectsPage && (draw.flags & GroundClutter) && draw.color.x == 0;
    });
    require(mover != scene.draws.end(), "Missing moving clutter fixture");
    for (int step = 0; step < 5; ++step) {
        scene.camera.position.x += .075; // Cross 512 without triggering a camera-cut reset.
        mover->position.x += .125; // A kicked stone retains its owning tile identity.
        expect(count, 0, "Moving clutter or a floating-origin rebase discarded terrain history");
    }
    scene.draws.front().flags |= Highlight;
    expect(count, 0, "Highlighting an anonymous terrain draw discarded history");

    auto replacement = page();
    for (auto& draw : scene.draws)
        if (draw.terrain == replacedPage) draw.terrain = replacement;
    expect(count - 1, 1, "A replacement terrain page reused another page's history");
    expect(count, 0, "Replacement terrain page did not acquire reusable history");

    auto revision = std::make_shared<TerrainPage>(*firstPage);
    ++revision->revision;
    for (auto& draw : scene.draws)
        if (draw.terrain == firstPage) draw.terrain = revision;
    expect(count - 3, 3, "A terrain revision edit reused stale geometry history");
    expect(count, 0, "Edited terrain page did not acquire reusable history");

    scene.draws.push_back(scene.draws.front());
    expect(count - 1, 2, "Genuinely ambiguous duplicate terrain draws reused history");
    expect(count - 1, 2, "Duplicate terrain history rejection did not persist");
    scene.draws.pop_back();
    expect(count - 1, 1, "An unambiguous draw reused stale duplicate history");
    expect(count, 0, "Terrain history did not recover after removing a duplicate");
    require(renderer.validationErrors() == 0, "Anonymous terrain history checks failed Vulkan validation");
    std::cout << "Anonymous terrain page/tile history, movement, revision and duplicate checks passed\n";
}

int main(int argc, char** argv) {
    const auto output = std::filesystem::temp_directory_path() /
        ("yonder-fsr2-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    SDL_Window* window = nullptr;
    try {
        std::filesystem::create_directories(output);
        SDL_SetMainReady();
        require(SDL_Init(SDL_INIT_VIDEO | SDL_INIT_TIMER) == 0, SDL_GetError());
        require(SDL_Vulkan_LoadLibrary(argc > 1 ? argv[1] : nullptr) == 0, SDL_GetError());
        window = SDL_CreateWindow("Yonder FSR 2 checks", 50, 50, 641, 479,
                                 SDL_WINDOW_VULKAN | SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIDDEN);
        require(window != nullptr, SDL_GetError());
        {
            Renderer renderer(window, true);
            require(renderer.capabilities().fsr2, "FSR 2 is not supported by the selected Vulkan device");
            require(renderer.renderScale() == 1.f, "Renderer must start at native resolution");
            ImGui::GetIO().IniFilename = nullptr;
            Scene scene;
            scene.occlusion = false;
            scene.fog = 0;
            scene.wind = 0;
            scene.camera.position = {0, 0, 0};
            auto mesh = boxMesh({2, 2, 2});
            for (int x = -2; x <= 2; ++x) {
                Draw box;
                box.mesh = mesh;
                box.position = {x * 2.5, -1, -8 - std::abs(x)};
                box.color = {x == 0 ? 1.f : .2f, .45f, x == 0 ? .1f : 1.f, 1.f};
                box.flags = Unlit;
                box.object = 100 + x;
                scene.draws.push_back(box);
            }
            auto skinnedMesh = boxMesh({1.2f, 1.8f, 1.2f});
            for (auto& vertex : skinnedMesh->vertices) {
                vertex.joints = {vertex.position.y > 0 ? 1u : 0u, 0, 0, 0};
                vertex.weights = {1, 0, 0, 0};
            }
            Draw skinned;
            skinned.mesh = skinnedMesh;
            skinned.position = {1.8, .6, -7};
            skinned.color = {.1f, 1, .1f, 1};
            skinned.flags = Unlit;
            skinned.object = 200;
            skinned.bones = {glm::mat4(1), glm::mat4(1)};
            scene.draws.push_back(skinned);
            unsigned captureIndex = 0;
            auto capture = [&](float scale, const std::function<void(int)>& advance = {}) {
                renderer.setRenderScale(scale);
                require(std::abs(renderer.renderScale() - scale) < .00001f, "Renderer rejected a supported scale");
                int width = 0, height = 0;
                SDL_PumpEvents();
                SDL_Vulkan_GetDrawableSize(window, &width, &height);
                require(width > 0 && height > 0, "Hidden test window has no drawable");
                scene.camera.aspect = float(width) / height;
                for (int frame = 0; frame < 8; ++frame) {
                    SDL_PumpEvents();
                    if (advance) advance(frame);
                    scene.time += 1.f / 60.f;
                    drawUi(renderer);
                    require(renderer.draw(scene, ImGui::GetDrawData()), "FSR 2 warmup frame did not render");
                }
                const auto path = output / (std::to_string(captureIndex++) + ".bmp");
                if (advance) {
                    advance(8);
                    scene.time += 1.f / 60.f;
                }
                drawUi(renderer);
                require(renderer.draw(scene, ImGui::GetDrawData(), path.string()), "FSR 2 capture did not render");
                Surface bmp(SDL_LoadBMP(path.string().c_str()), SDL_FreeSurface);
                require(bool(bmp), "Could not read FSR 2 capture");
                Surface rgba(SDL_ConvertSurfaceFormat(bmp.get(), SDL_PIXELFORMAT_RGBA32, 0), SDL_FreeSurface);
                require(bool(rgba), "Could not convert FSR 2 capture");
                require(rgba->w == width && rgba->h == height, "Upscaled capture does not match native framebuffer size");
                const auto stats = renderer.stats();
                require(stats.displayWidth == unsigned(width) && stats.displayHeight == unsigned(height),
                        "Renderer output extent does not match framebuffer");
                require(stats.renderWidth == unsigned(std::lround(width * scale)) &&
                        stats.renderHeight == unsigned(std::lround(height * scale)),
                        "Renderer world extent did not follow render scale");
                require(stats.visible > 0, "FSR 2 test scene rendered no visible geometry");
                require(renderer.validationErrors() == 0, "FSR 2 rendering failed Vulkan validation");
                std::cout << "FSR 2 check: " << stats.renderWidth << 'x' << stats.renderHeight << " -> "
                          << stats.displayWidth << 'x' << stats.displayHeight << " scale=" << scale << '\n';
                return rgba;
            };
            const auto native = capture(1.f);
            const auto framebufferScale = ImGui::GetIO().DisplayFramebufferScale;
            const auto quality = capture(2.f / 3.f);
            sameUi(native, quality, framebufferScale.x, framebufferScale.y);
            sameWorld(native, quality);
            const auto performance = capture(.5f);
            sameUi(native, performance, framebufferScale.x, framebufferScale.y);
            sameWorld(native, performance);

            // Stage near the origin boundary, then cross it with continuous
            // camera, rigid-model and skeletal movement on every frame. Only
            // staging resets history; 511.95 -> 512.025 must preserve it.
            for (auto& draw : scene.draws) draw.position.x += 511.8;
            const auto moving = capture(.5f, [&](int frame) {
                scene.camera.position.x = 511.8 + frame * .075;
                scene.camera.yaw = frame * .004f;
                scene.draws[2].position.x = 511.8 + std::sin(frame * .3) * 1.1;
                scene.draws.back().bones[1] = glm::translate(glm::mat4(1), glm::vec3(std::sin(frame * .35f) * .65f, 0, 0));
            });
            const auto movingNative = capture(1.f);
            sameUi(movingNative, moving, framebufferScale.x, framebufferScale.y);
            sameWorld(movingNative, moving);
            sameMovingSubjects(movingNative, moving);
            SDL_SetWindowSize(window, 803, 603);
            SDL_PumpEvents();
            renderer.resized();
            const auto resizedPerformance = capture(.5f);
            require(resizedPerformance->w != native->w && resizedPerformance->h != native->h,
                    "Window resize did not change the output extent");
            const auto resizedNative = capture(1.f);
            const auto resizedFramebufferScale = ImGui::GetIO().DisplayFramebufferScale;
            sameUi(resizedNative, resizedPerformance, resizedFramebufferScale.x, resizedFramebufferScale.y);
            sameWorld(resizedNative, resizedPerformance);
            const auto resizedQuality = capture(2.f / 3.f);
            sameUi(resizedNative, resizedQuality, resizedFramebufferScale.x, resizedFramebufferScale.y);
            sameWorld(resizedNative, resizedQuality);
            // A small window may not fit FSR's minimum luminance pyramid.
            // Keep the requested preference, draw natively, then recover FSR
            // when the window grows again.
            SDL_SetWindowSize(window, 96, 80);
            SDL_PumpEvents();
            renderer.resized();
            renderer.setRenderScale(.5f);
            for (int frame = 0; frame < 3; ++frame) {
                drawUi(renderer);
                require(renderer.draw(scene, ImGui::GetDrawData()), "Tiny-window native fallback failed");
            }
            require(renderer.stats().renderWidth == renderer.stats().displayWidth &&
                    renderer.stats().renderHeight == renderer.stats().displayHeight,
                    "Tiny-window fallback did not render natively");
            SDL_SetWindowSize(window, 803, 603);
            SDL_PumpEvents();
            renderer.resized();
            capture(.5f);
            checkAnonymousTerrainHistory(renderer, window);
            require(renderer.validationErrors() == 0, "Scale transitions or resize failed Vulkan validation");
        }
        SDL_DestroyWindow(window);
        SDL_Vulkan_UnloadLibrary();
        SDL_Quit();
        std::filesystem::remove_all(output);
        std::cout << "FSR 2 rendering, native UI and resize checks passed\n";
        return 0;
    } catch (const std::exception& error) {
        if (window) SDL_DestroyWindow(window);
        SDL_Vulkan_UnloadLibrary();
        SDL_Quit();
        std::cerr << error.what() << "\nCaptures retained in " << output << '\n';
        return 1;
    }
}
