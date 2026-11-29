#include "render/Renderer.h"
#include "render/Groundcover.h"
#include <cstring>
#include <SDL.h>
#include <SDL_vulkan.h>
#include <algorithm>
#include <cmath>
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
            // Replacing a specialized static batch with an unsupported effect
            // must route every instance in that batch through the general shader.
            auto outlinedPage = std::make_shared<StaticPage>(*page);
            outlinedPage->draws[0].flags |= GridOutline;
            scene.staticPages = {outlinedPage};
            auto* outlined = capture("yonder-distant-general-outline.bmp");
            require(!equalImages(uncached, outlined), "static terrain specialization removed an unsupported effect");
            SDL_FreeSurface(outlined);
            scene.staticPages = {page};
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
            // An otherwise irrelevant object-map flag forces the general terrain
            // shader. Its pixels must match the specialized material path.
            scene.draws[0].flags |= HasOrmMap;
            auto* generalRock = capture("yonder-near-rock-general-material.bmp");
            require(equalImages(nearRock, generalRock), "solid terrain specialization changed the material");
            SDL_FreeSurface(generalRock);
            scene.draws[0].flags &= ~HasOrmMap;
            scene.draws[0].flags &= ~Unlit;
            auto* litRock = capture("yonder-near-rock-specialized-lighting.bmp");
            scene.draws[0].flags |= HasOrmMap;
            generalRock = capture("yonder-near-rock-general-lighting.bmp");
            require(equalImages(litRock, generalRock), "solid terrain specialization changed lighting");
            SDL_FreeSurface(litRock); SDL_FreeSurface(generalRock);
            scene.draws[0].flags &= ~HasOrmMap;
            scene.draws[0].flags |= Unlit;
            scene.draws[0].flags |= GridOutline;
            auto* outlinedRock = capture("yonder-near-rock-general-outline.bmp");
            require(!equalImages(nearRock, outlinedRock), "terrain specialization removed an unsupported effect");
            SDL_FreeSurface(outlinedRock);
            scene.draws[0].flags &= ~GridOutline;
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
            // Settled ground must also pin relief on diagonally adjacent tiles.
            // A cardinal-only fade tears the two neighbours apart near the corner.
            auto groundPage = std::make_shared<TerrainPage>();
            groundPage->width = groundPage->height = 4;
            groundPage->minimum = groundPage->maximum = 1;
            const float groundHeight = 1;
            for (int y = 0; y < 33; ++y) for (int x = 0; x < 33; ++x)
                std::memcpy(&groundPage->words[y*33+x], &groundHeight, 4);
            setRockFrame(*groundPage, {0,1,0});
            for (int y = 0; y < 33; ++y) for (int x = 0; x < 33; ++x)
                groundPage->words[terrainReliefWord(x,y)+3] = 0;
            groundPage->words[terrainTileWord(1,1)] = 512u;
            scene.draws.clear();
            for (int y = 0; y < 4; ++y) for (int x = 0; x < 4; ++x) {
                auto tile = nearDraw; tile.terrain = groundPage;
                tile.position = {x*4,0,-y*4}; tile.color = {x,y,1,1};
                scene.draws.push_back(tile);
            }
            scene.camera.position = {6,3,-1}; scene.camera.yaw = 0; scene.camera.pitch = -.5f;
            scene.terrainRelief = false;
            auto* groundFlat = capture("yonder-ground-seams-flat.bmp");
            scene.terrainRelief = true;
            auto* groundRelief = capture("yonder-ground-seams-relief.bmp");
            const auto* groundSky = pixel(groundFlat,0,0);
            int cracks = 0;
            for (int y = 8; y < groundFlat->h-8; ++y) for (int x = 8; x < groundFlat->w-8; ++x) {
                if (!same(pixel(groundRelief,x,y), groundSky)) continue;
                bool interior = true;
                for (int dy = -8; dy <= 8 && interior; ++dy) for (int dx = -8; dx <= 8; ++dx)
                    if (same(pixel(groundFlat,x+dx,y+dy), groundSky)) { interior = false; break; }
                cracks += interior;
            }
            std::cout << "Ground seam background pixels: " << cracks << '\n';
            require(cracks == 0, "settled ground opened cracks between adjacent terrain tiles");
            // Move the same layout onto the junction of four terrain pages.
            // Each page must see the settled tile through its one-tile border.
            std::shared_ptr<TerrainPage> groundPages[4];
            for (int cy = 0; cy < 2; ++cy) for (int cx = 0; cx < 2; ++cx) {
                auto page = std::make_shared<TerrainPage>(*groundPage); page->id = resourceId();
                page->width = page->height = 32;
                page->words[terrainTileWord(1,1)] = 0;
                page->words[terrainTileWord(31-cx*32,31-cy*32)] = 512u;
                groundPages[cy*2+cx] = page;
            }
            for (int y = 0; y < 4; ++y) for (int x = 0; x < 4; ++x) {
                auto& tile = scene.draws[y*4+x];
                tile.terrain = groundPages[((y+30)/32)*2+(x+30)/32];
                tile.color = {(x+30)%32,(y+30)%32,1,1};
            }
            auto* groundSplit = capture("yonder-ground-seams-pages.bmp");
            require(equalImages(groundRelief, groundSplit), "ground relief changed at a four-page junction");
            SDL_FreeSurface(groundSplit);
            SDL_FreeSurface(groundFlat); SDL_FreeSurface(groundRelief);
            // The two sides of a gentle ridge share positions and corner normals.
            // Lighting must not reveal the tile boundary, with or without relief.
            auto ridgePage = std::make_shared<TerrainPage>();
            ridgePage->width = ridgePage->height = 2;
            ridgePage->minimum = 0; ridgePage->maximum = 2;
            for (int y = 0; y < 3; ++y) for (int x = 0; x < 3; ++x) {
                const float height = x == 1 ? 2.f : 0.f;
                std::memcpy(&ridgePage->words[y*33+x], &height, 4);
                const glm::vec4 normal(glm::normalize(glm::vec3(x-1.f,2,0)),0);
                std::memcpy(&ridgePage->words[terrainReliefWord(x,y)], &normal, sizeof(normal));
            }
            for (int y = -1; y <= 32; ++y) for (int x = -1; x <= 32; ++x)
                ridgePage->words[terrainTileWord(x,y)] = 2u;
            scene.draws.clear();
            for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x) {
                auto tile = nearDraw; tile.terrain = ridgePage;
                tile.position = {x*4,0,-y*4}; tile.color = {x,y,1,1};
                tile.flags = Terrain | TerrainRelief | NoShadowCast;
                scene.draws.push_back(tile);
            }
            scene.camera.position = {4,10,-3}; scene.camera.yaw = 0; scene.camera.pitch = -1.45f;
            scene.sunDirection = glm::normalize(glm::vec3(-.8f,.6f,0));
            const auto ridgeTiles = scene.draws;
            auto coarseRidge = std::make_shared<Mesh>(); coarseRidge->material = nearMesh->material;
            for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x) {
                const auto first = uint32_t(coarseRidge->vertices.size());
                for (auto vertex : nearMesh->vertices) {
                    vertex.position += glm::vec3(x*4,0,-y*4);
                    vertex.uv += glm::vec2(x*2,y*2); vertex.joints = {x,y,0,0};
                    coarseRidge->vertices.push_back(vertex);
                }
                for (auto index : nearMesh->indices) coarseRidge->indices.push_back(first+index);
            }
            coarseRidge->bounds();
            for (int mode = 0; mode < 3; ++mode) {
                scene.terrainRelief = mode == 2;
                scene.draws = ridgeTiles;
                if (mode == 0) {
                    auto draw = ridgeTiles[0]; draw.mesh = coarseRidge; draw.flags &= ~TerrainRelief;
                    scene.draws = {draw};
                }
                const char* captures[]{"yonder-ridge-coarse.bmp", "yonder-ridge-flat.bmp", "yonder-ridge-relief.bmp"};
                auto* ridge = capture(captures[mode]);
                int jump = 0;
                for (int y = 210; y < 270; ++y)
                    jump += std::abs(int(pixel(ridge,318,y)[0])-int(pixel(ridge,321,y)[0]));
                std::cout << "Ridge lighting jump (mode=" << mode << "): " << jump/60.f << '\n';
                require(jump < 60*6, "tile-local normals left a hard lighting seam on a gentle ridge");
                if (mode == 2) {
                    for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x) {
                        auto page = std::make_shared<TerrainPage>(*ridgePage); page->id = resourceId();
                        page->width = page->height = 1;
                        for (int dy = 0; dy < 2; ++dy) for (int dx = 0; dx < 2; ++dx) {
                            page->words[dy*33+dx] = ridgePage->words[(y+dy)*33+x+dx];
                            std::copy_n(&ridgePage->words[terrainReliefWord(x+dx,y+dy)], 4,
                                        &page->words[terrainReliefWord(dx,dy)]);
                        }
                        scene.draws[y*2+x].terrain = page;
                        scene.draws[y*2+x].color = {0,0,1,1};
                    }
                    auto* splitRidge = capture("yonder-ridge-pages.bmp");
                    require(equalImages(ridge, splitRidge), "smooth terrain lighting changed across pages");
                    SDL_FreeSurface(splitRidge);
                }
                SDL_FreeSurface(ridge);
            }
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
            // A real camera move must not resample nearby rock into different
            // facets. A small dolly with matching FOV holds the base plane in
            // place, leaving only subpixel parallax from its shallow relief.
            // This isolates temporal lighting changes from normal screen motion.
            nearDraw.terrain = flatRockPage;
            nearDraw.flags = Terrain | TerrainRelief;
            scene.draws = {nearDraw};
            scene.camera.yaw = 0; scene.camera.pitch = -1.5707f;
            scene.sunDirection = glm::normalize(glm::vec3(-.65f, .55f, -.5f));
            scene.ambient = glm::vec3(.15f);
            const float footprint = 6 * std::tan(.62f * .5f);
            // The old check only saw the fixed mesh inside 8 m. Looking ahead
            // while walking also exposes 12–24 m rock, where adaptive factors
            // used to continually change both its facets and its shadow mesh.
            for (const float height : {6.f, 12.f, 24.f}) {
                scene.camera.position = {0, height, -3};
                scene.camera.fov = 2 * std::atan(footprint / height);
                double worstMotion = 0;
                auto* previousRock = capture("yonder-rock-motion-0.bmp");
                for (int step = 1; step <= 8; ++step) {
                    scene.camera.position.y = height + step * .01;
                    scene.camera.fov = 2 * std::atan(footprint / float(scene.camera.position.y));
                    const auto name = "yonder-rock-motion-" + std::to_string(step) + ".bmp";
                    auto* movedRock = capture(name.c_str());
                    double difference = 0;
                    size_t count = 0;
                    for (int y = 140; y < 340; ++y) for (int x = 220; x < 420; ++x)
                        for (int channel = 0; channel < 3; ++channel) {
                            difference += std::abs(int(pixel(previousRock, x, y)[channel]) -
                                                   int(pixel(movedRock, x, y)[channel]));
                            ++count;
                        }
                    worstMotion = std::max(worstMotion, difference / count);
                    SDL_FreeSurface(previousRock);
                    previousRock = movedRock;
                }
                SDL_FreeSurface(previousRock);
                std::cout << "Rock camera-motion mean difference at " << height << " m: " << worstMotion << '\n';
                require(worstMotion < .05, "walking camera resampled nearby rock facets or shadows");
            }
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
