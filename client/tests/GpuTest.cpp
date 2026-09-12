#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
#include <iostream>
#include <stdexcept>
#include <cstring>
#include <filesystem>
#include <cstdlib>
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
            auto editedPage = std::make_shared<StaticPage>(*scene.staticPages[1]);
            editedPage->draws.back().position.x += .125;
            scene.staticPages[1] = editedPage;
            renderer.draw(scene);
            require(renderer.stats().sceneryPackedInstances == 512, "one page edit repacked unrelated scenery");
            require(renderer.stats().uploadedBytes < 100 * 1024, "one page edit reuploaded the forest");
            require(renderer.stats().shadowCacheUpdates == 0,
                    "distant page edit invalidated unrelated shadow cascades");
            renderer.draw(scene);
            require(renderer.stats().uploadedBytes < 100 * 1024, "second frame slot reuploaded unrelated scenery");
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
            require(renderer.stats().sceneryPackedInstances == 4096 && renderer.stats().uploadedBytes < 700 * 1024,
                    "buffer growth reuploaded existing scenery instead of copying it on the GPU");
            renderer.draw(scene);
            require(renderer.stats().uploadedBytes < 700 * 1024,
                    "second frame buffer growth reuploaded existing scenery");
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
            // Terrain/edge targets contribute a mask without filling the quad.
            scene.staticPages.clear();
            scene.draws.clear();
            plain = capture("yonder-outline-tile-reference.bmp");
            selected.flags = Unlit | Transparent | Highlight | SelectionOnly;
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
            SDL_FreeSurface(outlined);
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
