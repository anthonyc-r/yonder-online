#include "render/Renderer.h"
#include "AmbientWildlife.h"
#include "CrawlingWildlife.h"
#include "render/Groundcover.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <iostream>
#include <stdexcept>
#include <cstring>
#include <filesystem>
#include <cstdlib>
#include <cmath>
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
            auto firstPage = std::make_shared<StaticPage>();
            firstPage->draws.assign(scene.draws.begin(), scene.draws.begin() + 100);
            scene.staticPages = {firstPage};
            scene.draws.erase(scene.draws.begin(), scene.draws.begin() + 100);
            for (int i = 0; i < 12; ++i) {
                SDL_PumpEvents();
                renderer.draw(scene);
            }
            require(renderer.stats().visible == expected,
                    "GPU culling disagrees with independent CPU frustum/LOD result");
            require(renderer.validationErrors() == 0, "frame buffer reuse failed synchronization validation");
            auto prior = renderer.stats();
            require(prior.uploadedBytes == sizeof(Globals), "stationary static scenery was reuploaded");
            // Stream one page into a larger resident set: unrelated records and
            // shadow cascades must survive updates, removal and allocation reuse.
            for (int page = 0; page < 8; ++page) {
                auto chunk = std::make_shared<StaticPage>();
                Draw far;
                far.mesh = mesh;
                far.position = scene.camera.position + glm::dvec3(10000 + page * 20, 0, 0);
                chunk->draws.assign(512, far);
                scene.staticPages.push_back(chunk);
            }
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == expected, "streamed pages corrupted resident visibility");
            // Bound uploads to the edited page, independently of additions to
            // the GPU instance ABI (such as previous transforms for FSR 2).
            constexpr size_t pageUploadLimit = 512 * sizeof(GpuInstance) + 32 * 1024;
            constexpr size_t growthUploadLimit = 4096 * sizeof(GpuInstance) + 128 * 1024;
            auto editedPage = std::make_shared<StaticPage>(*scene.staticPages[1]);
            editedPage->draws.back().position.x += .125;
            scene.staticPages[1] = editedPage;
            renderer.draw(scene);
            require(renderer.stats().sceneryPackedInstances == 512, "one page edit repacked unrelated scenery");
            require(renderer.stats().uploadedBytes < pageUploadLimit, "one page edit reuploaded the forest");
            require(renderer.stats().shadowCacheUpdates == 0,
                    "distant page edit invalidated unrelated shadow cascades");
            renderer.draw(scene);
            require(renderer.stats().uploadedBytes < pageUploadLimit, "second frame slot reuploaded unrelated scenery");
            scene.staticPages.erase(scene.staticPages.begin() + 2);
            renderer.draw(scene);
            editedPage = std::make_shared<StaticPage>(*scene.staticPages[1]);
            editedPage->draws.resize(768, editedPage->draws.front());
            scene.staticPages[1] = editedPage;
            renderer.draw(scene);
            require(renderer.stats().sceneryPackedInstances == 768, "growing a page repacked unrelated scenery");
            for (int i = 0; i < 4; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == expected, "page growth/reuse corrupted visibility");
            auto growthPage = std::make_shared<StaticPage>();
            growthPage->draws.assign(4096, editedPage->draws.front());
            scene.staticPages.push_back(growthPage);
            renderer.draw(scene);
            require(renderer.stats().sceneryPackedInstances == 4096 && renderer.stats().uploadedBytes < growthUploadLimit,
                    "buffer growth reuploaded existing scenery instead of copying it on the GPU");
            renderer.draw(scene);
            require(renderer.stats().uploadedBytes < growthUploadLimit,
                    "second frame buffer growth reuploaded existing scenery");
            require(renderer.validationErrors() == 0, "frame buffer growth failed synchronization validation");
            scene.staticPages.resize(1);
            for (int i = 0; i < 4; ++i)
                renderer.draw(scene);
            require(renderer.stats().candidates == 169 && renderer.stats().visible == expected,
                    "unloaded page slots remained visible");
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
            countVisible(scene.staticPages[0]->draws);
            countVisible(scene.draws);
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == turnedExpected,
                    "persistent scenery did not recull after camera rotation");
            require(renderer.stats().uploadedBytes == sizeof(Globals), "camera rotation reuploaded static scenery");
            scene.camera.yaw = 0;
            auto translateStatic = [&](double distance) {
                auto moved = std::make_shared<StaticPage>(*scene.staticPages[0]);
                for (auto &d : moved->draws)
                    d.position.x += distance;
                scene.staticPages[0] = std::move(moved);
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
            scene.staticPages.clear();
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
            auto covered=std::make_shared<TerrainPage>(*edited);
            covered->revision=3;
            covered->words[terrainTileWord(0,0)]=1;
            scene.draws[0].terrain=covered;
            renderer.draw(scene);
            require(renderer.stats().terrainUploadedBytes==4,
                    "surface-only update reuploaded unchanged heights or relief");
            renderer.draw(scene);
            require(renderer.stats().terrainUploadedBytes==0,"unchanged ecological page was reuploaded");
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
            auto hiddenPage = std::make_shared<StaticPage>();
            hiddenPage->draws = {hidden};
            scene.staticPages = {hiddenPage};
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
            // Growing both device buffers must preserve the hidden box's visibility history.
            scene.draws[0].mesh = wall.mesh;
            for (int i = 0; i < 6; ++i)
                renderer.draw(scene);
            auto distantPage = std::make_shared<StaticPage>();
            Draw distant;
            distant.mesh = mesh;
            distant.position = {10000, 0, 0};
            distantPage->draws.assign(16384, distant);
            scene.staticPages.push_back(distantPage);
            for (int i = 0; i < 3; ++i)
                renderer.draw(scene);
            require(renderer.stats().visible == 1, "buffer growth discarded unaffected occlusion history");
            // Streaming/removal, sun changes and rebasing must invalidate cached shadows.
            scene.staticPages.clear();
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates == 3, "removed static geometry left cached shadows behind");
            scene.sunDirection = glm::normalize(glm::vec3(.8f, .4f, .2f));
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates == 3, "sun movement left stale static shadows");
            scene.camera.position.x += 512;
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates == 3, "rebasing left stale static shadows");
            // Selection changes only a two-pixel silhouette, including alpha holes.
            // Exercise persistent scenery selection without rebuilding its page.
            scene = Scene{};
            scene.camera.aspect = 641.f / 479.f;
            scene.camera.position = {0, 0, 0};
            auto selectedMesh = std::make_shared<Mesh>();
            for (auto p : {glm::vec3(-2, -2, 0), glm::vec3(2, -2, 0), glm::vec3(2, 2, 0), glm::vec3(-2, 2, 0)}) {
                Vertex v;
                v.position = p;
                v.normal = {0, 0, 1};
                v.uv = {(p.x + 2) / 4, (p.y + 2) / 4};
                selectedMesh->vertices.push_back(v);
            }
            selectedMesh->indices = {0, 1, 2, 0, 2, 3};
            selectedMesh->material.albedo = mask;
            selectedMesh->bounds();
            Draw selected;
            selected.mesh = selectedMesh;
            selected.position = {0, 0, -8};
            selected.flags = Unlit;
            selected.object = 123;
            auto selectedPage = std::make_shared<StaticPage>();
            selectedPage->draws = {selected};
            scene.staticPages = {selectedPage};
            for (int i = 0; i < 4; ++i)
                renderer.draw(scene);
            auto capture = [&](const char *name) {
                const auto path = std::filesystem::temp_directory_path() / name;
                renderer.draw(scene, nullptr, path.string());
                auto *bmp = SDL_LoadBMP(path.string().c_str());
                require(bmp, "outline capture failed");
                auto *rgba = SDL_ConvertSurfaceFormat(bmp, SDL_PIXELFORMAT_RGBA32, 0);
                SDL_FreeSurface(bmp);
                require(rgba, "outline capture conversion failed");
                std::filesystem::remove(path);
                return rgba;
            };
            auto *plain = capture("yonder-outline-plain.bmp");
            scene.highlightedObject = selected.object;
            auto *outlined = capture("yonder-outline-selected.bmp");
            if (const char *path = std::getenv("YONDER_GPU_CAPTURE"))
                SDL_SaveBMP(outlined, path);
            require(renderer.stats().sceneryPackedInstances == 0, "hover repacked static scenery");
            int changed = 0;
            auto pixel = [](SDL_Surface *s, int x, int y) {
                return static_cast<uint8_t *>(s->pixels) + y * s->pitch + x * 4;
            };
            for (int y = 2; y < plain->h - 2; ++y)
                for (int x = 2; x < plain->w - 2; ++x) {
                    const auto *a = pixel(plain, x, y), *b = pixel(outlined, x, y);
                    if (std::memcmp(a, b, 3) == 0)
                        continue;
                    ++changed;
                    require(b[1] > 180 && b[2] > 150 && b[0] < 80, "selection is not teal");
                    require(a[0] > 240, "selection painted outside visible geometry or into an alpha hole");
                    bool boundary = false;
                    for (int dy = -2; dy <= 2; ++dy)
                        for (int dx = -2; dx <= 2; ++dx)
                            if (dx * dx + dy * dy <= 4)
                                boundary |= pixel(plain, x + dx, y + dy)[0] < 240;
                    require(boundary, "selection tinted an interior pixel instead of outlining the silhouette");
                }
            require(changed > 100, "selection silhouette was not drawn");
            scene.staticPages.clear();
            selected.flags |= Highlight;
            scene.draws = {selected};
            scene.highlightedObject = 0;
            auto *dynamicOutline = capture("yonder-outline-dynamic.bmp");
            for (int y = 0; y < plain->h; ++y)
                require(std::memcmp(pixel(dynamicOutline, 0, y), pixel(outlined, 0, y), plain->w * 4) == 0,
                        "dynamic selection differs from persistent object selection");
            SDL_FreeSurface(dynamicOutline);
            scene.draws.clear();
            scene.staticPages = {selectedPage};
            scene.highlightedObject = selected.object;
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            compareOcclusionImage();
            scene.draws = {wall};
            scene.draws[0].position.z = -4;
            for (int i = 0; i < 4; ++i)
                renderer.draw(scene);
            outlined = capture("yonder-outline-hidden.bmp");
            scene.highlightedObject = 0;
            plain = capture("yonder-outline-hidden-reference.bmp");
            for (int y = 0; y < plain->h; ++y)
                require(std::memcmp(pixel(plain, 0, y), pixel(outlined, 0, y), plain->w * 4) == 0,
                        "selection showed through an occluder");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // Terrain/edge targets draw their UV boundary directly, without a silhouette mask.
            scene.staticPages.clear();
            scene.draws.clear();
            plain = capture("yonder-outline-tile-reference.bmp");
            selected.flags = Unlit | Transparent | GridOutline;
            scene.draws = {selected};
            outlined = capture("yonder-outline-tile.bmp");
            require(std::memcmp(pixel(plain, plain->w / 2, plain->h / 2), pixel(outlined, plain->w / 2, plain->h / 2),
                                3) == 0,
                    "terrain selection filled its interior");
            changed = 0;
            for (int y = 0; y < plain->h; ++y)
                for (int x = 0; x < plain->w; ++x)
                    changed += std::memcmp(pixel(plain, x, y), pixel(outlined, x, y), 3) != 0;
            require(changed > 100 && changed < 2000, "terrain selection did not draw a thin outline");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // Sweep sloped tiles and thin fence-edge strips across the near
            // plane. Large discarded interiors previously hung AMD/MoltenVK
            // when these overlays shared the water/effects fragment shader.
            scene.camera.position = {0, 1.52, 0};
            scene.camera.pitch = -.6f;
            selected.rotation = glm::angleAxis(-1.570796327f, glm::vec3(1, 0, 0));
            for (float width : {1.f, .02f}) {
                selected.scale = {width, 1, 1};
                for (int step = 0; step < 12; ++step) {
                    selected.position = {-.8 + step * .15, .035, -1.5 - step * .15};
                    scene.draws = {selected};
                    renderer.draw(scene);
                }
            }
            scene.camera.position = {0, 0, 0};
            scene.camera.pitch = 0;
            selected.position = {0, 0, -8};
            selected.rotation = glm::quat(1, 0, 0, 0);
            selected.scale = glm::vec3(1);
            // An interior occluder must not create an extra outline inside the grid.
            Draw gridOccluder;
            gridOccluder.mesh = boxMesh({.5f, .5f, .5f});
            gridOccluder.position = {0, 0, -4};
            gridOccluder.flags = Unlit;
            scene.draws = {gridOccluder};
            plain = capture("yonder-grid-occluder-reference.bmp");
            scene.draws.push_back(selected);
            outlined = capture("yonder-grid-occluder.bmp");
            for (int y = plain->h / 2 - 55; y < plain->h / 2 + 55; ++y)
                for (int x = plain->w / 2 - 55; x < plain->w / 2 + 55; ++x)
                    require(std::memcmp(pixel(plain, x, y), pixel(outlined, x, y), 3) == 0,
                            "grid outlined an interior occluder");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // Identical projected quads at different physical scales must retain
            // the same tangent-space normal lighting at very close range.
            scene = Scene{};
            scene.camera.position = {0, 0, 0};
            scene.camera.aspect = 641.f / 479.f;
            scene.sunDirection = {1, 0, 0};
            scene.sunColor = {1, 1, 1};
            scene.ambient = {0, 0, 0};
            scene.fog = 0;
            auto normalMesh = std::make_shared<Mesh>(*selectedMesh);
            normalMesh->id = resourceId();
            normalMesh->material.albedo.reset();
            auto tiltedNormal = std::make_shared<Texture>();
            tiltedNormal->srgb = false;
            tiltedNormal->rgba = {230, 128, 204, 255};
            normalMesh->material.normal = tiltedNormal;
            normalMesh->material.roughness = 1;
            selected.mesh = normalMesh;
            selected.position = {0, 0, -16};
            selected.scale = {1, 1, 1};
            selected.flags = ViewModel;
            scene.draws = {selected};
            plain = capture("yonder-normal-far.bmp");
            scene.draws[0].position.z = -.16;
            scene.draws[0].scale = {.01, .01, .01};
            outlined = capture("yonder-normal-near.bmp");
            const auto *farNormal = pixel(plain, plain->w / 2, plain->h / 2);
            const auto *nearNormal = pixel(outlined, outlined->w / 2, outlined->h / 2);
            require(farNormal[0] > 200 && std::abs(int(farNormal[0]) - int(nearNormal[0])) <= 2,
                    "normal mapping disappeared when approaching the surface");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // The bark half gains relief; foliage and distant geometry do not.
            auto barkMesh = std::make_shared<Mesh>(*normalMesh);
            barkMesh->id = resourceId();
            auto reliefNormal = std::make_shared<Texture>(*tiltedNormal);
            reliefNormal->id = resourceId();
            reliefNormal->rgba[3] = 128;
            barkMesh->material.normal = reliefNormal;
            auto stripes = std::make_shared<Texture>();
            stripes->width = 64;
            stripes->rgba.resize(64 * 4);
            for (int x = 0; x < 64; ++x) {
                stripes->rgba[x * 4] = x % 8 < 4 ? 255 : 100;
                stripes->rgba[x * 4 + 1] = 100;
                stripes->rgba[x * 4 + 2] = 50;
                stripes->rgba[x * 4 + 3] = 255;
            }
            barkMesh->material.albedo = stripes;
            scene.draws[0].mesh = barkMesh;
            scene.draws[0].position.z = -2;
            scene.draws[0].scale = {.4, .4, .4};
            plain = capture("yonder-bark-off.bmp");
            barkMesh->material.barkDepthMetres = .025f;
            outlined = capture("yonder-bark-on.bmp");
            changed = 0;
            for (int y = 0; y < plain->h; ++y)
                for (int x = 0; x < plain->w; ++x) {
                    bool different = std::memcmp(pixel(plain, x, y), pixel(outlined, x, y), 3) != 0;
                    changed += different;
                    if (x > plain->w / 2 + 2)
                        require(!different, "bark relief changed the foliage half of the atlas");
                }
            require(changed > 100, "bark relief had no visible effect");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            scene.draws[0].position.z = -20;
            scene.draws[0].scale = {4, 4, 4};
            outlined = capture("yonder-bark-distant-on.bmp");
            barkMesh->material.barkDepthMetres = 0;
            plain = capture("yonder-bark-distant-off.bmp");
            for (int y = 0; y < plain->h; ++y)
                require(std::memcmp(pixel(plain, 0, y), pixel(outlined, 0, y), plain->w * 4) == 0,
                        "bark relief failed to fade out at distance");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // Mine relief repeats across the full UV range, including negative
            // coordinates; it must not inherit the half-width pine atlas clamp.
            auto mineMesh = std::make_shared<Mesh>(*barkMesh);
            mineMesh->id = resourceId();
            for (auto &v : mineMesh->vertices) v.uv.x -= 2;
            scene.draws[0].mesh = mineMesh;
            scene.draws[0].position.z = -2;
            scene.draws[0].scale = {.4, .4, .4};
            scene.draws[0].flags = ViewModel | MineSurface;
            plain = capture("yonder-mine-flat.bmp");
            mineMesh->material.barkDepthMetres = .009f;
            outlined = capture("yonder-mine-relief.bmp");
            changed = 0;
            for (int y = 0; y < plain->h; ++y) for (int x = plain->w / 2 + 2; x < plain->w; ++x)
                changed += std::memcmp(pixel(plain, x, y), pixel(outlined, x, y), 3) != 0;
            require(changed > 100, "mine relief was clipped to the pine atlas");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            scene.draws[0].position.z = -20;
            scene.draws[0].scale = {4, 4, 4};
            outlined = capture("yonder-mine-distant-relief.bmp");
            mineMesh->material.barkDepthMetres = 0;
            plain = capture("yonder-mine-distant-flat.bmp");
            for (int y = 0; y < plain->h; ++y)
                require(std::memcmp(pixel(plain, 0, y), pixel(outlined, 0, y), plain->w * 4) == 0,
                        "mine relief failed to fade out at distance");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            // Black diffuse albedo isolates the new local-light specular lobe.
            auto glossyMine = std::make_shared<Mesh>(*normalMesh);
            glossyMine->id = resourceId();
            auto black = std::make_shared<Texture>(); black->rgba = {0, 0, 0, 255};
            glossyMine->material.albedo = black;
            glossyMine->material.normal.reset();
            glossyMine->material.roughness = .35f;
            scene.draws[0].mesh = glossyMine;
            scene.draws[0].position.z = -2;
            scene.draws[0].scale = {.4, .4, .4};
            scene.draws[0].flags = ViewModel | Underground;
            scene.lights = {{{0, .3, -.5}, {4, 2, 1}, 8}};
            plain = capture("yonder-mine-diffuse-only.bmp");
            scene.draws[0].flags |= MineSurface;
            outlined = capture("yonder-mine-torch-specular.bmp");
            changed = 0;
            for (int y = 0; y < plain->h; ++y) for (int x = 0; x < plain->w; ++x)
                changed += pixel(outlined, x, y)[0] > pixel(plain, x, y)[0] + 5;
            require(changed > 100, "underground mine has no local-light specular response");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            // White rock under a bright outdoor sky must still be truly black in
            // a sealed tunnel. Dust cannot become an emissive grey veil.
            scene = Scene{};
            scene.camera.position = {0, 0, 0};
            scene.camera.aspect = 641.f / 479.f;
            scene.occlusion = false;
            Draw darkWall;
            darkWall.mesh = boxMesh({8, 8, .2});
            darkWall.position = {0, -4, -3};
            darkWall.flags = Underground | MineSurface;
            scene.draws = {darkWall};
            scene.mineAir = {{{0, -1.5, -2}, {0, 0}}};
            scene.mineDustDensity = .13f;
            scene.ambient = {1, 1, 1};
            scene.sunColor = {3, 3, 3};
            for (int frame = 0; frame < 4; ++frame) renderer.draw(scene);
            plain = capture("yonder-mine-pitch-black.bmp");
            auto centerBrightness = [&](SDL_Surface *image) {
                int total = 0;
                for (int y = image->h/2-20; y < image->h/2+20; ++y)
                    for (int x = image->w/2-20; x < image->w/2+20; ++x)
                        for (int c = 0; c < 3; ++c) total += pixel(image, x, y)[c];
                return float(total) / (40*40*3);
            };
            std::cout << "Mine dark centre brightness=" << centerBrightness(plain) << '\n';
            if (const char *path = std::getenv("YONDER_GPU_MINE_CAPTURE")) SDL_SaveBMP(plain, path);
            require(centerBrightness(plain) < .1f, "deep mine or dust glows without a light source");
            scene.lights = {{{0, .2, -.4}, {1, .65, .3}, 10}};
            outlined = capture("yonder-mine-candle-dust.bmp");
            require(centerBrightness(outlined) > 8, "a local light fails to reveal underground rock");
            SDL_FreeSurface(plain);
            scene.mineDustDensity = 0;
            plain = capture("yonder-mine-candle-clear.bmp");
            changed = 0;
            for (int y = 0; y < plain->h; ++y) for (int x = 0; x < plain->w; ++x)
                changed += std::memcmp(pixel(plain, x, y), pixel(outlined, x, y), 3) != 0;
            require(changed > 500, "mine dust does not scatter or attenuate local light");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            scene.lights.clear();
            scene.mineDustDensity = .13f;
            scene.minePortals = {{0, 0, -1}};
            plain = capture("yonder-mine-portal-daylight.bmp");
            require(centerBrightness(plain) > 10, "daylight does not reach the tunnel mouth");
            scene.minePortals = {{0, 0, 10}};
            outlined = capture("yonder-mine-deep-daylight-cutoff.bmp");
            require(centerBrightness(outlined) < .1f, "portal daylight reaches deep underground");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            auto changedPixels = [&](SDL_Surface *a, SDL_Surface *b) {
                int count = 0;
                for (int y = 0; y < a->h; ++y)
                    for (int x = 0; x < a->w; ++x)
                        if (std::abs(int(pixel(a, x, y)[0]) - int(pixel(b, x, y)[0])) > 6) ++count;
                return count;
            };
            // Diving must distinguish dry, sloped mine air below sea level
            // from open water, and update that classification every frame.
            // Keep the wall underground so caustics do not affect this comparison.
            scene.mineDustDensity = 0;
            scene.minePortals.clear();
            scene.draws[0].flags = Unlit | Underground;
            scene.draws[0].color = {.7f, .4f, .2f, 1};
            scene.mineAir.assign(mineAirCapacity, {{100, 100, 100}, {0, 0}});
            scene.mineAir.back() = {{1, -.5, 0}, {1, 0}};
            scene.waterHeight = -100;
            plain = capture("yonder-diving-dry-reference.bmp");
            scene.waterHeight = 3;
            outlined = capture("yonder-diving-dry-sloped-mine.bmp");
            require(changedPixels(plain, outlined) == 0, "dry sloped mine received underwater haze");
            SDL_FreeSurface(outlined);
            scene.mineAir.back().slope = {-3, 0}; // Camera now lies below the sloped floor.
            outlined = capture("yonder-diving-outside-sloped-mine.bmp");
            require(changedPixels(plain, outlined) > 1000, "open water beside a mine lost underwater haze");
            SDL_FreeSurface(outlined);
            scene.mineAir.back().slope = {1, 0};
            const glm::dvec3 mineRebase{512, 0, -512};
            scene.camera.position += mineRebase;
            scene.draws[0].position += mineRebase;
            for (auto& cell : scene.mineAir) cell.floorCenter += mineRebase;
            outlined = capture("yonder-diving-dry-mine-rebased.bmp");
            require(changedPixels(plain, outlined) == 0, "mine camera membership changed after origin rebasing");
            SDL_FreeSurface(outlined);
            scene.mineAir.clear();
            outlined = capture("yonder-diving-mine-unloaded.bmp");
            require(changedPixels(plain, outlined) > 1000, "unloaded mine retained dry camera membership");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            // Differing LOD bounds must not change the distance used for selection.
            // Identical silhouettes with complementary dithering must retain every pixel.
            scene = Scene{};
            scene.camera.aspect = 641.f / 479.f;
            scene.camera.position = {0, 0, 0};
            scene.fog = 0;
            auto lodNear = std::make_shared<Mesh>(*selectedMesh);
            lodNear->id = resourceId();
            lodNear->material = {};
            auto lodFar = std::make_shared<Mesh>(*lodNear);
            lodFar->id = resourceId();
            lodFar->maximum.y += 8;
            Draw nearTree;
            nearTree.mesh = lodNear;
            nearTree.flags = Unlit;
            nearTree.object = 765;
            nearTree.color = {.4, .6, .8, 1};
            for (double distance : {7.4, 8.0, 8.6}) {
                nearTree.position = {0, 0, -distance};
                nearTree.flags = Unlit | TreeLod;
                nearTree.lodRange = {0, 100};
                scene.draws = {nearTree};
                plain = capture("yonder-lod-reference.bmp");
                nearTree.flags |= TreeLod;
                nearTree.lodRange = {0, 8};
                Draw farTree = nearTree;
                farTree.mesh = lodFar;
                farTree.lodRange = {8, 100};
                scene.draws = {nearTree, farTree};
                outlined = capture("yonder-lod-transition.bmp");
                for (int y = 0; y < plain->h; ++y)
                    require(std::memcmp(pixel(plain, 0, y), pixel(outlined, 0, y), plain->w * 4) == 0,
                            "GPU LOD crossfade left holes in the silhouette");
                SDL_FreeSurface(plain);
                SDL_FreeSurface(outlined);
            }
            // Force the generic pipeline with an unused identity bone: zero
            // vertex weights keep the geometry rigid in both implementations.
            // Compare complete pixels, including shadowing, alpha and LOD coverage.
            scene.cacheShadows = false;
            scene.time = 3.25f;
            auto sceneryBark = std::make_shared<Mesh>(*barkMesh);
            sceneryBark->id = resourceId();
            sceneryBark->material.barkDepthMetres = .025f;
            for (uint32_t kind : {uint32_t(TreeLod), uint32_t(TreeLod | Groundcover),
                                  uint32_t(TreeLod | Billboard), uint32_t(TreeLod | BarkSurface)}) {
                Draw specimen = nearTree;
                specimen.position = {0, 0, -8};
                specimen.flags = kind;
                specimen.lodRange = {0, 100};
                specimen.mesh = (kind & BarkSurface) ? sceneryBark :
                                (kind & Groundcover) ? normalMesh : selectedMesh;
                scene.draws = {specimen};
                plain = capture("yonder-scenery-specialized.bmp");
                scene.draws[0].bones = {glm::mat4(1)};
                outlined = capture("yonder-scenery-generic.bmp");
                for (int y = 0; y < plain->h; ++y)
                    for (int x = 0; x < plain->w; ++x)
                        for (int c = 0; c < 3; ++c)
                            require(std::abs(int(pixel(plain,x,y)[c])-int(pixel(outlined,x,y)[c])) <= 1,
                                    "scenery specialization changed coverage, wind, materials or shadows");
                SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            }
            scene.draws = {nearTree};
            scene.draws[0].position.z = -2;
            scene.draws[0].flags = Unlit;
            scene.draws[0].lodRange = {0, 100};
            plain = capture("yonder-air-off.bmp");
            scene.atmosphereDensity = .012f;
            outlined = capture("yonder-air-on.bmp");
            for (int y = plain->h / 4; y < plain->h * 3 / 4; ++y)
                for (int x = plain->w / 4; x < plain->w * 3 / 4; ++x)
                    for (int channel = 0; channel < 3; ++channel)
                        require(std::abs(int(pixel(plain, x, y)[channel]) - int(pixel(outlined, x, y)[channel])) < 15,
                                "nearby atmosphere corrupted foreground color");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // Reflection filtering must not reveal the triangulation of a flat surface.
            // Keep local coordinates outside the wave-displacement radius, but place
            // the surface beside the camera so fine ripple normals remain visible.
            scene = Scene{};
            scene.camera.aspect = 641.f / 479.f;
            scene.camera.position = {0, .65, 0};
            scene.camera.pitch = -.12f;
            scene.fog = 0;
            scene.waterHeight = 0;
            auto waterPatch = [](int cells) {
                auto mesh = std::make_shared<Mesh>();
                for (int y = 0; y <= cells; ++y)
                    for (int x = 0; x <= cells; ++x) {
                        Vertex v;
                        v.position = {80 + 40.f * x / cells, 0, 80 + 40.f * y / cells};
                        mesh->vertices.push_back(v);
                    }
                for (int y = 0; y < cells; ++y)
                    for (int x = 0; x < cells; ++x) {
                        uint32_t a = y * (cells + 1) + x, b = a + cells + 1;
                        mesh->indices.insert(mesh->indices.end(), {a, b, a + 1, a + 1, b, b + 1});
                    }
                mesh->bounds();
                return mesh;
            };
            Draw water;
            water.position = {-100, 0, -121};
            water.flags = Water;
            water.mesh = waterPatch(1);
            scene.draws = {water};
            plain = capture("yonder-water-coarse.bmp");
            scene.draws[0].mesh = waterPatch(32);
            outlined = capture("yonder-water-refined.bmp");
            size_t different = 0, compared = 0;
            double difference = 0;
            for (int y = plain->h / 2; y < plain->h * 9 / 10; ++y)
                for (int x = plain->w / 10; x < plain->w * 9 / 10; ++x) {
                    int largest = 0;
                    for (int channel = 0; channel < 3; ++channel) {
                        int d = std::abs(int(pixel(plain, x, y)[channel]) - int(pixel(outlined, x, y)[channel]));
                        largest = std::max(largest, d);
                        difference += d;
                    }
                    different += largest > 4;
                    ++compared;
                }
            std::cout << "Water triangulation: mean difference=" << difference / (compared * 3)
                      << ", changed fraction=" << double(different) / compared << '\n';
            require(difference / (compared * 3) < .35 && different < compared / 200,
                    "water reflections expose triangle boundaries");
            SDL_FreeSurface(plain);
            // Independently moving ripple fields must survive the renderer's
            // floating origin; otherwise a long walk snaps the entire lake.
            scene.camera.position += glm::dvec3(512, 0, -512);
            scene.draws[0].position += glm::dvec3(512, 0, -512);
            plain = capture("yonder-water-rebased.bmp");
            for (int y = 0; y < plain->h; ++y)
                require(std::memcmp(pixel(plain, 0, y), pixel(outlined, 0, y), plain->w * 4) == 0,
                        "water ripples jumped on origin rebasing");
            SDL_FreeSurface(plain);
            scene.time = 1.7f;
            plain = capture("yonder-water-moving.bmp");
            changed = 0;
            for (int y = plain->h / 2; y < plain->h * 9 / 10; ++y)
                for (int x = plain->w / 10; x < plain->w * 9 / 10; ++x)
                    changed += std::memcmp(pixel(plain, x, y), pixel(outlined, x, y), 3) != 0;
            require(changed > 1000, "water ripple animation stopped");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            scene.time = 0;
            scene.camera.position -= glm::dvec3(512, 0, -512);
            scene.draws[0].position -= glm::dvec3(512, 0, -512);
            // Unlit forces the general water pipeline, but its base colour is
            // overwritten by water shading. Both paths must keep the same
            // reflection, refraction and underwater transmission at native scale.
            const Scene waterSpecializationScene = scene;
            renderer.setRenderScale(1.f);
            Draw seabed = scene.draws[0];
            seabed.flags = Unlit | NoShadowCast;
            seabed.position.y = -2.5;
            seabed.color = {.38f, .23f, .09f, 1};
            scene.draws.push_back(seabed);
            for (bool submerged : {false, true}) {
                scene.camera.position.y = submerged ? -.65 : .65;
                scene.camera.pitch = submerged ? .12f : -.12f;
                scene.draws[0].flags = Water;
                plain = capture("yonder-water-specialized.bmp");
                scene.draws[0].flags |= Unlit;
                outlined = capture("yonder-water-general.bmp");
                int maximumDifference = 0;
                for (int y = 0; y < plain->h; ++y)
                    for (int x = 0; x < plain->w; ++x)
                        for (int channel = 0; channel < 3; ++channel)
                            maximumDifference = std::max(maximumDifference,
                                std::abs(int(pixel(plain, x, y)[channel]) - int(pixel(outlined, x, y)[channel])));
                std::cout << "Water specialization: submerged=" << submerged
                          << " maximum channel difference=" << maximumDifference << '\n';
                SDL_FreeSurface(plain);
                SDL_FreeSurface(outlined);
                require(maximumDifference <= 1,
                        "water specialization changed reflection, refraction or underwater transmission");
            }
            scene = waterSpecializationScene;
            // A dry entrance below sea level punches a local hole in the ocean
            // grid; a buried tunnel must leave the sea above its roof intact.
            scene.camera.position = {0, 3, -5};
            scene.camera.pitch = -1.570796327f;
            plain = capture("yonder-water-over-mine-baseline.bmp");
            scene.mineAir = {{{0, -8, -5}, {0, 0}}};
            outlined = capture("yonder-water-over-buried-mine.bmp");
            require(std::memcmp(pixel(plain, plain->w/2, plain->h/2),
                                pixel(outlined, outlined->w/2, outlined->h/2), 3) == 0,
                    "buried mine removed the sea above its roof");
            SDL_FreeSurface(outlined);
            scene.minePortals = {{0, -2, -5}};
            outlined = capture("yonder-water-dry-portal.bmp");
            require(std::memcmp(pixel(plain, plain->w/2, plain->h/2),
                                pixel(outlined, outlined->w/2, outlined->h/2), 3) != 0,
                    "ocean plane crosses a dry mine entrance");
            require(std::memcmp(pixel(plain, 5, plain->h/2), pixel(outlined, 5, outlined->h/2), 3) == 0,
                    "mine water cutout removed the surrounding ocean");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            // A local lamp must be occluded by actual geometry, including at a rebased origin.
            // Keep the occluder away from the sampled pixels so this tests its shadow, not its silhouette.
            scene = Scene{};
            scene.camera.aspect = 641.f / 479.f;
            scene.camera.position = {8192000, 0, -8192000};
            scene.ambient = glm::vec3(.01f);
            scene.sunColor = glm::vec3(0);
            scene.fog = 0;
            Draw receiver, blocker;
            receiver.mesh = boxMesh({20, 20, .1f});
            receiver.position = scene.camera.position + glm::dvec3(0, -10, -8);
            blocker.mesh = boxMesh({.7f, 1.f, .7f});
            blocker.position = scene.camera.position + glm::dvec3(1.5, -.5, -6.5);
            scene.draws = {receiver, blocker};
            scene.lights = {{scene.camera.position + glm::dvec3(3, 0, -5), {12, 8, 4}, 10}};
            for (int i = 0; i < 4; ++i) renderer.draw(scene);
            plain = capture("yonder-local-shadow.bmp");
            scene.draws[1].flags |= NoShadowCast;
            outlined = capture("yonder-local-unshadowed.bmp");
            int shadowed = pixel(plain, plain->w / 2, plain->h / 2)[0];
            int lit = pixel(outlined, outlined->w / 2, outlined->h / 2)[0];
            std::cout << "Local shadow receiver: occluded=" << shadowed << " clear=" << lit << '\n';
            require(lit > shadowed + 40, "local light leaked through its occluder");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            {
                // The local avatar is hidden in first person but still casts
                // shadows from placed lamps. Only its own carried light may
                // omit that body from the local shadow map.
                scene.draws = {receiver, blocker};
                scene.draws[1].reflectionOnly = true;
                plain = capture("yonder-local-player-world-light.bmp");
                int playerShadow = pixel(plain, plain->w / 2, plain->h / 2)[0];
                SDL_FreeSurface(plain);
                scene.lights[0].excludeLocalPlayer = true;
                plain = capture("yonder-local-player-carried-light.bmp");
                int carriedLit = pixel(plain, plain->w / 2, plain->h / 2)[0];
                SDL_FreeSurface(plain);
                scene.draws[1].reflectionOnly = false;
                plain = capture("yonder-carried-light-scenery-shadow.bmp");
                int sceneryShadow = pixel(plain, plain->w / 2, plain->h / 2)[0];
                SDL_FreeSurface(plain);
                std::cout << "Carried light receiver: avatar=" << playerShadow
                          << " excluded=" << carriedLit << " scenery=" << sceneryShadow << '\n';
                require(lit > playerShadow + 40, "placed lamp stopped receiving the local player's shadow");
                require(carriedLit > playerShadow + 40 && std::abs(carriedLit - lit) <= 4,
                        "local player's hidden body blocked its carried light");
                require(carriedLit > sceneryShadow + 40,
                        "carried light leaked through ordinary scenery");
            }
            scene.lights.clear();
            scene.sunColor = glm::vec3(1);
            scene.sunDirection = glm::normalize(glm::vec3(1, 0, 1));
            {
                scene.draws = {receiver, blocker};
                scene.draws[1].reflectionOnly = true;
                plain = capture("yonder-local-player-sun-shadow.bmp");
                scene.draws[1].flags |= NoShadowCast;
                outlined = capture("yonder-local-player-sun-unshadowed.bmp");
                int playerShadow = pixel(plain, plain->w / 2, plain->h / 2)[0];
                int sunlight = pixel(outlined, outlined->w / 2, outlined->h / 2)[0];
                require(sunlight > playerShadow + 40,
                        "local player's hidden body stopped casting its directional shadow");
                SDL_FreeSurface(plain);
                SDL_FreeSurface(outlined);
            }
            blocker.flags = Groundcover;
            auto windPage = std::make_shared<StaticPage>();
            windPage->draws = {blocker};
            scene.draws = {receiver};
            scene.staticPages = {windPage};
            plain = capture("yonder-plant-shadow.bmp");
            scene.staticPages.clear();
            outlined = capture("yonder-plant-removed.bmp");
            shadowed = pixel(plain, plain->w / 2, plain->h / 2)[0];
            lit = pixel(outlined, outlined->w / 2, outlined->h / 2)[0];
            require(lit > shadowed + 40, "near vegetation shadow missing or left behind in the static cache");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // Exercise the production rain mesh/shader at both ends of the weather scale.
            scene = Scene{};
            scene.occlusion = false; // Soft particles still require current opaque depth.
            scene.camera.aspect = 641.f / 479.f;
            scene.camera.position = {8192000, 0, -8192000};
            scene.sky = glm::vec3(.02f);
            scene.ambient = glm::vec3(.5f);
            scene.sunColor = glm::vec3(0);
            scene.fog = 0;
            scene.time = 1.25f;
            Draw rainDraw;
            rainDraw.mesh = rainVolumeMesh();
            rainDraw.position = scene.camera.position;
            rainDraw.flags = Rain | ViewModel | Transparent | NoShadowCast;
            rainDraw.color.a = 0; // The shared precipitation shader uses alpha as the snow fraction.
            scene.draws = {rainDraw};
            plain = capture("yonder-rain-clear.bmp");
            scene.rain = .25f;
            outlined = capture("yonder-rain-light.bmp");
            int lightRainPixels = changedPixels(plain, outlined);
            SDL_FreeSurface(outlined);
            scene.rain = 1;
            outlined = capture("yonder-rain-storm.bmp");
            int stormPixels = changedPixels(plain, outlined);
            std::cout << "Rain coverage: light=" << lightRainPixels << " storm=" << stormPixels << '\n';
            require(lightRainPixels > 10 && stormPixels > lightRainPixels * 4,
                    "maximum weather did not produce substantially denser visible rain");
            // The isolated precipitation shader must retain sparse local-light
            // slots, including one after seven inactive slots.
            for (size_t activeSlot : {size_t(0), size_t(7)}) {
                scene.lights.resize(8);
                for (auto& light : scene.lights) light.radius = 0;
                scene.lights[activeSlot] = {scene.camera.position + glm::dvec3(0, 0, -3), {12, 8, 4}, 15};
                auto* illuminated = capture("yonder-rain-light-slots.bmp");
                require(changedPixels(outlined, illuminated) > 10,
                        "precipitation lost lighting from a sparse local-light slot");
                SDL_FreeSurface(illuminated);
            }
            scene.lights.clear();
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            Draw shelter;
            shelter.mesh = boxMesh({100, 100, .1f});
            shelter.position = scene.camera.position + glm::dvec3(0, -50, -.3);
            scene.draws = {shelter};
            plain = capture("yonder-rain-occluder.bmp");
            scene.draws.push_back(rainDraw);
            outlined = capture("yonder-rain-behind-occluder.bmp");
            require(changedPixels(plain, outlined) < stormPixels / 50,
                    "rain leaked through foreground opaque depth with occlusion disabled");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            {
                // A candle's emitting surface remains visible once its authored
                // nine-centimetre flame becomes smaller than a screen pixel.
                // Its small distant glint must still obey ordinary opaque depth.
                const Scene previousScene = scene;
                scene = Scene{};
                scene.occlusion = false;
                scene.camera.aspect = 641.f / 479.f;
                scene.camera.position = {0, .045, 0};
                scene.sky = glm::vec3(.005f);
                scene.ambient = scene.sunColor = glm::vec3(0);
                scene.fog = 0;
                scene.time = 1.25f;
                auto flameMesh = std::make_shared<Mesh>();
                for (const auto uv : {glm::vec2(0, 0), glm::vec2(1, 0),
                                      glm::vec2(1, 1), glm::vec2(0, 1)}) {
                    Vertex vertex;
                    vertex.position = {uv.x - .5f, uv.y, 0};
                    vertex.normal = {0, 0, 1};
                    vertex.uv = uv;
                    flameMesh->vertices.push_back(vertex);
                }
                flameMesh->indices = {0, 1, 2, 0, 2, 3};
                flameMesh->bounds();
                Draw flame;
                flame.mesh = flameMesh;
                flame.scale = {.09f * .65f, .09f, 1};
                flame.flags = Transparent | Unlit | Flame | Billboard | NoShadowCast;
                flame.color = {1, 1, 1, .618f};
                Draw wall;
                wall.mesh = boxMesh({4, 4, .2f});
                wall.flags = Unlit | NoShadowCast;
                wall.color = {.02f, .02f, .02f, 1};
                auto *emptyScene = capture("yonder-distant-flame-empty.bmp");
                const int renderHeight = emptyScene->h;
                SDL_FreeSurface(emptyScene);
                for (double distance : {.75, 6., 60., 120.}) {
                    flame.position = {0, 0, -distance};
                    wall.position = {0, -2, -distance * .5};
                    const double metresPerPixel =
                        2 * distance * std::tan(scene.camera.fov * .5f) / renderHeight;
                    for (double pixelOffset : {0., .25, .5, .75}) {
                        scene.camera.position.x = pixelOffset * metresPerPixel;
                        scene.draws.clear();
                        auto *background = capture("yonder-distant-flame-background.bmp");
                        scene.draws = {flame};
                        auto *visible = capture("yonder-distant-flame-visible.bmp");
                        const int flamePixels = changedPixels(background, visible);
                        std::cout << "Candle: distance=" << distance << " pixel offset="
                                  << pixelOffset << " visible=" << flamePixels << '\n';
                        require(flamePixels > 0, "subpixel distant candle flame disappeared");
                        SDL_FreeSurface(background);
                        SDL_FreeSurface(visible);
                        scene.draws = {wall};
                        auto *occluder = capture("yonder-distant-flame-wall.bmp");
                        scene.draws.push_back(flame);
                        auto *hidden = capture("yonder-distant-flame-hidden.bmp");
                        require(changedPixels(occluder, hidden) == 0,
                                "distant candle glint leaked through an opaque wall");
                        SDL_FreeSurface(occluder);
                        SDL_FreeSurface(hidden);
                    }
                }
                // Five differently phased flames share one transparent batch,
                // as in the gate-side timeout. Sweep through partial occlusion
                // and pixel boundaries at both native and FSR render sizes.
                for (float scale : {1.f, .5f}) {
                    if (scale < 1 && !renderer.capabilities().fsr2) continue;
                    renderer.setRenderScale(scale);
                    for (int frame = 0; frame < 96; ++frame) {
                        scene.time = frame / 30.f;
                        scene.camera.position = {std::sin(frame * .19) * .12, .045, frame * .003};
                        scene.camera.yaw = std::sin(frame * .11) * .02f;
                        scene.draws.clear();
                        for (int i = 0; i < 5; ++i) {
                            flame.position = {(i - 2) * .15, 0, -6 - i * 25.};
                            flame.color.a = i * .618f;
                            scene.draws.push_back(flame);
                        }
                        wall.position = {std::sin(frame * .13) * 3, -2, -3};
                        scene.draws.push_back(wall);
                        renderer.draw(scene);
                    }
                    std::cout << "Flame batch motion/occlusion sweep: render scale=" << scale << '\n';
                }
                renderer.setRenderScale(1.f);
                scene = previousScene;
            }
            // Water must be composed before precipitation regardless of resource IDs,
            // while still hiding transparent effects beneath its surface.
            const Scene previousWeatherScene = scene;
            scene.camera.position.y = 6;
            scene.camera.pitch = -1.570796327f;
            scene.waterHeight = 0;
            for (bool waterFirst : {false, true}) {
                Draw lake, precipitation = rainDraw;
                lake.flags = Water | Transparent | NoShadowCast;
                lake.position = {scene.camera.position.x - 100, 0, scene.camera.position.z - 100};
                if (waterFirst) lake.mesh = waterPatch(1);
                precipitation.mesh = rainVolumeMesh();
                precipitation.position = scene.camera.position;
                if (!waterFirst) lake.mesh = waterPatch(1);
                Draw particle = lake;
                particle.mesh = waterPatch(1);
                particle.flags = Transparent | Unlit | NoShadowCast;
                particle.color = {.9f, .1f, .05f, .7f};
                for (bool occlusion : {false, true}) {
                    scene.occlusion = occlusion;
                    scene.rain = 1;
                    scene.snow = 0;
                    scene.draws = {lake};
                    plain = capture("yonder-lake-clear.bmp");
                    for (bool snow : {false, true}) {
                        scene.rain = snow ? 0 : 1;
                        scene.snow = snow ? 1 : 0;
                        precipitation.color.a = snow ? 1 : 0;
                        scene.draws = {precipitation, lake};
                        outlined = capture("yonder-lake-precipitation.bmp");
                        const int visible = changedPixels(plain, outlined);
                        std::cout << (snow ? "Snow" : "Rain") << " over water: water first=" << waterFirst
                                  << " occlusion=" << occlusion << " pixels=" << visible << '\n';
                        require(visible > 100, "water covered foreground precipitation");
                        if (const char *directory = std::getenv("YONDER_GPU_WEATHER_CAPTURES")) {
                            std::filesystem::create_directories(directory);
                            auto path = std::filesystem::path(directory) /
                                (std::string(snow ? "snow" : "rain") + "-water-first-" +
                                 std::to_string(waterFirst) + "-occlusion-" + std::to_string(occlusion) + ".bmp");
                            SDL_SaveBMP(outlined, path.string().c_str());
                        }
                        SDL_FreeSurface(outlined);
                    }
                    scene.rain = 1;
                    scene.snow = 0;
                    particle.position.y = 2;
                    scene.draws = {lake, particle};
                    outlined = capture("yonder-lake-front-particle.bmp");
                    require(changedPixels(plain, outlined) > 10000, "water covered a foreground transparent effect");
                    SDL_FreeSurface(outlined);
                    particle.position.y = -2;
                    scene.draws = {lake, particle};
                    outlined = capture("yonder-lake-submerged-particle.bmp");
                    require(changedPixels(plain, outlined) == 0, "transparent effect beneath water leaked through");
                    SDL_FreeSurface(plain);
                    SDL_FreeSurface(outlined);
                    Draw ground = lake;
                    ground.flags = Unlit | NoShadowCast;
                    ground.position.y = 3;
                    ground.color = {.08f, .12f, .04f, 1};
                    scene.draws = {lake, ground};
                    plain = capture("yonder-lake-foreground-ground.bmp");
                    particle.position.y = 2;
                    scene.draws.push_back(particle);
                    outlined = capture("yonder-lake-occluded-effect.bmp");
                    require(changedPixels(plain, outlined) == 0, "transparent effect leaked through foreground ground");
                    SDL_FreeSurface(plain);
                    SDL_FreeSurface(outlined);
                }
            }
            // Production splash rings must stay above animated lake crests,
            // including when their terrain page describes a deep seabed.
            scene = Scene{};
            scene.camera.aspect = 641.f / 479.f;
            scene.camera.position = {2, 4, -2};
            scene.camera.pitch = -1.570796327f;
            scene.fog = 0;
            scene.sky = glm::vec3(.02f);
            scene.ambient = glm::vec3(.5f);
            scene.sunColor = glm::vec3(0);
            scene.waterHeight = 0;
            scene.rain = 1;
            auto splashPage = std::make_shared<TerrainPage>();
            splashPage->width = splashPage->height = 1;
            splashPage->minimum = splashPage->maximum = -80;
            for (uint32_t corner = 0; corner < terrainHeightWords; ++corner)
                splashPage->words[corner] = glm::floatBitsToUint(-80.f);
            Draw splashes;
            splashes.mesh = groundDustMesh();
            splashes.terrain = splashPage;
            splashes.flags = Terrain | RainSplash | Transparent | NoShadowCast;
            splashes.color = {0, 0, 1, 1};
            Draw movingLake;
            auto waveMesh = waterPatch(64);
            for (auto& vertex : waveMesh->vertices)
                vertex.position = (vertex.position - glm::vec3(100, 0, 100)) * .4f;
            waveMesh->bounds();
            movingLake.mesh = waveMesh;
            movingLake.flags = Water | NoShadowCast;
            for (bool occlusion : {false, true}) {
                scene.occlusion = occlusion;
                for (float time : {0.f, .25f, .75f, 1.25f}) {
                    scene.time = time;
                    scene.draws.clear();
                    plain = capture("yonder-splash-empty.bmp");
                    scene.draws = {splashes};
                    outlined = capture("yonder-splash-reference.bmp");
                    int reference = changedPixels(plain, outlined);
                    SDL_FreeSurface(plain);
                    SDL_FreeSurface(outlined);
                    scene.draws = {movingLake};
                    plain = capture("yonder-splash-wave.bmp");
                    scene.draws.push_back(splashes);
                    outlined = capture("yonder-splash-wave-rings.bmp");
                    int visible = changedPixels(plain, outlined);
                    std::cout << "Wave splash visibility: occlusion=" << occlusion << " time=" << time
                              << " reference=" << reference << " visible=" << visible << '\n';
                    require(reference > 100, "deep lake splash bounds hide the water surface");
                    require(visible > reference * .85, "lake wave crests clip their splash rings");
                    SDL_FreeSurface(plain);
                    SDL_FreeSurface(outlined);
                }
            }
            // Dry-ground rings still use the terrain height and retain their
            // placement when the water plane moves farther below that terrain.
            auto drySplashPage = std::make_shared<TerrainPage>();
            drySplashPage->width = drySplashPage->height = 1;
            splashes.terrain = drySplashPage;
            scene.draws = {splashes};
            scene.waterHeight = -.5f;
            plain = capture("yonder-splash-dry-ground.bmp");
            scene.waterHeight = -5;
            outlined = capture("yonder-splash-lowered-water.bmp");
            require(changedPixels(plain, outlined) == 0, "lake waves moved dry-ground splash rings");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            scene = previousWeatherScene;
            // Wind-blown sand used to hang Radeon/Metal inside the general
            // transparent shader, including fully discarded particles at zero wind.
            // Exercise the production mesh/terrain placement as the camera moves.
            {
                const auto savedScene = scene;
                scene = Scene{};
                scene.camera.aspect = 641.f / 479.f;
                scene.camera.position = {2, 1.5, 2};
                scene.camera.pitch = -.25f;
                scene.fog = 0;
                scene.sky = glm::vec3(.02f);
                scene.ambient = glm::vec3(1);
                scene.sunColor = glm::vec3(0);
                scene.waterHeight = -5;
                auto dustPage = std::make_shared<TerrainPage>();
                dustPage->width = dustPage->height = 1;
                dustPage->words[terrainTileWord(0, 0)] = 2; // Sand
                Draw dust;
                dust.mesh = groundDustMesh();
                dust.terrain = dustPage;
                dust.flags = Terrain | GroundDust | Transparent | NoShadowCast;
                dust.color = {0, 0, 1, 1};
                scene.time = .75f;
                plain = capture("yonder-dust-empty.bmp");
                scene.draws = {dust};
                scene.wind = 0;
                outlined = capture("yonder-dust-calm.bmp");
                require(changedPixels(plain, outlined) == 0, "sand dust remained visible without wind");
                SDL_FreeSurface(outlined);
                scene.wind = 1;
                outlined = capture("yonder-dust-windy.bmp");
                require(changedPixels(plain, outlined) > 20, "wind-blown sand dust disappeared");
                SDL_FreeSurface(outlined);
                scene.surfaceWetness = 1;
                outlined = capture("yonder-dust-wet.bmp");
                require(changedPixels(plain, outlined) == 0, "wet sand still emitted dust");
                SDL_FreeSurface(outlined);
                SDL_FreeSurface(plain);
                scene.surfaceWetness = 0;
                Draw wall;
                wall.mesh = boxMesh({20, 10, .2f});
                wall.position = {2, -2, .5};
                wall.flags = Unlit | NoShadowCast;
                scene.draws = {wall};
                plain = capture("yonder-dust-wall.bmp");
                scene.draws.push_back(dust);
                outlined = capture("yonder-dust-occluded.bmp");
                require(changedPixels(plain, outlined) == 0, "sand dust leaked through opaque foreground geometry");
                SDL_FreeSurface(plain);
                SDL_FreeSurface(outlined);
                scene.draws = {dust};
                for (float scale : {1.f, .5f}) {
                    if (scale < 1 && !renderer.capabilities().fsr2) continue;
                    renderer.setRenderScale(scale);
                    for (int frame = 0; frame < 48; ++frame) {
                        scene.time = frame / 30.f;
                        scene.camera.position.x = 2 + std::sin(frame * .17) * .3;
                        scene.camera.pitch = frame % 2 ? 0 : -.25f;
                        scene.wind = frame % 3 ? 1 : 0;
                        renderer.draw(scene);
                    }
                }
                renderer.setRenderScale(1.f);
                scene = savedScene;
            }
            // Nearby strand placement must respect the resident terrain material mask.
            scene.draws.clear();
            scene.rain = 0;
            auto grassPage = std::make_shared<TerrainPage>();
            grassPage->width = grassPage->height = 1;
            Draw grass;
            grass.mesh = grassVolumeMesh();
            grass.terrain = grassPage;
            grass.flags = Terrain | GrassBlades | NoShadowCast;
            grass.color = {0, 0, 1, 1};
            grass.position = scene.camera.position + glm::dvec3(-2, -.5, -2);
            plain = capture("yonder-strands-clear.bmp");
            scene.draws = {grass};
            outlined = capture("yonder-strands-grass.bmp");
            require(changedPixels(plain, outlined) > 1000, "near grass strand volume was missing");
            SDL_FreeSurface(outlined);
            auto sandPage = std::make_shared<TerrainPage>();
            sandPage->width = sandPage->height = 1;
            sandPage->words[terrainTileWord(0, 0)] = 2;
            scene.draws[0].terrain = sandPage;
            outlined = capture("yonder-strands-sand.bmp");
            require(changedPixels(plain, outlined) == 0, "grass strands grew through non-grass terrain");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // The shared fine grid must change real terrain geometry/lighting and
            // settle completely on occupied tiles, even at a rebased origin.
            scene.camera.position.y = 1;
            scene.camera.pitch = -.35f;
            scene.sunColor = glm::vec3(.8f);
            scene.sunDirection = glm::normalize(glm::vec3(.4f, .4f, .8f));
            Draw relief;
            relief.mesh = terrainReliefMesh(SurfaceMaterial{});
            relief.terrain = grassPage;
            relief.position = scene.camera.position + glm::dvec3(-2, -1, -2);
            relief.flags = Terrain | TerrainRelief;
            relief.color = {0, 0, 1, 1};
            scene.draws = {relief};
            plain = capture("yonder-ground-flat.bmp");
            scene.terrainRelief = true;
            outlined = capture("yonder-ground-relief.bmp");
            require(changedPixels(plain, outlined) > 100, "wild ground retained its flat silhouette and normals");
            if (const char *directory = std::getenv("YONDER_GPU_RELIEF_CAPTURES")) {
                std::filesystem::create_directories(directory);
                SDL_SaveBMP(plain, (std::filesystem::path(directory) / "flat.bmp").string().c_str());
                SDL_SaveBMP(outlined, (std::filesystem::path(directory) / "displaced.bmp").string().c_str());
            }
            // Padding vertices are hidden from drawing but describe real adjacent
            // ground. Their draw-mask bit must not create flat strips at chunk seams.
            auto paddedPage = std::make_shared<TerrainPage>();
            paddedPage->width = paddedPage->height = 1;
            for (int edge = -1; edge <= 32; ++edge) {
                paddedPage->words[terrainTileWord(-1, edge)] = 256;
                paddedPage->words[terrainTileWord(edge, -1)] = 256;
                paddedPage->words[terrainTileWord(32, edge)] = 256;
                paddedPage->words[terrainTileWord(edge, 32)] = 256;
            }
            scene.draws[0].terrain = paddedPage;
            auto *boundaryRelief = capture("yonder-ground-chunk-boundary.bmp");
            require(changedPixels(outlined, boundaryRelief) == 0,
                    "terrain page padding flattened real ground at chunk boundaries");
            SDL_FreeSurface(boundaryRelief);
            SDL_FreeSurface(outlined);
            auto settledPage = std::make_shared<TerrainPage>();
            settledPage->width = settledPage->height = 1;
            settledPage->words[terrainTileWord(0, 0)] = 512;
            scene.draws[0].terrain = settledPage;
            outlined = capture("yonder-ground-settled.bmp");
            require(changedPixels(plain, outlined) == 0, "ground relief lifted a settled structure tile");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // Clutter adds solid silhouettes and respects the same occupied-tile
            // mask in both the main and shadow passes.
            scene.draws[0].terrain = grassPage;
            plain = capture("yonder-clutter-ground.bmp");
            Draw clutter;
            clutter.mesh = groundClutterMesh(0, SurfaceMaterial{});
            clutter.terrain = grassPage;
            clutter.position = relief.position;
            clutter.flags = Terrain | GroundClutter;
            clutter.color = {0, 0, 1, 1};
            scene.draws.push_back(clutter);
            outlined = capture("yonder-clutter-solid.bmp");
            require(changedPixels(plain, outlined) > 500, "ground clumps did not add visible solid geometry");
            SDL_FreeSurface(outlined);
            scene.draws[1].terrain = settledPage;
            outlined = capture("yonder-clutter-settled.bmp");
            require(changedPixels(plain, outlined) == 0, "ground clumps intruded into a settled structure tile");
            SDL_FreeSurface(plain);
            SDL_FreeSurface(outlined);
            // Coarse material selection is independent of TerrainPage storage.
            // A shoreline cuts through blades/clumps. Their genuine projection is
            // central; per-vertex rejection used to pull triangles to the viewport rim.
            scene = Scene{};
            scene.camera.position = {2, 3, 5};
            scene.camera.pitch = -.2f;
            scene.camera.aspect = 641.f / 479.f;
            scene.fog = 0; scene.occlusion = false; scene.waterHeight = 0;
            scene.ambient = glm::vec3(1);
            auto shorePage = std::make_shared<TerrainPage>();
            for (uint32_t y = 0; y <= 32; ++y) for (uint32_t x = 0; x <= 32; ++x)
                shorePage->words[y * 33 + x] = glm::floatBitsToUint(float(x) * .8f - .3f);
            plain = capture("yonder-shore-empty.bmp");
            for (bool blades : {false, true}) {
                Draw shore;
                shore.mesh = blades ? grassVolumeMesh() : groundClutterMesh(0, {});
                shore.terrain = shorePage;
                shore.flags = Terrain | NoShadowCast | (blades ? GrassBlades : GroundClutter);
                shore.color = {0, 0, 1, 1};
                scene.draws = {shore};
                outlined = capture("yonder-shore-root-clipping.bmp");
                require(changedPixels(plain, outlined) > 50, "shore test has no visible surviving geometry");
                int rim = 0;
                for (int y = 0; y < plain->h; ++y) for (int x = plain->w * 9 / 10; x < plain->w; ++x)
                    if (std::abs(int(pixel(plain, x, y)[0]) - int(pixel(outlined, x, y)[0])) > 6) ++rim;
                require(rim == 0, "shore rejection stretched a triangle outside its world-space bounds");
                SDL_FreeSurface(outlined);
            }
            SDL_FreeSurface(plain);
            // Isolate coverage from projection: move the encoded primitive root
            // through the fade while keeping its rendered geometry/camera fixed.
            // Both effects must lose pixels without collapsing their silhouette.
            scene = Scene{};
            scene.camera.position = {2, 1, 6};
            scene.camera.aspect = 641.f / 479.f;
            scene.fog = 0; scene.occlusion = false; scene.waterHeight = -100;
            scene.ambient = glm::vec3(1);
            auto fadePage = std::make_shared<TerrainPage>();
            plain = capture("yonder-detail-empty.bmp");
            for (bool blades : {false, true}) {
                auto shape = boxMesh({.8f, 1, .4f});
                for (auto &v : shape->vertices) {
                    v.position += glm::vec3(2, .5f, -1);
                    v.color = glm::vec4(1);
                    v.joints = glm::uvec4(0, 0, 32768, 0);
                }
                shape->bounds();
                Draw detail;
                detail.mesh = shape; detail.terrain = fadePage;
                detail.flags = Terrain | NoShadowCast | (blades ? GrassBlades : GroundClutter);
                detail.color = {0, 0, 1, 1};
                scene.draws = {detail};
                auto *nearDetail = capture("yonder-detail-near.bmp");
                auto fadedShape = std::make_shared<Mesh>(*shape);
                fadedShape->id = resourceId();
                for (auto &v : fadedShape->vertices) v.joints.w = 32768;
                scene.draws[0].mesh = fadedShape;
                auto *farDetail = capture("yonder-detail-fade.bmp");
                int nearPixels = changedPixels(plain, nearDetail), farPixels = changedPixels(plain, farDetail);
                require(nearPixels > 300 && farPixels > nearPixels * .15 && farPixels < nearPixels * .65,
                        "ground detail did not fade pixel coverage with root distance");
                int nearTop = plain->h, farTop = plain->h;
                for (int y = 0; y < plain->h; ++y) for (int x = 0; x < plain->w; ++x) {
                    bool nearVisible = std::abs(int(pixel(plain, x, y)[0]) - int(pixel(nearDetail, x, y)[0])) > 6;
                    bool farVisible = std::abs(int(pixel(plain, x, y)[0]) - int(pixel(farDetail, x, y)[0])) > 6;
                    if (nearVisible) nearTop = std::min(nearTop, y);
                    if (farVisible) farTop = std::min(farTop, y);
                    require(!farVisible || nearVisible, "ground detail moved during its coverage fade");
                }
                require(std::abs(nearTop - farTop) <= 2, "fading ground detail sank into the floor");
                outlined = capture("yonder-detail-repeat.bmp");
                require(changedPixels(farDetail, outlined) == 0, "stationary detail fade changed between frames");
                SDL_FreeSurface(outlined);
                auto hiddenShape = std::make_shared<Mesh>(*shape);
                hiddenShape->id = resourceId();
                for (auto &v : hiddenShape->vertices) v.joints.w = 65535;
                scene.draws[0].mesh = hiddenShape;
                outlined = capture("yonder-detail-out-of-range.bmp");
                require(changedPixels(plain, outlined) == 0, "ground detail survived beyond its root draw range");
                SDL_FreeSurface(nearDetail); SDL_FreeSurface(farDetail); SDL_FreeSurface(outlined);
                if (!blades) {
                    // Move the camera while holding the clump root fixed. Shift
                    // only this synthetic box's vertices to keep its projection
                    // identical, isolating coverage from perspective and motion.
                    auto atDistance = [&](float distance, uint32_t rootZ = 0) {
                        auto proxy = std::make_shared<Mesh>(*shape);proxy->id = resourceId();
                        const float root = -float(rootZ) * (4.f / 65535.f);
                        const float cameraZ = root + distance;
                        for (auto& vertex : proxy->vertices) {
                            vertex.position.z += cameraZ - 6;
                            vertex.joints.w = rootZ;
                        }
                        proxy->bounds();scene.draws[0].mesh = proxy;
                        scene.camera.position.z = cameraZ;
                        return capture("yonder-clutter-gradual-fade.bmp");
                    };
                    int previousPixels = 0, fullPixels = 0;
                    for (float distance : {2.f, 4.f, 6.f, 8.f, 10.f}) {
                        auto* faded = atDistance(distance);
                        const int count = changedPixels(plain, faded);
                        if (distance == 2) {fullPixels = count;require(count > 300, "clutter fade fixture is empty");}
                        else {
                            require(count <= previousPixels, "a fixed clump gained coverage as the camera moved away");
                            require(previousPixels - count < fullPixels * .45,
                                    "clutter still appears in a narrow synchronized distance band");
                        }
                        if (distance == 4)
                            require(count < fullPixels * .95, "clutter onset was not spread inside its existing radius");
                        if (distance == 10)require(count == 0, "gradual clutter fade expanded the draw radius");
                        previousPixels = count;SDL_FreeSurface(faded);
                    }
                    auto* firstRoot = atDistance(6);
                    auto* secondRoot = atDistance(6,32768);
                    require(std::abs(changedPixels(plain,firstRoot)-changedPixels(plain,secondRoot))>fullPixels*.1,
                            "clutter roots share the same synchronized fade onset");
                    scene.camera.position += glm::dvec3(512,0,-512);
                    scene.draws[0].position += glm::dvec3(512,0,-512);
                    auto* rebasedDetail = capture("yonder-clutter-fade-rebased.bmp");
                    require(changedPixels(secondRoot,rebasedDetail)==0,"origin rebasing reshuffled clump fade profiles");
                    SDL_FreeSurface(firstRoot);SDL_FreeSurface(secondRoot);SDL_FreeSurface(rebasedDetail);
                    scene.draws[0].position = {0,0,0};scene.camera.position = {2,1,6};
                }
            }
            SDL_FreeSurface(plain);
            // Three matching tiles should cut back the odd tile's corner, while
            // keeping its centre intact. Solid colours isolate the blend shape
            // from texture detail, lighting, vegetation and surface relief.
            scene = Scene{};
            scene.camera.position = {4, 10, -4};
            scene.camera.pitch = -1.5707f;
            scene.camera.aspect = 641.f / 479.f;
            scene.fog = 0; scene.occlusion = false; scene.terrainRelief = false;
            auto blendPage = std::make_shared<TerrainPage>();
            blendPage->width = blendPage->height = 2;
            for (int y = -1; y <= 32; ++y) for (int x = -1; x <= 32; ++x)
                blendPage->words[terrainTileWord(x, y)] = x <= 0 && y <= 0 ? 3u : 1u;
            auto blendMesh = std::make_shared<Mesh>();
            for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x) {
                auto first = uint32_t(blendMesh->vertices.size());
                for (auto offset : {glm::vec2(0, 0), glm::vec2(1, 0), glm::vec2(1, 1), glm::vec2(0, 1)}) {
                    Vertex v;
                    glm::vec2 tile = glm::vec2(x, y) + offset;
                    v.position = {tile.x * 4, 0, -tile.y * 4};
                    v.normal = {0, 1, 0}; v.uv = tile * 2.f;
                    v.joints = {x, y, 0, 0};
                    blendMesh->vertices.push_back(v);
                }
                for (auto index : {0u, 1u, 2u, 0u, 2u, 3u}) blendMesh->indices.push_back(first + index);
            }
            blendMesh->bounds();
            auto blendArray = std::make_shared<Texture>();
            blendArray->array = true; blendArray->layers = 6; blendArray->rgba.clear();
            auto blendDetail = std::make_shared<Texture>();
            blendDetail->array = true; blendDetail->srgb = false; blendDetail->layers = 6; blendDetail->rgba.clear();
            for (int i = 0; i < 6; ++i) {
                blendArray->rgba.insert(blendArray->rgba.end(), {uint8_t(i == 3 ? 0 : 255), 0, uint8_t(i == 3 ? 255 : 0), 255});
                blendDetail->rgba.insert(blendDetail->rgba.end(), {128, 128, 230, 128});
            }
            blendMesh->material.terrainArray = blendArray;
            blendMesh->material.terrainDetail = blendDetail;
            Draw blendDraw;
            blendDraw.mesh = blendMesh; blendDraw.terrain = blendPage;
            blendDraw.flags = Terrain | Unlit | NoShadowCast;
            scene.draws = {blendDraw};
            plain = capture("yonder-terrain-corners.bmp");
            // Force the fallback using an object-map flag that terrain overrides.
            // Blended terrain must keep the same pixels through specialization.
            scene.draws[0].flags |= HasOrmMap;
            auto* generalGround = capture("yonder-terrain-corners-general.bmp");
            for (int y = 0; y < plain->h; ++y)
                require(std::memcmp(pixel(plain, 0, y), pixel(generalGround, 0, y), plain->w * 4) == 0,
                        "solid ground specialization changed material blending");
            SDL_FreeSurface(generalGround);
            scene.draws[0].flags &= ~HasOrmMap;
            auto groundPixel = [&](SDL_Surface *surface, float x, float y) {
                glm::vec4 clip = scene.camera.viewProjection() * glm::vec4(glm::dvec3(x, 0, -y) - scene.camera.position, 1);
                return pixel(surface, int((clip.x / clip.w * .5f + .5f) * surface->w),
                             int((clip.y / clip.w * .5f + .5f) * surface->h));
            };
            const auto *cornerPixel = groundPixel(plain, 3.7f, 3.7f);
            const auto *centrePixel = groundPixel(plain, 2, 2);
            std::cout << "Terrain corner RGB: " << int(cornerPixel[0]) << ',' << int(cornerPixel[1]) << ',' << int(cornerPixel[2]) << '\n';
            require(cornerPixel[0] > cornerPixel[2] + 40, "matching neighbours did not round off the odd terrain corner");
            require(centrePixel[2] > 150 && centrePixel[0] < 30, "corner blending erased the tile centre");
            if (const char *directory = std::getenv("YONDER_GPU_BLEND_CAPTURES")) {
                std::filesystem::create_directories(directory);
                SDL_SaveBMP(plain, (std::filesystem::path(directory) / "corners.bmp").string().c_str());
            }
            // Split the same ground at the material junction. Each page supplies
            // its neighbour halo; moving the junction onto a page seam must be exact.
            scene.draws.clear();
            for (int side = 0; side < 2; ++side) {
                auto halfMesh = std::make_shared<Mesh>();
                halfMesh->material = blendMesh->material;
                for (int y = 0; y < 2; ++y) {
                    for (int i = 0; i < 4; ++i) {
                        auto v = blendMesh->vertices[(y * 2 + side) * 4 + i];
                        v.position.x -= side * 4; v.uv.x -= side * 2; v.joints.x = 0;
                        halfMesh->vertices.push_back(v);
                    }
                    for (auto index : {0u, 1u, 2u, 0u, 2u, 3u}) halfMesh->indices.push_back(y * 4 + index);
                }
                halfMesh->bounds();
                auto halfPage = std::make_shared<TerrainPage>();
                halfPage->width = 1; halfPage->height = 2;
                for (int y = -1; y <= 32; ++y) for (int x = -1; x <= 32; ++x)
                    halfPage->words[terrainTileWord(x, y)] = x + side <= 0 && y <= 0 ? 3u : 1u;
                auto halfDraw = blendDraw;
                halfDraw.mesh = halfMesh; halfDraw.terrain = halfPage; halfDraw.position.x = side * 4;
                scene.draws.push_back(halfDraw);
            }
            outlined = capture("yonder-terrain-corners-page-seam.bmp");
            require(changedPixels(plain, outlined) == 0, "terrain corner blending changed at a page seam");
            SDL_FreeSurface(outlined);
            scene.draws = {blendDraw};
            scene.camera.position += glm::dvec3(512, 0, -512);
            scene.draws[0].position += glm::dvec3(512, 0, -512);
            outlined = capture("yonder-terrain-corners-rebased.bmp");
            require(changedPixels(plain, outlined) == 0, "terrain blending jumped on origin rebasing");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            // Rock's triplanar pass must preserve the same corner blend. A
            // per-tile outcrop ID used to overwrite it with a square boundary.
            {
                auto rockMesh = std::make_shared<Mesh>(*blendMesh); rockMesh->id = resourceId();
                auto colors = std::make_shared<Texture>(); colors->array = true; colors->layers = 22; colors->rgba.clear();
                auto details = std::make_shared<Texture>(); details->array = true; details->srgb = false;
                details->layers = 22; details->rgba.clear();
                for (int i = 0; i < 22; ++i) {
                    colors->rgba.insert(colors->rgba.end(), {uint8_t(i == 12 ? 0 : 255), 0, uint8_t(i == 12 ? 255 : 0), 255});
                    details->rgba.insert(details->rgba.end(), {128,128,230,128});
                }
                rockMesh->material.terrainArray = colors; rockMesh->material.terrainDetail = details;
                auto rockPage = std::make_shared<TerrainPage>(*blendPage); rockPage->id = resourceId();
                for (int y=-1;y<=32;++y) for (int x=-1;x<=32;++x)
                    rockPage->words[terrainTileWord(x,y)] = x<=0 && y<=0 ? 12u : 13u;
                auto rockDraw = blendDraw; rockDraw.mesh=rockMesh; rockDraw.terrain=rockPage;
                scene.camera.position = {4,10,-4}; scene.draws = {rockDraw};
                auto* rock = capture("yonder-outcrop-corners.bmp");
                const auto* centre=groundPixel(rock,2,2); const auto* corner=groundPixel(rock,3.7f,3.7f);
                require(centre[2]>150 && centre[0]<30, "outcrop blend erased limestone centre");
                require(corner[0]>corner[2]+40, "triplanar rock restored a square outcrop corner");
                // Both sides of the actual tile edge must contain both minerals.
                for(float x : {3.98f,4.02f}) {
                    const auto* edge=groundPixel(rock,x,2);
                    require(edge[0]>35 && edge[2]>35, "rock material switched abruptly at the tile boundary");
                }
                scene.camera.position += glm::dvec3(512,0,-512);
                scene.draws[0].position += glm::dvec3(512,0,-512);
                auto* rebased=capture("yonder-outcrop-corners-rebased.bmp");
                require(changedPixels(rock,rebased)==0, "outcrop blend jumped on origin rebasing");
                SDL_FreeSurface(rock); SDL_FreeSurface(rebased);
            }
            // Real scree has distinctive large stones. Its two-metre repeats
            // must lose their correlation, while page splits/rebases preserve
            // the same colour, packed normals and parallax footprint.
            {
                const auto assets = std::filesystem::path(__FILE__).parent_path().parent_path() / "assets";
                auto scree = readTexture((assets / "scree.jpg").string());
                auto screeDetail = readTexture((assets / "scree_detail.png").string(), false);
                auto asTerrainArray = [](const std::shared_ptr<Texture>& texture) {
                    auto array = std::make_shared<Texture>();
                    array->width = texture->width; array->height = texture->height;
                    array->srgb = texture->srgb; array->array = true; array->layers = 17;
                    array->rgba.clear();
                    for (int i = 0; i < array->layers; ++i)
                        array->rgba.insert(array->rgba.end(), texture->rgba.begin(), texture->rgba.end());
                    return array;
                };
                auto screeMesh = std::make_shared<Mesh>(*blendMesh);
                screeMesh->id = resourceId();
                screeMesh->material.terrainArray = asTerrainArray(scree);
                screeMesh->material.terrainDetail = asTerrainArray(screeDetail);
                auto screePage = std::make_shared<TerrainPage>(*blendPage);
                screePage->id = resourceId();
                for (int y = -1; y <= 32; ++y) for (int x = -1; x <= 32; ++x)
                    screePage->words[terrainTileWord(x, y)] = 16;
                Draw screeDraw = blendDraw;
                screeDraw.mesh = screeMesh; screeDraw.terrain = screePage;
                scene = Scene{};
                scene.camera.aspect = 641.f / 479.f;
                scene.camera.position = {4, 479 / (128 * std::tan(scene.camera.fov * .5f)), -4};
                scene.camera.pitch = -1.5707f;
                scene.fog = 0; scene.occlusion = false; scene.terrainRelief = false;
                scene.draws = {screeDraw};
                // The real texture arrays exceed one frame's upload budget;
                // allow the small terrain page to become resident as well.
                for (int i = 0; i < 3; ++i) renderer.draw(scene);
                plain = capture("yonder-scree-varied.bmp");

                auto repeatedMesh = std::make_shared<Mesh>(*screeMesh);
                repeatedMesh->id = resourceId(); repeatedMesh->material = {};
                repeatedMesh->material.albedo = scree;
                Draw repeated = screeDraw;
                repeated.mesh = repeatedMesh; repeated.terrain.reset();
                repeated.flags = Unlit | NoShadowCast;
                scene.draws = {repeated};
                outlined = capture("yonder-scree-repeated.bmp");
                auto repeatCorrelation = [&](SDL_Surface* image) {
                    // Two metres spans exactly 128 pixels at this camera. Local
                    // differences reject the existing slow macro colour tint.
                    double aa = 0, bb = 0, ab = 0;
                    for (int y = 60; y < image->h - 60; ++y)
                        for (int x = 96; x < image->w - 96 - 128; ++x) {
                            double a = int(pixel(image, x + 1, y)[0]) - int(pixel(image, x, y)[0]);
                            double b = int(pixel(image, x + 129, y)[0]) - int(pixel(image, x + 128, y)[0]);
                            aa += a * a; bb += b * b; ab += a * b;
                        }
                    require(aa > 10000 && bb > 10000, "scree repetition fixture rendered no texture detail");
                    return ab / std::sqrt(aa * bb);
                };
                double repeatedCorrelation = repeatCorrelation(outlined), variedCorrelation = repeatCorrelation(plain);
                std::cout << "Scree repeat correlation: tiled=" << repeatedCorrelation << " varied=" << variedCorrelation << '\n';
                require(repeatedCorrelation > .85 && variedCorrelation < .5,
                        "natural terrain retained its two-metre texture repetition");
                if (const char* directory = std::getenv("YONDER_GPU_BLEND_CAPTURES")) {
                    std::filesystem::create_directories(directory);
                    SDL_SaveBMP(plain, (std::filesystem::path(directory) / "scree-varied.bmp").string().c_str());
                    SDL_SaveBMP(outlined, (std::filesystem::path(directory) / "scree-repeated.bmp").string().c_str());
                }
                SDL_FreeSurface(outlined);
                scene.draws.clear();
                for (int side = 0; side < 2; ++side) {
                    auto halfMesh = std::make_shared<Mesh>();
                    halfMesh->material = screeMesh->material;
                    for (int y = 0; y < 2; ++y) {
                        for (int i = 0; i < 4; ++i) {
                            auto vertex = screeMesh->vertices[(y * 2 + side) * 4 + i];
                            vertex.position.x -= side * 4; vertex.uv.x -= side * 2; vertex.joints.x = 0;
                            halfMesh->vertices.push_back(vertex);
                        }
                        for (auto index : {0u, 1u, 2u, 0u, 2u, 3u}) halfMesh->indices.push_back(y * 4 + index);
                    }
                    halfMesh->bounds();
                    auto halfDraw = screeDraw;
                    halfDraw.mesh = halfMesh; halfDraw.position.x = side * 4;
                    scene.draws.push_back(halfDraw);
                }
                outlined = capture("yonder-scree-page-seam.bmp");
                require(changedPixels(plain, outlined) == 0, "scree texture variation changed at a page seam");
                SDL_FreeSurface(outlined);
                scene.draws = {screeDraw};
                scene.camera.position += glm::dvec3(512, 0, -512);
                scene.draws[0].position += glm::dvec3(512, 0, -512);
                outlined = capture("yonder-scree-rebased.bmp");
                require(changedPixels(plain, outlined) == 0, "scree texture variation jumped on origin rebasing");
                SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
                // Saturated scree retains its texture: rain darkens loose stone
                // without flattening it into reflective standing water.
                scene.camera.position = {4, 479 / (128 * std::tan(scene.camera.fov * .5f)), -4};
                scene.draws = {screeDraw}; scene.draws[0].flags &= ~Unlit;
                scene.surfaceWetness = 0; scene.rain = 0;
                auto* dry = capture("yonder-scree-dry.bmp");
                scene.surfaceWetness = 1; scene.rain = 1;
                auto* wet = capture("yonder-scree-rain.bmp");
                double dryEnergy=0,wetEnergy=0,dryMean=0,wetMean=0;
                for(int y=80;y<wet->h-80;++y) for(int x=100;x<wet->w-100;++x) {
                    const double d=pixel(dry,x,y)[0],w=pixel(wet,x,y)[0];
                    dryMean+=d;wetMean+=w;
                    dryEnergy+=std::pow(d-pixel(dry,x+1,y)[0],2);
                    wetEnergy+=std::pow(w-pixel(wet,x+1,y)[0],2);
                }
                require(wetMean<dryMean*.99 && wetMean>dryMean*.75, "rain failed to gently darken scree");
                require(wetEnergy>dryEnergy*.6, "rain erased scree texture detail");
                if(const char* directory=std::getenv("YONDER_GPU_BLEND_CAPTURES")) {
                    SDL_SaveBMP(dry,(std::filesystem::path(directory)/"scree-dry.bmp").string().c_str());
                    SDL_SaveBMP(wet,(std::filesystem::path(directory)/"scree-rain.bmp").string().c_str());
                }
                SDL_FreeSurface(dry); SDL_FreeSurface(wet);
            }
            // Coarse material selection is independent of TerrainPage storage.
            // Its large bounds also overlap the LOD range although its centre does not.
            scene = Scene{};
            scene.camera.position = {0, 0, 0};
            scene.camera.aspect = 641.f / 479.f;
            scene.fog = 0; scene.occlusion = false;
            auto farMesh = std::make_shared<Mesh>(*selectedMesh);
            farMesh->id = resourceId(); farMesh->material = {};
            auto farArray = std::make_shared<Texture>();
            farArray->array = true; farArray->layers = 6; farArray->rgba.clear();
            for (int i = 0; i < 6; ++i)
                farArray->rgba.insert(farArray->rgba.end(), {uint8_t(i == 4 ? 0 : 255), uint8_t(i == 4 ? 255 : 0), 0, 255});
            farMesh->material.terrainArray = farArray;
            auto farIds = std::make_shared<Texture>();
            farIds->srgb = false; farIds->rgba = {4, 0, 0, 255};
            farMesh->material.albedo = farIds;
            for (auto& v : farMesh->vertices) { v.joints = glm::uvec4(16); v.color = {1, 0, 0, 0}; }
            Draw farDraw;
            farDraw.mesh = farMesh; farDraw.position = {0, 0, -8};
            farDraw.flags = DistantGround | Unlit;
            farDraw.lodRange = {0, 7};
            scene.draws = {farDraw};
            for (int i = 0; i < 4; ++i) renderer.draw(scene);
            outlined = capture("yonder-distant-material.bmp");
            const auto* farPixel = pixel(outlined, outlined->w / 2, outlined->h / 2);
            require(farPixel[1] > 150 && farPixel[0] < 30,
                    "distant terrain lost its independent material or was culled by its centre");
            SDL_FreeSurface(outlined);
            // A uniform rock texture must still have vertical geological detail
            // at 512 m, even with degenerate top-down UVs on a vertical face.
            auto cliffMesh = std::make_shared<Mesh>(*farMesh);
            cliffMesh->id = resourceId();
            auto stoneArray = std::make_shared<Texture>();
            stoneArray->array = true; stoneArray->layers = 6; stoneArray->rgba.clear();
            for (int i = 0; i < 6; ++i)
                stoneArray->rgba.insert(stoneArray->rgba.end(), {180, 180, 180, 255});
            cliffMesh->material.terrainArray = stoneArray;
            for (auto& v : cliffMesh->vertices) { v.position *= 100; v.uv = {v.position.x * .5f, 0}; v.color = glm::vec4(1); }
            cliffMesh->bounds();
            scene.draws[0].mesh = cliffMesh;
            scene.draws[0].position = {0, 0, -512};
            scene.draws[0].lodRange = {0, 2000};
            plain = capture("yonder-cliff-geology.bmp");
            int minStone = 255, maxStone = 0;
            for (int y = plain->h * 2 / 5; y < plain->h * 3 / 5; ++y) {
                int value = pixel(plain, plain->w / 2, y)[0];
                minStone = std::min(minStone, value); maxStone = std::max(maxStone, value);
            }
            require(minStone > 30 && maxStone - minStone > 12,
                    "distant cliff lost vertical geological detail");
            // Translation by a whole origin cell preserves all three projection
            // phases, including negative coordinates and vertical rebasing.
            scene.camera.position += glm::dvec3(512, -512, 512);
            scene.draws[0].position += glm::dvec3(512, -512, 512);
            outlined = capture("yonder-cliff-rebased.bmp");
            require(changedPixels(plain, outlined) == 0, "cliff geology jumped on origin rebasing");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            // Opposite grazing lights illuminate a flat +Z normal identically.
            // The geological normals must give the two images different relief.
            scene.draws[0].flags = DistantGround | NoShadowCast;
            scene.ambient = glm::vec3(.1f);
            scene.sunDirection = {1, 0, .4f};
            plain = capture("yonder-cliff-light-right.bmp");
            scene.sunDirection.x = -1;
            outlined = capture("yonder-cliff-light-left.bmp");
            require(changedPixels(plain, outlined) > 1000, "cliff relief did not respond to the light direction");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            // Two 32-slot canopy pages can share one 64-lane dispatch group.
            // The aligned page ranges must merge or they would append duplicates.
            scene = Scene{};
            scene.occlusion = false;
            scene.camera.aspect = 641.f / 479.f;
            scene.camera.position = {0, 0, 0};
            auto cacheMesh = std::make_shared<Mesh>(*selectedMesh);
            cacheMesh->id = resourceId();
            cacheMesh->optimizeCache = true;
            cacheMesh->vertices.clear();
            for (size_t i = 0; i < selectedMesh->indices.size(); ++i) {
                cacheMesh->vertices.push_back(selectedMesh->vertices[selectedMesh->indices[i]]);
                cacheMesh->indices[i] = uint32_t(i);
            }
            for (int i = 0; i < 3; ++i) {
                auto page = std::make_shared<StaticPage>();
                Draw d;
                d.mesh = cacheMesh;
                d.flags = Unlit | TreeLod | DistantForest | NoShadowCast;
                d.position = {i == 0 ? 1000.0 : i == 1 ? -2.2 : 2.2, 0, -8};
                d.lodRange = {0, 100};
                page->draws.push_back(d);
                scene.staticPages.push_back(page);
            }
            for (int i = 0; i < 4; ++i) renderer.draw(scene); // Retire this scene's visibility counters.
            plain = capture("yonder-aligned-page-ranges.bmp");
            require(renderer.stats().visible == 2, "aligned culling ranges duplicated or omitted a canopy");
            for (const auto& page : scene.staticPages) {
                auto draw = page->draws.front();
                draw.mesh = selectedMesh;
                scene.draws.push_back(draw);
            }
            scene.staticPages.clear();
            outlined = capture("yonder-uncached-page-reference.bmp");
            require(changedPixels(plain, outlined) == 0, "page culling or vertex cache optimization changed pixels");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            for (int i = 0; i < 4; ++i) renderer.draw(scene);
            // Wildlife wings and visibility are functions of shared pose data,
            // independent of the renderer's process-local time.
            scene = Scene{};
            scene.occlusion = false; scene.fog = 0;
            scene.camera.position = {0, .3, 0}; scene.camera.pitch = -.12f;
            scene.camera.aspect = 641.f / 479.f;
            Draw bird;
            bird.mesh = yonder::wildlife::mesh(yonder::wildlife::Species::Gull);
            bird.position = {0, 0, -2}; bird.rotation = glm::angleAxis(.25f, glm::vec3(0, 1, 0));
            bird.flags = AmbientWildlife | NoShadowCast; bird.color = {0, 1, 0, 1};
            scene.draws = {bird};
            // Wildlife has coincident front/back faces with opposite normals.
            // Both must shade the visible side, independent of submission order;
            // otherwise dark undersides can overwrite sunlit wings as black flecks.
            auto reorderedBird = std::make_shared<Mesh>(*bird.mesh);
            reorderedBird->id = resourceId();
            for (size_t first = 0, last = reorderedBird->indices.size() - 3; first < last; first += 3, last -= 3)
                for (size_t corner = 0; corner < 3; ++corner)
                    std::swap(reorderedBird->indices[first + corner], reorderedBird->indices[last + corner]);
            const auto wildlifeScene = scene;
            scene.ambient = glm::vec3(.02f);
            scene.sunColor = glm::vec3(1);
            for (float side : {-1.f, 1.f}) {
                scene.camera.position.y = side * .7;
                scene.camera.pitch = -side * .3f;
                scene.sunDirection = {0, side, 0};
                scene.draws[0].mesh = bird.mesh;
                plain = capture("yonder-wildlife-face-order.bmp");
                scene.draws[0].mesh = reorderedBird;
                outlined = capture("yonder-wildlife-face-order-reversed.bmp");
                const int changed = changedPixels(plain, outlined);
                std::cout << "Wildlife face order: side=" << side << " changed=" << changed << '\n';
                require(changed <= 3, "wildlife lighting depends on coincident front/back face order");
                SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            }
            scene = wildlifeScene;
            plain = capture("yonder-wildlife-glide.bmp");
            scene.time = 12345;
            outlined = capture("yonder-wildlife-other-client.bmp");
            require(changedPixels(plain, outlined) == 0, "wildlife shader depends on local renderer clock");
            SDL_FreeSurface(outlined);
            scene.draws[0].color.x = .7f;
            outlined = capture("yonder-wildlife-flap.bmp");
            require(changedPixels(plain, outlined) > 100, "wildlife wing pose did not animate on GPU");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            scene.draws[0].color.y = 0;
            plain = capture("yonder-wildlife-faded.bmp");
            scene.draws.clear();
            outlined = capture("yonder-wildlife-empty.bmp");
            require(changedPixels(plain, outlined) == 0, "fully faded wildlife left visible pixels");
            SDL_FreeSurface(plain); SDL_FreeSurface(outlined);
            // Attachment matrices must participate in GPU culling: the host
            // origin may be outside the frustum while the bug is inside it.
            scene = Scene{}; scene.occlusion=false; scene.fog=0;
            scene.camera.position={0,.1,0}; scene.camera.pitch=-.03f;
            Draw crawler; crawler.mesh=yonder::wildlife::mesh(yonder::wildlife::Species::Beetle);
            crawler.flags=AmbientWildlife|NoShadowCast; crawler.position={20,0,-2};
            crawler.bones={glm::translate(glm::mat4(1),glm::vec3(-20,0,0))}; crawler.color={0,1,2,1};
            scene.draws={crawler};
            for(int i=0;i<5;++i)renderer.draw(scene);
            require(renderer.stats().visible==1,"GPU culled a crawler using its host origin");
            scene.draws[0].bones[0]=glm::mat4(1);
            for(int i=0;i<5;++i)renderer.draw(scene);
            require(renderer.stats().visible==0,"GPU retained a crawler outside the frustum");
            // The leaf and its attached ladybird share wind and its normal shear.
            scene=Scene{}; scene.occlusion=false; scene.fog=0; scene.vegetationPhase=.7f;
            Draw leaf; leaf.mesh=groundcoverMesh(2,true,{}); leaf.position={0,0,0}; leaf.flags=Groundcover|NoShadowCast;
            const auto crawl=yonder::wildlife::sampleCrawl(leaf.mesh->crawlPaths[0],32768,true,0);
            crawler.mesh=yonder::wildlife::mesh(yonder::wildlife::Species::Ladybird);
            crawler.position=leaf.position; crawler.bones={crawl.transform}; crawler.color={crawl.gait,1,1,1};
            const auto point=glm::dvec3(crawl.transform[3]),normal=glm::dvec3(crawl.transform[1]);
            scene.camera.position=point+normal*.3+glm::dvec3(0,.1,0);
            const auto forward=glm::normalize(point-scene.camera.position);
            scene.camera.yaw=float(std::atan2(forward.x,-forward.z)); scene.camera.pitch=float(std::asin(forward.y));
            scene.draws={leaf,crawler};
            plain=capture("yonder-crawler-leaf.bmp");
            scene.time=4567;
            outlined=capture("yonder-crawler-shared-wind.bmp");
            require(changedPixels(plain,outlined)==0,"leaf or crawler wind uses the local renderer clock");
            SDL_FreeSurface(outlined);
            scene.draws[1].color.x=1;
            outlined=capture("yonder-crawler-leg-step.bmp");
            require(changedPixels(plain,outlined)>2,"crawler legs did not animate on GPU");
            SDL_FreeSurface(outlined);
            scene.draws[1].color.y=0;
            auto *fadedCrawler=capture("yonder-crawler-faded.bmp");
            scene.draws.pop_back();
            outlined=capture("yonder-crawler-leaf-empty.bmp");
            require(changedPixels(fadedCrawler,outlined)==0,"fully faded crawler left visible pixels");
            SDL_FreeSurface(fadedCrawler);
            require(changedPixels(plain,outlined)>10,"attached ladybird is not visible on its leaf");
            SDL_FreeSurface(plain);SDL_FreeSurface(outlined);
            require(renderer.validationErrors() == 0, "GPU validation failed");
            std::cout << "PASS GPU visibility=" << expected << " of " << prior.candidates
                      << ", timeline retirement, cached shadows, pixel-exact occlusion/reveal, large coordinates and "
                         "4-byte terrain edits, screen-space selection outlines, close-range normals and bark relief\n";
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
