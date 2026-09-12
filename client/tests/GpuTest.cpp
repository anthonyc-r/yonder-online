#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <iostream>
#include <stdexcept>
#include <cstring>
#include <filesystem>
using namespace yonder::graphics;
void require(bool value, const char *text) {
    if (!value)
        throw std::runtime_error(text);
}
int main(int argc, char **argv) {
    try {
        SDL_SetMainReady();
        require(SDL_Init(SDL_INIT_VIDEO) == 0, SDL_GetError());
        require(SDL_Vulkan_LoadLibrary(argc > 1 ? argv[1] : nullptr) == 0, SDL_GetError());
        auto *window =
            SDL_CreateWindow("Yonder GPU regression", 0, 0, 640, 480, SDL_WINDOW_VULKAN | SDL_WINDOW_RESIZABLE);
        require(window, SDL_GetError());
        {
            Renderer renderer(window, true);
            require(renderer.capabilities().timeline, "timeline baseline unavailable");
            Scene scene;
            scene.occlusion = false;
            scene.camera.position = {8192001.25, 0, -8192001.75};
            scene.camera.aspect = 4.f / 3.f;
            auto mesh = boxMesh({1, 1, 1});
            uint32_t expected = 0;
            for (int z = -30; z <= 30; z += 5)
                for (int x = -30; x <= 30; x += 5) {
                    Draw d;
                    d.mesh = mesh;
                    d.position = scene.camera.position + glm::dvec3(x, 0, z);
                    d.lodRange = {0, 25};
                    scene.draws.push_back(d);
                    auto center = glm::vec3(x, 0, z) + (mesh->minimum + mesh->maximum) * .5f;
                    float radius = glm::length((mesh->maximum - mesh->minimum) * .5f);
                    if (glm::length(center) < 25 && sphereVisible(scene.camera.viewProjection(), center, radius))
                        ++expected;
                }
            scene.staticDraws =
                std::make_shared<const std::vector<Draw>>(scene.draws.begin(), scene.draws.begin() + 100);
            scene.draws.erase(scene.draws.begin(), scene.draws.begin() + 100);
            for (int i = 0; i < 12; ++i) {
                SDL_PumpEvents();
                renderer.draw(scene);
            }
            require(renderer.stats().visible == expected,
                    "GPU culling disagrees with independent CPU frustum/LOD result");
            auto prior = renderer.stats();
            require(prior.uploadedBytes == sizeof(Globals), "stationary static scenery was reuploaded");
            scene.camera.yaw = .4f;
            uint32_t turnedExpected = 0;
            auto countVisible = [&](const auto &draws) {
                for (const auto &d : draws) {
                    auto center = glm::vec3(d.position - scene.camera.position) + (mesh->minimum + mesh->maximum) * .5f;
                    turnedExpected +=
                        glm::length(center) < 25 && sphereVisible(scene.camera.viewProjection(), center,
                                                                  glm::length((mesh->maximum - mesh->minimum) * .5f));
                }
            };
            countVisible(*scene.staticDraws);
            countVisible(scene.draws);
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == turnedExpected,
                    "persistent scenery did not recull after camera rotation");
            require(renderer.stats().uploadedBytes == sizeof(Globals), "camera rotation reuploaded static scenery");
            scene.camera.yaw = 0;
            auto translateStatic = [&](double distance) {
                auto moved = std::make_shared<std::vector<Draw>>(*scene.staticDraws);
                for (auto &d : *moved)
                    d.position.x += distance;
                scene.staticDraws = std::move(moved);
            };
            scene.camera.position.x += .125;
            translateStatic(.125);
            for (auto &d : scene.draws)
                d.position.x += .125;
            for (int i = 0; i < 8; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == expected, "large-coordinate movement changed visibility");
            scene.camera.position.x += 512;
            translateStatic(512);
            for (auto &d : scene.draws)
                d.position.x += 512;
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == expected, "anchor rebasing changed visibility");
            scene.draws.clear();
            scene.staticDraws.reset();
            auto grid = std::make_shared<Mesh>();
            for (auto p : {glm::vec3(0, 0, 0), glm::vec3(4, 0, 0), glm::vec3(4, 0, -4), glm::vec3(0, 0, -4)}) {
                Vertex v;
                v.position = p;
                grid->vertices.push_back(v);
            }
            grid->indices = {0, 1, 2, 0, 2, 3};
            grid->bounds();
            auto page = std::make_shared<TerrainPage>();
            page->width = page->height = 1;
            page->revision = 1;
            Draw patch;
            patch.mesh = grid;
            patch.terrain = page;
            patch.flags = Terrain;
            patch.position = scene.camera.position + glm::dvec3(-2, -2, -10);
            scene.draws.push_back(patch);
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            auto edited = std::make_shared<TerrainPage>(*page);
            edited->revision = 2;
            float height = 2;
            std::memcpy(&edited->words[0], &height, 4);
            edited->maximum = 2;
            scene.draws[0].terrain = edited;
            page.reset();
            patch.terrain.reset();
            renderer.draw(scene);
            require(renderer.stats().terrainUploadedBytes == 4,
                    "single-corner edit rebuilt or reuploaded a whole terrain page");
            scene.draws.clear();
            for (int i = 0; i < 5; ++i)
                renderer.draw(scene);
            require(renderer.stats().candidates == 0, "empty scene failed");
            auto compareOcclusionImage = [&] {
                auto prefix =
                    std::filesystem::temp_directory_path() / ("yonder-occlusion-" + std::to_string(resourceId()));
                auto accelerated = prefix.string() + "-on.bmp", reference = prefix.string() + "-off.bmp";
                scene.occlusion = true;
                renderer.draw(scene, nullptr, accelerated);
                scene.occlusion = false;
                scene.cacheShadows = false;
                renderer.draw(scene, nullptr, reference);
                scene.cacheShadows = true;
                scene.occlusion = true;
                SDL_Surface *a = SDL_LoadBMP(accelerated.c_str()), *b = SDL_LoadBMP(reference.c_str());
                require(a && b, "failed to load occlusion comparison images");
                bool equal = a->w == b->w && a->h == b->h && a->format->BytesPerPixel == b->format->BytesPerPixel;
                for (int y = 0; equal && y < a->h; ++y)
                    equal = std::memcmp(static_cast<char *>(a->pixels) + y * a->pitch,
                                        static_cast<char *>(b->pixels) + y * b->pitch,
                                        a->w * a->format->BytesPerPixel) == 0;
                SDL_FreeSurface(a);
                SDL_FreeSurface(b);
                std::filesystem::remove(accelerated);
                std::filesystem::remove(reference);
                require(equal, "occlusion changed visible pixels compared with the unculled reference");
            };
            // A current-frame occluder must hide a box, then reveal it immediately
            // after removing the occluder, even when its prior visibility was zero.
            scene = Scene{};
            scene.camera.position = {0, 0, 0};
            scene.camera.aspect = 4.f / 3.f;
            Draw wall, hidden;
            wall.mesh = boxMesh({20, 20, 1});
            wall.position = {0, -10, -8};
            hidden.mesh = boxMesh({1, 1, 1});
            hidden.position = {0, -.5, -20};
            scene.staticDraws = std::make_shared<const std::vector<Draw>>(std::vector<Draw>{hidden});
            scene.draws = {wall};
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == 1, "depth pyramid did not occlude the hidden box");
            compareOcclusionImage();
            require(renderer.stats().shadowCacheUpdates == 3,
                    "forced static shadow reference did not refresh all cascades");
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates == 0, "stationary static shadows were rebuilt");
            const auto beforeReveal = renderer.stats().visibilityFrame;
            scene.draws[0].position.x = 100;
            compareOcclusionImage();
            for (int i = 0; i < 3; ++i)
                renderer.draw(scene);
            require(renderer.stats().visibilityFrame > beforeReveal && renderer.stats().visible == 1,
                    "newly exposed static box was lost to visibility history");
            SDL_SetWindowSize(window, 641, 479);
            SDL_PumpEvents();
            renderer.resized();
            scene.camera.aspect = 641.f / 479.f;
            scene.draws[0].position.x = 0;
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == 1, "odd-resolution depth pyramid failed");
            scene.camera.position.x = 40;
            scene.camera.yaw = -.9f;
            scene.occlusion = false;
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            const auto unoccluded = renderer.stats().visible;
            scene.occlusion = true;
            for (int i = 0; i < 3; ++i)
                renderer.draw(scene);
            require(unoccluded == 2 && renderer.stats().visible == 2,
                    "camera movement failed to reveal occluded geometry");
            compareOcclusionImage();
            // Alpha holes are not occluders. Keep the box visible through a cutout wall.
            scene.camera.position = {0, 0, 0};
            scene.camera.yaw = 0;
            auto cutout = boxMesh({20, 20, 1});
            auto mask = std::make_shared<Texture>();
            mask->width = mask->height = 8;
            mask->rgba.assign(8 * 8 * 4, 255);
            for (int y = 2; y < 6; ++y)
                for (int x = 2; x < 6; ++x)
                    mask->rgba[(y * 8 + x) * 4 + 3] = 0;
            cutout->material.albedo = mask;
            scene.draws[0].mesh = cutout;
            scene.draws[0].position = wall.position;
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == 2, "alpha cutout incorrectly hid visible geometry");
            compareOcclusionImage();
            // Streaming/removal, sun changes and rebasing must invalidate cached shadows.
            scene.staticDraws = std::make_shared<const std::vector<Draw>>();
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates == 3, "removed static geometry left cached shadows behind");
            scene.sunDirection = glm::normalize(glm::vec3(.8f, .4f, .2f));
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates == 3, "sun movement left stale static shadows");
            scene.camera.position.x += 512;
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates == 3, "rebasing left stale static shadows");
            require(renderer.validationErrors() == 0, "GPU validation failed");
            std::cout << "PASS GPU visibility=" << expected << " of " << prior.candidates
                      << ", timeline retirement, cached shadows, pixel-exact occlusion/reveal, large coordinates and "
                         "4-byte terrain edits\n";
        }
        SDL_DestroyWindow(window);
        SDL_Vulkan_UnloadLibrary();
        SDL_Quit();
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
