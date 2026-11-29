#include "Groundcover.h"
#include <cmath>
#include <algorithm>
namespace yonder::graphics {
namespace {
constexpr float pi = 3.141592654f;
// Shared indexed vertices and surface derivatives prevent segment/triangle lighting seams.
template <class Surface> void patch(Mesh &mesh, int across, int along, int material, glm::vec4 color, Surface surface) {
    uint32_t first = uint32_t(mesh.vertices.size());
    for (int y = 0; y <= along; ++y)
        for (int x = 0; x <= across; ++x) {
            float u = float(x) / across, v = float(y) / along;
            float a = std::clamp(u, .001f, .999f), b = std::clamp(v, .001f, .999f);
            auto du = surface(a + .0005f, b) - surface(a - .0005f, b);
            auto dv = surface(a, b + .0005f) - surface(a, b - .0005f);
            Vertex vertex;
            vertex.position = surface(u, v);
            vertex.normal = glm::normalize(glm::cross(du, dv));
            vertex.uv = {(material + .015f + .97f * u) * .25f, .015f + .97f * v};
            vertex.color = color * glm::vec4(glm::vec3(.78f + .22f * std::sin(v * pi * .5f)), 1);
            mesh.vertices.push_back(vertex);
        }
    for (int y = 0; y < along; ++y)
        for (int x = 0; x < across; ++x) {
            uint32_t a = first + y * (across + 1) + x, b = a + 1, c = b + across + 1, d = c - 1;
            for (const auto triangle : {glm::uvec3(a, b, c), glm::uvec3(a, c, d)}) {
                auto ab = mesh.vertices[triangle.y].position - mesh.vertices[triangle.x].position;
                auto ac = mesh.vertices[triangle.z].position - mesh.vertices[triangle.x].position;
                if (glm::length(glm::cross(ab, ac)) > 1e-9f)
                    mesh.indices.insert(mesh.indices.end(), {triangle.x, triangle.y, triangle.z});
            }
        }
}
void leaf(Mesh &mesh, glm::vec3 root, glm::vec3 outward, float reach, float height, float width, float curl, int along,
          int across, glm::vec4 color, int material = 0, bool crawl = false) {
    const auto first = mesh.vertices.size();
    glm::vec3 side{-outward.z, 0, outward.x};
    patch(mesh, across, along, material, color, [=](float u, float t) {
        float s = u * 2 - 1, envelope = std::pow(std::max(0.f, std::sin(pi * t)), .75f);
        float w = width * envelope * (1 + .09f * std::sin(t * 67) * std::sin(pi * t));
        return root + outward * (reach * t * t) + side * (s * w) +
               glm::vec3(0,
                         height * std::sin(t * 2.35f) +
                             width * envelope * (.24f * (1 - s * s) + curl * s * s * t + .12f * s * std::sin(t * 6)),
                         0);
    });
    if (crawl && along >= 6) {
        SurfacePath path;
        // Centre-line edges are part of the rendered triangulation. Keeping
        // away from narrow tips and crowded stems keeps the bodies supported
        // and exposed instead of hidden underneath overlapping leaves.
        for (int row = along / 2; row <= along - 2; ++row) {
            const auto &v = mesh.vertices[first + row * (across + 1) + across / 2];
            path.points.push_back({v.position, v.normal});
        }
        mesh.crawlPaths.push_back(std::move(path));
    }
}
void wildflowers(Mesh &mesh, int species, bool detailed) {
    // Daisy, buttercup, poppy, cornflower, clover and harebell share the
    // existing atlas, but retain distinct head shapes, foliage and heights.
    const float heights[] = {.38f, .29f, .57f, .48f, .19f, .50f};
    const glm::vec4 petals[] = {{.96f,.94f,.81f,1}, {.98f,.72f,.055f,1}, {.88f,.055f,.045f,1},
                               {.20f,.32f,.86f,1}, {.77f,.24f,.49f,1}, {.43f,.38f,.86f,1}};
    auto stem = [&](glm::vec3 from, glm::vec3 to, float radius) {
        patch(mesh, detailed ? 8 : 5, 3, 3, {.17f,.30f,.07f,1}, [=](float u, float v) {
            const float angle = -u * 2 * pi, r = radius * (1 - .3f * v);
            return glm::mix(from, to, v) + glm::vec3(std::cos(angle) * r, 0, std::sin(angle) * r);
        });
    };
    auto dome = [&](glm::vec3 centre, float radius, float height, glm::vec4 color) {
        patch(mesh, detailed ? 16 : 8, detailed ? 5 : 3, 2, color, [=](float u, float v) {
            const float angle = u * 2 * pi, theta = v * pi * .5f;
            return centre + glm::vec3(std::cos(angle) * radius * std::sin(theta), height * std::cos(theta),
                                       std::sin(angle) * radius * std::sin(theta));
        });
    };
    for (int plant = 0; plant < 3; ++plant) {
        const float angle = plant * 2.399963f + species * .47f;
        const glm::vec3 outward{std::cos(angle), 0, std::sin(angle)};
        const glm::vec3 root = outward * (.15f + plant * .04f);
        const float height = heights[species] * (.87f + plant * .17f);
        const glm::vec3 top = root + outward * (.025f + .02f * plant) + glm::vec3(0, height, 0);
        stem(root, top, species == 2 ? .006f : .004f);
        for (int n = 0; n < 3; ++n) {
            const float a = angle + n * 2.4f;
            const glm::vec3 out{std::cos(a), 0, std::sin(a)};
            const bool broad = species == 4;
            leaf(mesh, glm::mix(root, top, .18f + n * .17f), out, broad ? .11f : .16f,
                 broad ? .032f : .06f, broad ? .05f : species == 3 || species == 5 ? .014f : .026f,
                 .4f, detailed ? 8 : 4, detailed && broad ? 4 : 2, {.18f,.34f,.075f,1}, 0, detailed);
        }
        const auto color = petals[species] * glm::vec4(glm::vec3(.9f + plant * .05f), 1);
        if (species == 4) {
            // A rounded clover head made of small florets, rather than petals
            // surrounding a disc. Both LODs retain the same flower count.
            for (int floret = 0; floret < 19; ++floret) {
                const float a = floret * 2.399963f, radial = std::sqrt(floret / 19.f);
                const glm::vec3 centre = top + glm::vec3(std::cos(a) * .047f * radial,
                    .045f * std::sqrt(1 - radial * radial), std::sin(a) * .047f * radial);
                patch(mesh, detailed ? 6 : 4, 3, 1, color, [=](float u, float v) {
                    const float angle = -u * 2 * pi, r = .012f * std::sin(pi * v);
                    return centre + glm::vec3(std::cos(angle) * r, v * .028f, std::sin(angle) * r);
                });
            }
        } else if (species == 5) {
            // Hanging, five-lobed bells branch off a taller wiry stem.
            for (int bell = 0; bell < 4; ++bell) {
                const float a = angle + bell * 2.4f;
                const auto base = glm::mix(root, top, .62f + bell * .125f);
                const auto centre = base + glm::vec3(std::cos(a) * .065f, .018f, std::sin(a) * .065f);
                stem(base, centre, .002f);
                patch(mesh, detailed ? 20 : 10, detailed ? 6 : 3, 1, color, [=](float u, float v) {
                    const float angle = -u * 2 * pi;
                    const float r = .032f * (.28f + .72f * v * v);
                    return centre + glm::vec3(std::cos(angle) * r,
                        -.067f * v + .009f * std::cos(angle * 5) * v * v, std::sin(angle) * r);
                });
            }
        } else {
            const int count = species == 0 ? 13 : species == 1 ? 5 : species == 2 ? 4 : 10;
            const float reach[] = {.10f, .060f, .112f, .086f};
            const float rise[] = {.022f, .043f, .085f, .039f};
            const float width[] = {.021f, .044f, .088f, .025f};
            for (int petal = 0; petal < count; ++petal) {
                const float a = angle + petal * 2 * pi / count;
                const glm::vec3 out{std::cos(a), 0, std::sin(a)};
                leaf(mesh, top, out, reach[species], rise[species], width[species], species == 2 ? 1.5f : .5f,
                     detailed ? 10 : 4, detailed ? 4 : 2, color, 1);
                if (species == 3)
                    leaf(mesh, top + glm::vec3(0,.017f,0), out, .052f, .046f, .011f, .8f,
                         detailed ? 6 : 3, 2, {.38f,.23f,.70f,1}, 1);
            }
            dome(top, species == 2 ? .034f : .025f, species == 3 ? .04f : .025f,
                 species == 2 ? glm::vec4(.10f,.055f,.08f,1) :
                 species == 3 ? glm::vec4(.23f,.12f,.42f,1) : glm::vec4(.88f,.52f,.045f,1));
        }
    }
}
} // namespace
std::shared_ptr<Mesh> groundClutterMesh(uint32_t variant, const SurfaceMaterial &material) {
    auto mesh = std::make_shared<Mesh>();
    mesh->material = material;
    uint32_t seed = 0x937ac1u + variant * 19349663u;
    auto random = [&] {
        seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5;
        return float(seed >> 8) / 16777216.f;
    };
    // Five asymmetric earth/sod hummocks and four smaller embedded stones.
    // Shared radial surfaces retain a buried skirt instead of a visible disc edge.
    for (int clump = 0; clump < 9; ++clump) {
        bool stone = clump >= 5;
        float radius = stone ? .09f + random() * .15f : .35f + random() * .30f;
        float height = stone ? .08f + random() * .14f : .17f + random() * .16f;
        float margin = radius * 1.2f;
        glm::vec3 root{margin + random() * (4 - 2 * margin), 0, -margin - random() * (4 - 2 * margin)};
        float phase = random() * 2 * pi, stretch = .65f + random() * .4f;
        float materialKind = stone ? 2.f : clump == 0 ? 0.f : 1.f;
        size_t first = mesh->vertices.size();
        patch(*mesh, stone ? 12 : 20, stone ? 4 : 7, 0, glm::vec4(1), [=](float u, float r) {
            float angle = u * 2 * pi;
            float edge = 1 + .12f * std::sin(angle * 3 + phase) + .07f * std::cos(angle * 5 - phase);
            float x = std::cos(angle) * r, z = std::sin(angle) * r;
            float dome = stone ? std::pow(std::max(0.f, 1 - r * r), .55f) :
                                 std::pow(std::max(0.f, 1 - r * r), 1.45f);
            float lobes = 1 + .25f * std::sin(x * 5 + phase) * r + .18f * std::cos(z * 6 - phase) * r;
            return root + glm::vec3(x * radius * edge, height * dome * lobes - .035f,
                                    z * radius * edge * stretch);
        });
        glm::vec3 tone = stone ? glm::vec3(.78f + random() * .22f) :
                         glm::vec3(.78f + random() * .18f, .86f + random() * .14f, .68f + random() * .20f);
        for (size_t i = first; i < mesh->vertices.size(); ++i) {
            auto &v = mesh->vertices[i];
            v.uv = {v.position.x * .5f, -v.position.z * .5f};
            v.color = {tone, materialKind};
            v.joints.z = uint32_t(std::round(root.x * (65535.f / 4)));
            v.joints.w = uint32_t(std::round(-root.z * (65535.f / 4)));
        }
    }
    mesh->bounds();
    return mesh;
}
std::shared_ptr<Mesh> terrainReliefMesh(const SurfaceMaterial &material) {
    auto mesh = std::make_shared<Mesh>();
    mesh->material = material;
    // Eight input triangles per tile; the GPU resolves ground hummocks and
    // steep rock faces at a density chosen from their actual surface length.
    mesh->nearRelief = true;
    constexpr uint32_t cells = 2, stride = cells + 1;
    constexpr float step = 4.f / cells;
    for (uint32_t y = 0; y <= cells; ++y)
        for (uint32_t x = 0; x <= cells; ++x) {
            Vertex v;
            v.position = {x * step, 0, -float(y) * step};
            v.uv = {x * step * .5f, y * step * .5f};
            mesh->vertices.push_back(v);
        }
    for (uint32_t y = 0; y < cells; ++y)
        for (uint32_t x = 0; x < cells; ++x) {
            uint32_t a = y * stride + x;
            mesh->indices.insert(mesh->indices.end(), {a, a + 1, a + stride + 1, a, a + stride + 1, a + stride});
        }
    mesh->bounds();
    return mesh;
}
std::shared_ptr<Mesh> rainVolumeMesh() {
    auto mesh = std::make_shared<Mesh>();
    uint32_t seed = 0x47e51u;
    auto random = [&] {
        seed = seed * 1664525u + 1013904223u;
        return float(seed >> 8) / 16777216.f;
    };
    for (int i = 0; i < 8192; ++i) {
        glm::vec3 sample{random(), random(), random()};
        uint32_t base = uint32_t(mesh->vertices.size());
        for (int j = 0; j < 4; ++j) {
            Vertex v;
            v.position = sample;
            v.uv = {j == 1 || j == 2 ? 1.f : -1.f, j >= 2 ? 1.f : 0.f};
            mesh->vertices.push_back(v);
        }
        mesh->indices.insert(mesh->indices.end(), {base, base + 1, base + 2, base, base + 2, base + 3});
    }
    mesh->bounds();
    return mesh;
}
std::shared_ptr<Mesh> groundDustMesh() {
    auto mesh = std::make_shared<Mesh>();
    for (int i = 0; i < 12; ++i) {
        float x = std::fmod(i * 1.618f + .31f, 4.f), z = -std::fmod(i * 2.137f + .71f, 4.f);
        uint32_t first = uint32_t(mesh->vertices.size());
        for (int corner = 0; corner < 4; ++corner) {
            Vertex vertex;
            vertex.position = {x, std::fmod(i * .618f, 1.f), z};
            vertex.uv = {corner == 1 || corner == 2 ? 1.f : 0.f, corner >= 2 ? 1.f : 0.f};
            mesh->vertices.push_back(vertex);
        }
        mesh->indices.insert(mesh->indices.end(), {first, first + 1, first + 2, first, first + 2, first + 3});
    }
    mesh->bounds();
    return mesh;
}
std::shared_ptr<Mesh> grassVolumeMesh() {
    // Continuous strand ribbons avoid shell slicing at eye level. A single shared
    // tile supplies 96 curved blades/m²; terrain placement and wind run on GPU.
    auto mesh = std::make_shared<Mesh>();
    uint32_t seed = 0x936da2u;
    auto random = [&] {
        seed = seed * 1664525u + 1013904223u;
        return float(seed >> 8) / 16777216.f;
    };
    for (int clump = 0; clump < 512; ++clump) {
        glm::vec3 center{random() * 3.72f + .14f, 0, -random() * 3.72f - .14f};
        float clumpHeight = .50f + random() * .62f;
        for (int blade = 0; blade < 3; ++blade) {
            float angle = random() * 2 * pi, height = clumpHeight * (.70f + random() * .30f);
            glm::vec3 root = center + glm::vec3(std::cos(angle) * .035f, 0, std::sin(angle) * .035f);
            float width = .009f + random() * .011f, bend = .04f + random() * .15f;
            glm::vec3 outward{std::cos(angle), 0, std::sin(angle)}, side{-outward.z, 0, outward.x};
            glm::vec4 color = glm::mix(glm::vec4(.10, .20, .035, 1), glm::vec4(.29, .38, .085, 1), random());
            const uint32_t first = uint32_t(mesh->vertices.size());
            for (int segment = 0; segment <= 4; ++segment) {
                float t = segment * .25f;
                for (float sign : {-1.f, 1.f}) {
                    Vertex v;
                    v.position = root + outward * (bend * t * t) + side * (sign * width * (1 - t) * (.7f + .6f * std::sin(t * pi))) +
                                 glm::vec3(0, height * (1.1f * t - .28f * t * t * t), 0);
                    v.normal = glm::normalize(-outward + glm::vec3(0, 2 * bend * t / (height * .42f * (1.1f - .84f * t * t)), 0));
                    v.uv = {(sign + 1) * .5f, t};
                    v.color = color;
                    v.joints.z = uint32_t(std::round(root.x * (65535.f / 4)));
                    v.joints.w = uint32_t(std::round(-root.z * (65535.f / 4)));
                    mesh->vertices.push_back(v);
                }
            }
            for (uint32_t segment = 0; segment < 4; ++segment) {
                uint32_t a = first + segment * 2;
                mesh->indices.insert(mesh->indices.end(), {a, a + 1, a + 2});
                if (segment < 3) mesh->indices.insert(mesh->indices.end(), {a + 1, a + 3, a + 2});
            }
        }
    }
    mesh->bounds();
    return mesh;
}

std::shared_ptr<Mesh> groundcoverMesh(int kind, bool detailed, const SurfaceMaterial &material) {
    auto mesh = std::make_shared<Mesh>();
    mesh->material = material;
    if (kind == 4 || kind >= 7) {
        wildflowers(*mesh, kind == 4 ? 0 : kind - 6, detailed);
    } else if(kind==5 || kind==6) {
        // Shared stem/leaf surfaces, batched exactly like the existing plants.
        for(int stem=0;stem<9;++stem) {
            const float a=stem*2.399963f;
            const glm::vec3 out{std::cos(a),0,std::sin(a)};
            const glm::vec3 root=out*(.04f+.03f*(stem%4));
            const float h=(kind==5?1.05f:.28f)+(stem%4)*(kind==5?.17f:.05f);
            const glm::vec3 top=root+glm::vec3(.045f*std::sin(stem),h,.035f*std::cos(stem))+
                (kind==6 ? out*.16f : glm::vec3(0));
            patch(*mesh,detailed?8:4,3,3,kind==5?glm::vec4(.35,.4,.15,1):glm::vec4(.28,.22,.12,1),[=](float u,float v){
                float angle=-u*2*pi,r=(kind==5?.009f:.006f)*(1-.4f*v);
                return glm::mix(root,top,v)+glm::vec3(std::cos(angle)*r,0,std::sin(angle)*r);
            });
            for(int n=1;n<=4;++n) {
                const glm::vec3 base=glm::mix(root,top,n*.18f);
                leaf(*mesh,base,n%2?out:-out,kind==5?.30f:.075f,kind==5?.12f:.025f,
                    kind==5?.022f:.008f,.5f,detailed?6:3,2,{.22,.32,.08,1});
            }
            if(kind==5) {
                patch(*mesh,detailed?10:5,4,3,{.48,.34,.18,1},[=](float u,float v){
                    const float angle=-u*2*pi,r=std::sin(v*pi)*.035f;
                    return top+glm::vec3(std::cos(angle)*r,(v-.5f)*.25f,std::sin(angle)*r);
                });
            } else {
                // Small bell clusters run down woody shoots, rather than one
                // large flower head. The distant mesh keeps the same silhouette.
                for(int bell=0;bell<(detailed?7:4);++bell) {
                    const float angle=bell*2.4f,at=.56f+.055f*bell*(detailed?1.f:2.f);
                    const glm::vec3 centre=glm::mix(root,top,at)+glm::vec3(std::cos(angle)*.017f,0,std::sin(angle)*.017f);
                    patch(*mesh,detailed?6:4,3,1,{.58,.24,.45,1},[=](float u,float v){
                        const float a=-u*2*pi,r=.012f*(.55f+.45f*std::sin(v*pi));
                        return centre+glm::vec3(std::cos(a)*r,(v-.5f)*.022f,std::sin(a)*r);
                    });
                }
            }
        }
    } else if (kind < 3) {
        const int leaves = kind == 0 ? 31 : kind == 1 ? 5 : 5;
        for (int i = 0; i < leaves; ++i) {
            float angle = i * 2.399963f + .23f * std::sin(i * 7.13f);
            glm::vec3 out{std::cos(angle), 0, std::sin(angle)}, side{-out.z, 0, out.x};
            float height = kind == 0 ? .16f + .048f * (i % 7) : kind == 1 ? .36f + .055f * (i % 4) : .22f + .026f * (i % 5);
            float reach = kind == 0 ? .12f + .055f * (i % 6) : kind == 1 ? .50f + .055f * (i % 4) : .27f + .04f * (i % 4);
            glm::vec3 root = kind == 0 ? out * (.015f + .022f * (i % 5)) : glm::vec3(0);
            glm::vec4 color = glm::mix(glm::vec4(.095, .20, .045, 1), glm::vec4(.28, .40, .11, 1), (i % 5) / 4.f);
            leaf(*mesh, root, out, reach, height,
                 kind == 0   ? .011f + .002f * (i % 5)
                 : kind == 1 ? .004f
                             : .085f,
                 .5f, detailed ? 8 : 4, detailed && kind == 2 ? 6 : 2, color, 0, detailed && kind == 2);
            if (kind == 1)
                for (int pinna = 1; pinna < 13; ++pinna) {
                    float t = pinna / 14.f;
                    glm::vec3 base = out * (reach * t * t) + glm::vec3(0, height * std::sin(t * 2.35f), 0);
                    for (float sign : {-1.f, 1.f})
                        leaf(*mesh, base, glm::normalize(side * sign + out * .42f), .28f * std::sin(pi * t) * (1 - .5f * t), .018f * (1 - t),
                             .033f * (1 - t), .5f, detailed ? 5 : 3, 2, color);
                }
        }
    } else {
        for (int plant = 0; plant < 3; ++plant) {
            float angle = plant * 2.4f;
            glm::vec3 root{std::cos(angle) * .24f, 0, std::sin(angle) * .24f};
            float height = .12f + plant * .055f;
            glm::vec3 top = root + glm::vec3(.035f * plant, height, 0);
            patch(*mesh, detailed ? 12 : 6, 3, 3, {.69, .57, .38, 1}, [=](float u, float v) {
                float a = -u * 2 * pi, r = .022f * (1 - .3f * v);
                return glm::mix(root, top, v) + glm::vec3(std::cos(a) * r, 0, std::sin(a) * r);
            });
            float radius = .10f + plant * .035f;
            glm::vec4 color = plant == 0 ? glm::vec4(.73, .12, .055, 1)
                              : plant == 1 ? glm::vec4(.89, .49, .075, 1)
                                           : glm::vec4(.38, .20, .09, 1);
            // A smooth bell with a curved lip; the underside is a separate gilled material.
            patch(*mesh, detailed ? 32 : 16, detailed ? 9 : 4, 2, color, [=](float u, float v) {
                float a = u * 2 * pi, theta = v * pi * .5f;
                float r = radius * std::sin(theta) * (1 + .025f * std::sin(a * 5) * v);
                return top + glm::vec3(std::cos(a) * r, radius * .6f * std::cos(theta), std::sin(a) * r);
            });
            patch(*mesh, detailed ? 32 : 16, 2, 3, {.59, .43, .26, 1}, [=](float u, float v) {
                float a = -u * 2 * pi, r = radius * (.14f + .86f * v);
                return top + glm::vec3(std::cos(a) * r, -.025f * (1 - v), std::sin(a) * r);
            });
        }
    }
    mesh->bounds();
    mesh->minimum -= glm::vec3(.08f, 0, .08f);
    mesh->maximum += glm::vec3(.08f, 0, .08f);
    return mesh;
}
} // namespace yonder::graphics
