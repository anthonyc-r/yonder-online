#include "render/Renderer.h"
#include "render/Groundcover.h"
#include <cstring>
#include <SDL.h>
#include <SDL_vulkan.h>
#include <algorithm>
#include <filesystem>
#include <iostream>
#include <stdexcept>
using namespace yonder::graphics;
static void require(bool value, const char* message) { if (!value) throw std::runtime_error(message); }
int main(int argc, char** argv) {
    try {
        SDL_SetMainReady();
        require(SDL_Init(SDL_INIT_VIDEO) == 0, SDL_GetError());
        require(SDL_Vulkan_LoadLibrary(argc > 1 ? argv[1] : nullptr) == 0, SDL_GetError());
        auto* window = SDL_CreateWindow("Yonder tessellation smoke — two triangles", 50, 50, 640, 480, SDL_WINDOW_VULKAN);
        require(window, SDL_GetError());
        {
            Renderer renderer(window, true);
            require(renderer.capabilities().tessellation, "tessellation was not enabled");
            Scene scene;
            scene.camera.position = {128, 96, 0}; scene.camera.aspect = 4.f / 3;
            scene.fog = 0; scene.occlusion = false;
            auto mesh = std::make_shared<Mesh>();
            auto texture = std::make_shared<Texture>();
            texture->array = true; texture->layers = 6; texture->rgba.assign(24, 180);
            for (int i = 0; i < 6; ++i) texture->rgba[i * 4 + 3] = 255;
            mesh->material.terrainArray = texture;
            auto ids = std::make_shared<Texture>(); ids->srgb = false; ids->rgba = {4, 0, 0, 255};
            mesh->material.albedo = ids;
            for (auto p : {glm::vec3(-64,0,0), glm::vec3(64,0,0), glm::vec3(64,128,0), glm::vec3(-64,128,0)}) {
                Vertex v; v.position = p; v.normal = {0,0,1}; v.uv = {(p.x + 128) * .5f, 128};
                v.joints.x = 16; mesh->vertices.push_back(v);
            }
            mesh->indices = {0,1,2,0,2,3}; mesh->bounds();
            Draw draw; draw.mesh = mesh; draw.position = {128,32,-256}; draw.flags = DistantGround | Unlit;
            scene.draws = {draw};
            auto capture = [&](const char* name) {
                for (int i = 0; i < 3; ++i) { SDL_PumpEvents(); renderer.draw(scene); SDL_Delay(30); }
                const auto path = std::filesystem::temp_directory_path() / name;
                renderer.draw(scene, nullptr, path.string());
                auto* bmp = SDL_LoadBMP(path.string().c_str()); require(bmp, "capture failed");
                auto* image = SDL_ConvertSurfaceFormat(bmp, SDL_PIXELFORMAT_RGBA32, 0); SDL_FreeSurface(bmp);
                require(image, "capture conversion failed");
                return image;
            };
            auto* flat = capture("yonder-tessellation-flat.bmp");
            auto detailed = std::make_shared<Mesh>(*mesh); detailed->id = resourceId(); detailed->distantRelief = true;
            detailed->minimum.y -= 8; detailed->maximum.y += 8;
            scene.draws[0].mesh = detailed; scene.draws[0].flags |= DistantRelief;
            auto* rough = capture("yonder-tessellation-rough.bmp");
            auto pixel = [](SDL_Surface* s, int x, int y) { return static_cast<uint8_t*>(s->pixels) + y * s->pitch + x * 4; };
            auto same = [](const uint8_t* a, const uint8_t* b) {
                return std::abs(int(a[0])-b[0]) <= 6 && std::abs(int(a[1])-b[1]) <= 6 && std::abs(int(a[2])-b[2]) <= 6;
            };
            const auto* background = pixel(flat, 0, 0);
            int silhouette = 0;
            for (int y = 0; y < flat->h; ++y) for (int x = 0; x < flat->w; ++x)
                silhouette += same(pixel(flat,x,y), background) != same(pixel(rough,x,y), background);
            require(silhouette > 20, "GPU tessellation did not add real silhouette detail");
            auto pinned = std::make_shared<Mesh>(*detailed); pinned->id = resourceId();
            for (auto& v : pinned->vertices) v.color.r = 0;
            scene.draws[0].mesh = pinned;
            auto* seam = capture("yonder-tessellation-seam.bmp");
            int changed = 0;
            for (int y = 0; y < flat->h; ++y) for (int x = 0; x < flat->w; ++x)
                changed += !same(pixel(flat,x,y), pixel(seam,x,y));
            require(changed < 5, "zero-weight detailed seam was displaced");
            // A real tessellated caster must survive static-cache reuse, and
            // replacing/removing its sector must refresh the shadow maps.
            auto page = std::make_shared<StaticPage>();
            Draw caster = scene.draws[0]; caster.mesh = detailed;
            caster.flags = DistantGround | DistantRelief;
            page->draws = {caster}; scene.staticPages = {page};
            auto floorMesh = std::make_shared<Mesh>();
            for (auto p : {glm::vec3(-192,0,-192), glm::vec3(-192,0,192),
                           glm::vec3(192,0,192), glm::vec3(192,0,-192)}) {
                Vertex v; v.position = p; floorMesh->vertices.push_back(v);
            }
            floorMesh->indices = {0,1,2,0,2,3}; floorMesh->bounds();
            Draw floor; floor.mesh = floorMesh; floor.position = {128,32,-256}; floor.flags = NoShadowCast;
            scene.draws = {floor};
            auto* cached = capture("yonder-tessellation-cached.bmp");
            require(renderer.stats().shadowCacheUpdates == 0, "stationary distant terrain refreshed its shadows");
            scene.cacheShadows = false;
            auto* uncached = capture("yonder-tessellation-uncached.bmp");
            auto equalImages = [&](SDL_Surface* a, SDL_Surface* b) {
                for (int y = 0; y < a->h; ++y) for (int x = 0; x < a->w; ++x)
                    if (!same(pixel(a,x,y), pixel(b,x,y))) return false;
                return true;
            };
            require(equalImages(cached, uncached), "cached tessellated shadows differ from a fresh render");
            SDL_FreeSurface(cached); SDL_FreeSurface(uncached);
            scene.cacheShadows = true;
            auto replacement = std::make_shared<StaticPage>(*page);
            replacement->draws[0].position.x += 32;
            scene.staticPages = {replacement};
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates > 0, "terrain replacement retained stale shadows");
            cached = capture("yonder-tessellation-replacement.bmp");
            scene.cacheShadows = false;
            uncached = capture("yonder-tessellation-replacement-uncached.bmp");
            require(equalImages(cached, uncached), "replaced terrain left stale cached shadows");
            SDL_FreeSurface(cached); SDL_FreeSurface(uncached);
            scene.cacheShadows = true;
            for (int i = 0; i < 8; ++i) {
                auto lodMesh = std::make_shared<Mesh>(*detailed); lodMesh->id = resourceId();
                auto lodPage = std::make_shared<StaticPage>(*replacement);
                lodPage->draws[0].mesh = lodMesh;
                scene.staticPages = {lodPage}; renderer.draw(scene);
                require(renderer.stats().draws <= 2, "terrain LOD changes accumulated dead draw batches");
            }
            scene.staticPages.clear();
            renderer.draw(scene);
            require(renderer.stats().shadowCacheUpdates > 0, "terrain removal retained cached shadows");
            // Near terrain used to be a fixed 512-triangle grid whose slope
            // mask removed all relief from cliffs. Exercise the real tile path.
            auto nearMesh = terrainReliefMesh(mesh->material);
            require(nearMesh->indices.size() == 24, "near terrain uploaded a dense CPU grid");
            auto nearPage = std::make_shared<TerrainPage>();
            nearPage->width = nearPage->height = 1;
            nearPage->minimum = 0; nearPage->maximum = 8;
            float bottom = 0, top = 8;
            for (int x = 0; x < 2; ++x) {
                std::memcpy(&nearPage->words[x], &bottom, 4);
                std::memcpy(&nearPage->words[33 + x], &top, 4);
            }
            // Match the material border too: otherwise this test compares a
            // grass/rock blend against solid rock rather than page addressing.
            for (int y = -1; y <= 32; ++y) for (int x = -1; x <= 32; ++x)
                nearPage->words[terrainTileWord(x, y)] = 4;
            // A section shares the same displacement frame across tile/page edges.
            auto setRockFrame = [](TerrainPage& page, glm::vec3 normal) {
                const glm::vec4 frame(glm::normalize(normal),1);
                for (int y = 0; y < 33; ++y) for (int x = 0; x < 33; ++x)
                    std::memcpy(&page.words[terrainReliefWord(x,y)], &frame, sizeof(frame));
            };
            setRockFrame(*nearPage, {0,1,2});
            Draw nearDraw; nearDraw.mesh = nearMesh; nearDraw.terrain = nearPage;
            nearDraw.position = {-2, 0, -1}; nearDraw.color = {0,0,1,1};
            nearDraw.flags = Terrain | TerrainRelief | Unlit;
            scene.draws = {nearDraw}; scene.staticPages.clear();
            scene.camera.position = {5,4,-2.8}; scene.camera.yaw = -1.570796327f;
            scene.camera.pitch = 0; scene.terrainRelief = false;
            auto* nearFlat = capture("yonder-near-rock-flat.bmp");
            scene.terrainRelief = true;
            auto* nearRock = capture("yonder-near-rock-relief.bmp");
            int nearSilhouette = 0;
            auto* sky = pixel(nearFlat, 0, 0);
            for (int y = 0; y < nearFlat->h; ++y) for (int x = 0; x < nearFlat->w; ++x)
                nearSilhouette += same(pixel(nearFlat,x,y),sky) != same(pixel(nearRock,x,y),sky);
            require(nearSilhouette > 20, "near cliff tessellation did not change the silhouette");
            // The field is anchored across camera rebases, including height.
            scene.camera.position += glm::dvec3(512,0,0);
            scene.draws[0].position += glm::dvec3(512,0,0);
            auto* rebased = capture("yonder-near-rock-rebased.bmp");
            require(equalImages(nearRock, rebased), "near rock moved on origin rebasing");
            SDL_FreeSurface(rebased);
            auto settled = std::make_shared<TerrainPage>(*nearPage); settled->id = resourceId();
            settled->words[terrainTileWord(0, 0)] |= 512u;
            scene.draws[0].terrain = settled;
            auto* nearSettled = capture("yonder-near-rock-settled.bmp");
            require(equalImages(nearFlat, nearSettled), "near rock displaced a settled tile");
            // A tile on either side of a page seam must render identically to
            // the same pair of tiles stored in one page.
            auto pairPage = std::make_shared<TerrainPage>(*nearPage); pairPage->id = resourceId();
            pairPage->width = 2;
            std::memcpy(&pairPage->words[2], &bottom, 4);
            std::memcpy(&pairPage->words[35], &top, 4);
            pairPage->words[terrainTileWord(1, 0)] = 4;
            scene.camera.position = {0,4,3}; scene.camera.yaw = 0;
            nearDraw.position = {-4,0,-1}; nearDraw.terrain = pairPage;
            auto neighbour = nearDraw; neighbour.position.x += 4; neighbour.color.x = 1;
            scene.draws = {nearDraw, neighbour};
            auto* joined = capture("yonder-near-rock-joined.bmp");
            scene.terrainRelief = false;
            auto* joinedFlat = capture("yonder-near-rock-joined-flat.bmp");
            scene.terrainRelief = true;
            // The visible rim at the shared tile corner must itself move. An
            // interior-only bump can change the side silhouette yet leave this
            // narrow centre strip pinned to the undisplaced height.
            int movingEdge = 0;
            const auto* pairSky = pixel(joinedFlat,0,0);
            for (int y = 0; y < joined->h/2; ++y)
                for (int x = joined->w/2-2; x <= joined->w/2+2; ++x)
                    movingEdge += same(pixel(joined,x,y),pairSky) != same(pixel(joinedFlat,x,y),pairSky);
            require(movingEdge > 5, "shared rock tile corner remained pinned to the base surface");
            SDL_FreeSurface(joinedFlat);
            scene.draws[0].terrain = nearPage;
            scene.draws[1].terrain = nearPage; scene.draws[1].color.x = 0;
            auto* split = capture("yonder-near-rock-page-seam.bmp");
            require(equalImages(joined, split), "near cliff changed at a terrain page seam");
            SDL_FreeSurface(joined); SDL_FreeSurface(split);
            // Flat rock must carry actual rock geometry, including beyond the
            // old 10 m fade radius. A grazing view isolates silhouette changes.
            auto flatRockPage = std::make_shared<TerrainPage>(*nearPage); flatRockPage->id = resourceId();
            for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x)
                std::memcpy(&flatRockPage->words[y*33+x], &bottom, 4);
            flatRockPage->maximum = 0;
            setRockFrame(*flatRockPage, {0,1,0});
            nearDraw.position = {-2,0,-1}; nearDraw.terrain = flatRockPage;
            nearDraw.flags = Terrain | TerrainRelief | Unlit; nearDraw.lodRange = {0,69};
            scene.draws = {nearDraw}; scene.camera.position = {18,.12,-2.8};
            scene.camera.yaw = -1.570796327f; scene.camera.pitch = 0;
            scene.terrainRelief = false;
            auto* flatStone = capture("yonder-flat-rock-disabled.bmp");
            scene.terrainRelief = true;
            auto* formedStone = capture("yonder-flat-rock-18m.bmp");
            int flatRockSilhouette = 0;
            sky = pixel(flatStone,0,0);
            for (int y = 0; y < flatStone->h; ++y) for (int x = 0; x < flatStone->w; ++x)
                flatRockSilhouette += same(pixel(flatStone,x,y),sky) != same(pixel(formedStone,x,y),sky);
            require(flatRockSilhouette > 20, "flat rock lost its geometry outside the old approach radius");
            SDL_FreeSurface(flatStone); SDL_FreeSurface(formedStone);
            // Main and shadow passes use the same tessellated caster. The real
            // extended tile range must not accidentally select a distant shadow LOD.
            nearDraw.position = {-2,0,-1}; nearDraw.terrain = nearPage;
            nearDraw.flags = Terrain | TerrainRelief; nearDraw.lodRange = {0,69};
            floor.position = {0,0,0};
            scene.draws = {nearDraw, floor};
            scene.camera.position = {5,6,7}; scene.camera.yaw = -.5f; scene.camera.pitch = -.5f;
            scene.sunDirection = glm::normalize(glm::vec3(-.5f,.5f,-.4f));
            auto* casting = capture("yonder-near-rock-shadow.bmp");
            scene.draws[0].flags |= NoShadowCast;
            auto* noCasting = capture("yonder-near-rock-no-shadow.bmp");
            require(!equalImages(casting, noCasting), "near tessellated terrain cast no shadow");
            SDL_FreeSurface(casting); SDL_FreeSurface(noCasting);
            SDL_FreeSurface(nearFlat); SDL_FreeSurface(nearRock); SDL_FreeSurface(nearSettled);
            std::cout << "PASS near terrain: eight input triangles, " << nearSilhouette
                      << " silhouette pixels, origin rebase and settled cliff\n";
            SDL_FreeSurface(flat); SDL_FreeSurface(rough); SDL_FreeSurface(seam);
            require(renderer.validationErrors() == 0, "tessellation Vulkan validation failed");
            std::cout << "PASS tessellation: " << silhouette << " silhouette pixels, pinned seam, cached shadows and invalidation, validation=0; two input triangles\n";
        }
        SDL_DestroyWindow(window); SDL_Vulkan_UnloadLibrary(); SDL_Quit();
        return 0;
    } catch (const std::exception& e) { std::cerr << e.what() << '\n'; SDL_Quit(); return 1; }
}
