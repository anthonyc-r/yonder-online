#include "RenderTypes.h"
#include "TriangleBvh.h"
#include <algorithm>
#include <cmath>
#include <limits>
namespace yonder::graphics {
void Mesh::bounds() {
    minimum = glm::vec3(std::numeric_limits<float>::max());
    maximum = -minimum;
    for (const auto &v : vertices) {
        minimum = glm::min(minimum, v.position);
        maximum = glm::max(maximum, v.position);
    }
    if (vertices.empty())
        minimum = maximum = glm::vec3(0);
    std::vector<glm::vec3> positions;
    positions.reserve(vertices.size());
    for (const auto &v : vertices)
        positions.push_back(v.position);
    picking = std::make_shared<TriangleBvh>();
    picking->build(std::move(positions), indices);
}
glm::mat4 Camera::view() const {
    glm::vec3 f{std::sin(yaw) * std::cos(pitch), std::sin(pitch), -std::cos(yaw) * std::cos(pitch)};
    return glm::lookAt(glm::vec3(0), f, glm::vec3(0, 1, 0));
}
glm::mat4 Camera::projection() const {
    // Floating-point reversed Z preserves water/terrain separation across the 12 km view.
    auto p = glm::perspective(fov, std::max(.01f, aspect), farPlane, nearPlane);
    p[1][1] *= -1;
    return p;
}
Ray Camera::ray(float x, float y) const {
    auto p = glm::inverse(viewProjection()) * glm::vec4(x * 2 - 1, y * 2 - 1, 1, 1);
    return {position, glm::normalize(glm::vec3(p) / p.w)};
}
bool sphereVisible(const glm::mat4 &m, glm::vec3 p, float radius) {
    for (int plane = 0; plane < 6; ++plane) {
        glm::vec4 a;
        for (int c = 0; c < 4; ++c)
            a[c] = plane == 4 ? m[c][2] : m[c][3] + (plane % 2 ? -1.f : 1.f) * m[c][plane / 2];
        if (glm::dot(glm::vec3(a), p) + a.w < -radius * glm::length(glm::vec3(a)))
            return false;
    }
    return true;
}
bool intersect(const Mesh &mesh, const Ray &ray, float minT, float maxT, float &distance, uint32_t* triangle) {
    if (mesh.picking)
        return mesh.picking->intersect(glm::vec3(ray.origin), ray.direction, minT, maxT, distance, triangle);
    // Slab test before exact triangle picking; ray direction retains world-distance units.
    auto origin = glm::vec3(ray.origin);
    float lo = minT, hi = maxT;
    for (int axis = 0; axis < 3; ++axis) {
        if (std::abs(ray.direction[axis]) < 1e-9f) {
            if (origin[axis] < mesh.minimum[axis] || origin[axis] > mesh.maximum[axis])
                return false;
            continue;
        }
        float a = (mesh.minimum[axis] - origin[axis]) / ray.direction[axis],
              b = (mesh.maximum[axis] - origin[axis]) / ray.direction[axis];
        if (a > b)
            std::swap(a, b);
        lo = std::max(lo, a);
        hi = std::min(hi, b);
        if (lo > hi)
            return false;
    }
    bool hit = false;
    for (size_t i = 0; i + 2 < mesh.indices.size(); i += 3) {
        const auto a = mesh.vertices[mesh.indices[i]].position, b = mesh.vertices[mesh.indices[i + 1]].position,
                   c = mesh.vertices[mesh.indices[i + 2]].position;
        auto e1 = b - a, e2 = c - a, p = glm::cross(ray.direction, e2);
        float determinant = glm::dot(e1, p);
        if (std::abs(determinant) < 1e-9f)
            continue;
        float inv = 1 / determinant;
        auto t = origin - a;
        float u = glm::dot(t, p) * inv;
        if (u < 0 || u > 1)
            continue;
        auto q = glm::cross(t, e1);
        float v = glm::dot(ray.direction, q) * inv;
        if (v < 0 || u + v > 1)
            continue;
        float d = glm::dot(e2, q) * inv;
        if (d >= minT && d < maxT) {
            maxT = d;
            distance = d;
            if (triangle) *triangle = uint32_t(i / 3);
            hit = true;
        }
    }
    return hit;
}
bool intersectSkinned(const Mesh &mesh, const std::vector<glm::mat4> &bones, const Ray &ray, float minT, float maxT,
                      float &distance, uint32_t* triangle) {
    if (bones.empty())
        return intersect(mesh, ray, minT, maxT, distance, triangle);
    Mesh pose;
    pose.vertices = mesh.vertices;
    pose.indices = mesh.indices;
    pose.minimum = glm::vec3(std::numeric_limits<float>::max());
    pose.maximum = -pose.minimum;
    for (auto &v : pose.vertices) {
        if (glm::dot(v.weights, glm::vec4(1)) > .001f) {
            glm::vec4 p(0);
            for (int j = 0; j < 4; ++j)
                if (v.weights[j] > 0)
                    p += bones.at(v.joints[j]) * glm::vec4(v.position, 1) * v.weights[j];
            v.position = glm::vec3(p);
        }
        pose.minimum = glm::min(pose.minimum, v.position);
        pose.maximum = glm::max(pose.maximum, v.position);
    }
    return intersect(pose, ray, minT, maxT, distance, triangle);
}
std::shared_ptr<Mesh> boxMesh(glm::vec3 s, glm::vec4 color) {
    auto mesh = std::make_shared<Mesh>();
    glm::vec3 p[8] = {{-s.x / 2, 0, -s.z / 2},   {s.x / 2, 0, -s.z / 2},  {s.x / 2, s.y, -s.z / 2},
                      {-s.x / 2, s.y, -s.z / 2}, {-s.x / 2, 0, s.z / 2},  {s.x / 2, 0, s.z / 2},
                      {s.x / 2, s.y, s.z / 2},   {-s.x / 2, s.y, s.z / 2}};
    int faces[6][4] = {{0, 3, 2, 1}, {5, 6, 7, 4}, {4, 7, 3, 0}, {1, 2, 6, 5}, {3, 7, 6, 2}, {4, 0, 1, 5}};
    for (auto &f : faces) {
        auto n = glm::normalize(glm::cross(p[f[1]] - p[f[0]], p[f[2]] - p[f[0]]));
        uint32_t b = uint32_t(mesh->vertices.size());
        for (int i = 0; i < 4; ++i) {
            Vertex v;
            v.position = p[f[i]];
            v.normal = n;
            v.uv = {i == 1 || i == 2 ? 1.f : 0.f, i >= 2 ? 1.f : 0.f};
            v.color = color;
            mesh->vertices.push_back(v);
        }
        mesh->indices.insert(mesh->indices.end(), {b, b + 1, b + 2, b, b + 2, b + 3});
    }
    mesh->bounds();
    return mesh;
}
} // namespace yonder::graphics
