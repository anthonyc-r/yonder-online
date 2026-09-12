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
          int across, glm::vec4 color, int material = 0) {
    glm::vec3 side{-outward.z, 0, outward.x};
    patch(mesh, across, along, material, color, [=](float u, float t) {
        float s = u * 2 - 1, envelope = std::pow(std::max(0.f, std::sin(pi * t)), .75f);
        float w = width * envelope * (1 + .035f * std::sin(t * 39));
        return root + outward * (reach * t * t) + side * (s * w) +
               glm::vec3(0,
                         height * std::sin(t * 1.95f) +
                             width * envelope * (.24f * (1 - s * s) + curl * s * s * t + .12f * s * std::sin(t * 6)),
                         0);
    });
}
} // namespace
std::shared_ptr<Mesh> groundcoverMesh(int kind, bool detailed, const SurfaceMaterial &material) {
    auto mesh = std::make_shared<Mesh>();
    mesh->material = material;
    if (kind < 3) {
        const int leaves = kind == 0 ? 19 : kind == 1 ? 7 : 7;
        for (int i = 0; i < leaves; ++i) {
            float angle = i * 2.399963f;
            glm::vec3 out{std::cos(angle), 0, std::sin(angle)}, side{-out.z, 0, out.x};
            float height = kind == 0 ? .32f + .035f * (i % 6) : kind == 1 ? .65f : .32f + .035f * (i % 5);
            float reach = kind == 0 ? .15f : .42f + .035f * (i % 4);
            glm::vec3 root = kind == 0 ? out * (.10f + .055f * (i % 7)) : glm::vec3(0);
            glm::vec4 color = glm::mix(glm::vec4(.18, .33, .055, 1), glm::vec4(.42, .57, .14, 1), (i % 5) / 4.f);
            leaf(*mesh, root, out, reach, height,
                 kind == 0   ? .018f
                 : kind == 1 ? .008f
                             : .14f,
                 .5f, detailed ? 12 : 5, detailed && kind == 2 ? 6 : 2, color);
            if (kind == 1)
                for (int pinna = 1; pinna < 9; ++pinna) {
                    float t = pinna / 10.f;
                    glm::vec3 base = out * (reach * t * t) + glm::vec3(0, height * std::sin(t * 1.95f), 0);
                    for (float sign : {-1.f, 1.f})
                        leaf(*mesh, base, glm::normalize(side * sign + out * .42f), .24f * (1 - t), .055f * (1 - t),
                             .026f * (1 - t), .5f, detailed ? 6 : 3, 2, color);
                }
        }
    } else {
        for (int plant = 0; plant < 3; ++plant) {
            float angle = plant * 2.4f;
            glm::vec3 root{std::cos(angle) * .24f, 0, std::sin(angle) * .24f};
            float height = kind == 3 ? .12f + plant * .055f : .38f + plant * .08f;
            glm::vec3 top = root + glm::vec3(.035f * plant, height, 0);
            float stalk = kind == 3 ? .022f : .006f;
            patch(*mesh, detailed ? 12 : 6, 3, 3,
                  kind == 3 ? glm::vec4(.69, .57, .38, 1) : glm::vec4(.16, .29, .055, 1), [=](float u, float v) {
                      float a = -u * 2 * pi, r = stalk * (1 - .3f * v);
                      return glm::mix(root, top, v) + glm::vec3(std::cos(a) * r, 0, std::sin(a) * r);
                  });
            if (kind == 3) {
                float radius = .10f + plant * .035f;
                glm::vec4 color = plant == 0   ? glm::vec4(.73, .12, .055, 1)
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
            } else {
                glm::vec4 color = plant == 0   ? glm::vec4(.86, .075, .30, 1)
                                  : plant == 1 ? glm::vec4(.64, .19, .76, 1)
                                               : glm::vec4(.95, .63, .085, 1);
                for (int petal = 0; petal < 7; ++petal) {
                    float a = petal * 2 * pi / 7;
                    glm::vec3 out{std::cos(a), 0, std::sin(a)};
                    leaf(*mesh, top, out, .135f, .065f, .047f, .8f, detailed ? 10 : 4, detailed ? 4 : 2, color, 1);
                    if (petal % 2 == 0)
                        leaf(*mesh, glm::mix(root, top, .3f + .05f * petal), out, .18f, .075f, .033f, .4f,
                             detailed ? 8 : 4, 2, {.21, .37, .07, 1});
                }
                patch(*mesh, detailed ? 20 : 10, 4, 2, {.82, .49, .045, 1}, [=](float u, float v) {
                    float a = u * 2 * pi, theta = v * pi * .5f;
                    return top + glm::vec3(std::cos(a) * .031f * std::sin(theta), .027f * std::cos(theta),
                                           std::sin(a) * .031f * std::sin(theta));
                });
            }
        }
    }
    mesh->bounds();
    mesh->minimum -= glm::vec3(.08f, 0, .08f);
    mesh->maximum += glm::vec3(.08f, 0, .08f);
    return mesh;
}
} // namespace yonder::graphics
