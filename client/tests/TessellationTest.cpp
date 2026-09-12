#include "render/Renderer.h"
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
            SDL_FreeSurface(flat); SDL_FreeSurface(rough); SDL_FreeSurface(seam);
            require(renderer.validationErrors() == 0, "tessellation Vulkan validation failed");
            std::cout << "PASS tessellation: " << silhouette << " silhouette pixels, pinned seam, cached shadows and invalidation, validation=0; two input triangles\n";
        }
        SDL_DestroyWindow(window); SDL_Vulkan_UnloadLibrary(); SDL_Quit();
        return 0;
    } catch (const std::exception& e) { std::cerr << e.what() << '\n'; SDL_Quit(); return 1; }
}
