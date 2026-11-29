#include "render/Renderer.h"
#include <SDL.h>
#include <SDL_vulkan.h>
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
        auto* window = SDL_CreateWindow("Yonder terrain residency regression", 50, 50, 320, 240, SDL_WINDOW_VULKAN);
        require(window, SDL_GetError());
        {
            // Small budget reproduces the live failure without allocating hundreds
            // of megabytes: retained asset textures fill the ordinary residency pool.
            constexpr size_t budget = 64 * 1024;
            Renderer renderer(window, true, budget);
            require(!renderer.sceneUploadsReady(), "An unsubmitted scene reported ready uploads");
            Scene scene;
            scene.camera.aspect = 4.f / 3;
            scene.camera.position = {0, 100, 0};
            scene.fog = 0;
            auto texture = std::make_shared<Texture>();
            texture->width = texture->height = 128;
            texture->rgba.assign(128 * 128 * 4, 255);
            auto marker = boxMesh({1, 1, 1});
            marker->material.albedo = texture;
            Draw tree; tree.mesh = marker; tree.position = {0, 100, -8}; tree.flags = Unlit;
            scene.draws = {tree};
            for (int frame = 0; frame < 4; ++frame) renderer.draw(scene);
            require(renderer.stats().residentBytes > budget, "Fixture did not fill the ordinary asset budget");
            require(renderer.stats().visible == 1, "Existing object is not visible in the pressure fixture");
            require(renderer.sceneUploadsReady(), "Uploaded local scene never became ready");
            auto farMesh = boxMesh({1,1,1});
            Draw distant = tree; distant.mesh = farMesh; distant.position.x += 20000;
            scene.draws.push_back(distant);
            renderer.draw(scene);
            require(renderer.sceneUploadsReady(), "Unloaded distant scenery blocked entering the local scene");
            scene.draws.back().position = scene.camera.position + glm::dvec3(2,0,-8);
            renderer.draw(scene);
            require(renderer.sceneUploadsReady(), "Permanent optional-model residency limit caused endless loading");
            scene.draws.pop_back();
            const auto capture = std::filesystem::temp_directory_path() / "yonder-terrain-pressure.bmp";
            renderer.draw(scene, nullptr, capture.string());
            auto* before = SDL_LoadBMP(capture.string().c_str()); require(before, "Reference capture failed");
            for (int replacement = 0; replacement < 8; ++replacement) {
                auto mesh = std::make_shared<Mesh>();
                mesh->distantRelief = true;
                mesh->material.albedo = std::make_shared<Texture>();
                mesh->material.albedo->rgba = {0,0,0,255};
                mesh->material.terrainArray = std::make_shared<Texture>();
                mesh->material.terrainArray->array = true;
                mesh->material.terrainArray->rgba = {60,140,30,255};
                // A hillside well above sea level, replaced as its LOD changes.
                for (auto p : {glm::vec3(-8,-4,0), glm::vec3(8,-4,0), glm::vec3(8,4,0), glm::vec3(-8,4,0)}) {
                    Vertex vertex; vertex.position = p; vertex.normal = {0,0,1}; vertex.color.r = 0;
                    mesh->vertices.push_back(vertex);
                }
                mesh->indices = {0,1,2,0,2,3}; mesh->bounds();
                Draw ground; ground.mesh = mesh; ground.position = {0,100,-16};
                ground.flags = DistantGround | DistantRelief | Unlit;
                auto page = std::make_shared<StaticPage>(); page->draws = {ground};
                if (replacement % 2) page->id = scene.staticPages.front()->id;
                scene.staticPages = {page};
                // Cross floating-origin boundaries while replacing the mesh.
                scene.camera.position.x += 512;
                scene.draws[0].position.x = scene.camera.position.x;
                page->draws[0].position.x = scene.camera.position.x;
                if (replacement == 3) {
                    // Spend this frame's upload allowance before the replacement
                    // sector. Its stable page ID must retain the old terrain.
                    auto blocker = std::make_shared<Mesh>(*mesh); blocker->id = resourceId();
                    auto large = std::make_shared<Texture>(); large->width = large->height = 2048;
                    large->rgba.assign(2048 * 2048 * 4, 255);
                    blocker->material.terrainArray = large; large->array = true;
                    Draw upload = ground; upload.mesh = blocker;
                    upload.position = scene.camera.position + glm::dvec3(0,0,16);
                    scene.draws.push_back(upload);
                    renderer.draw(scene);
                    require(renderer.stats().uploadedBytes > 8 * 1024 * 1024,
                            "Fixture did not exhaust the frame upload allowance");
                    require(renderer.stats().candidates == 3,
                            "Deferred terrain replacement removed the previous sector");
                    require(!renderer.sceneUploadsReady(),
                            "Submitted frame reported ready while visible terrain upload was deferred");
                    scene.draws.pop_back();
                }
                for (int frame = 0; frame < 4; ++frame) renderer.draw(scene);
                require(renderer.sceneUploadsReady(), "Completed terrain replacement stayed loading");
                require(renderer.stats().candidates == 2 && renderer.stats().visible == 2,
                        "Asset memory pressure hid replacement terrain while its object remained visible");
                require(renderer.stats().residentMeshes <= 4, "Travelling retained old terrain meshes indefinitely");
            }
            renderer.draw(scene, nullptr, capture.string());
            auto* after = SDL_LoadBMP(capture.string().c_str()); require(after, "Terrain capture failed");
            auto* a = SDL_ConvertSurfaceFormat(before, SDL_PIXELFORMAT_RGBA32, 0);
            auto* b = SDL_ConvertSurfaceFormat(after, SDL_PIXELFORMAT_RGBA32, 0);
            require(a && b && a->w == b->w && a->h == b->h, "Capture dimensions changed");
            size_t changed = 0;
            for (int y = 0; y < a->h; ++y) for (int x = 0; x < a->w; ++x) {
                const auto* p = static_cast<const uint8_t*>(a->pixels) + y * a->pitch + x * 4;
                const auto* q = static_cast<const uint8_t*>(b->pixels) + y * b->pitch + x * 4;
                changed += std::abs(int(p[0]) - q[0]) + std::abs(int(p[1]) - q[1]) + std::abs(int(p[2]) - q[2]) > 40;
            }
            require(changed > size_t(a->w * a->h / 10), "Resident terrain did not rasterize under memory pressure");
            SDL_FreeSurface(a); SDL_FreeSurface(b); SDL_FreeSurface(before); SDL_FreeSurface(after);
            require(renderer.validationErrors() == 0, "Terrain residency Vulkan validation failed");
            std::cout << "PASS terrain coverage under asset pressure, repeated LOD replacement and origin rebasing\n";
        }
        {
            Renderer renderer(window, true);
            Scene scene; scene.camera.position = {0,100,0}; scene.camera.aspect = 4.f / 3;
            // Each texture alone exceeds a frame's upload allowance. Two
            // successful submissions still leave the second terrain page absent.
            for (int i = 0; i < 2; ++i) {
                auto mesh = boxMesh({1,1,1});
                auto texture = std::make_shared<Texture>();
                texture->width = texture->height = 2048;
                texture->rgba.assign(2048 * 2048 * 4, 255);
                mesh->material.albedo = texture;
                auto page = std::make_shared<TerrainPage>();
                page->width = page->height = 1;
                Draw draw; draw.mesh = mesh; draw.terrain = page;
                draw.flags = Terrain | Unlit; draw.position = {double(i*4),100,-8};
                scene.draws.push_back(draw);
            }
            for (int frame = 0; frame < 2; ++frame) {
                require(renderer.draw(scene), "Budget-pressure frame was not submitted");
                require(!renderer.sceneUploadsReady(), "Two rendered frames concealed pending local terrain uploads");
            }
            require(renderer.draw(scene), "Final terrain upload frame was not submitted");
            require(renderer.sceneUploadsReady(), "Loading did not finish after the last terrain page uploaded");
            require(renderer.stats().terrainUploadedBytes > 0, "Fixture never deferred a terrain page");
            require(renderer.validationErrors() == 0, "Loading upload Vulkan validation failed");
            std::cout << "PASS loading waits for budget-deferred mesh textures and terrain pages\n";
        }
        SDL_DestroyWindow(window); SDL_Vulkan_UnloadLibrary(); SDL_Quit();
        return 0;
    } catch (const std::exception& e) { std::cerr << e.what() << '\n'; SDL_Quit(); return 1; }
}
