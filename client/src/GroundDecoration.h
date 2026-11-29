#pragma once
#include "render/RenderTypes.h"
#include <algorithm>
#include <cmath>
#include <map>

namespace yonder {
// Small, local presentation effects. These identities never enter the protocol.
struct GroundDecoration {
    uint16_t x = 0, y = 0;
    uint32_t slot = 0;
    bool stone = false, valid = false;
    bool operator==(const GroundDecoration& other) const {
        return valid == other.valid && x == other.x && y == other.y && slot == other.slot && stone == other.stone;
    }
};
inline uint32_t clutterVariant(int x, int y) {
    uint32_t seed = uint32_t(x) * 73856093u ^ uint32_t(y) * 19349663u;
    return (seed ^ (seed >> 16)) % 3;
}
// Each embedded stone has its own root encoded in the existing clutter mesh.
inline uint32_t clutterRoot(const graphics::Vertex& vertex) {
    return uint32_t(vertex.joints.z) | (uint32_t(vertex.joints.w) << 16);
}
template<class Keep> std::shared_ptr<graphics::Mesh> clutterSubset(const graphics::Mesh& source, Keep keep) {
    auto mesh = std::make_shared<graphics::Mesh>();
    mesh->material = source.material;
    std::map<uint32_t,uint32_t> remap;
    for (size_t i = 0; i < source.indices.size(); i += 3) {
        if (!keep(source.vertices[source.indices[i]])) continue;
        for (size_t j = i; j < i+3; ++j) {
            auto [found, added] = remap.emplace(source.indices[j], uint32_t(mesh->vertices.size()));
            if (added) mesh->vertices.push_back(source.vertices[source.indices[j]]);
            mesh->indices.push_back(found->second);
        }
    }
    mesh->bounds();
    return mesh;
}
inline bool decorationBoundsHit(const graphics::Draw& draw, const graphics::Ray& ray, float maxDistance, float& distance, float verticalMargin = 0) {
    if (!draw.mesh) return false;
    const auto inverse = glm::inverse(glm::mat4_cast(draw.rotation) * glm::scale(glm::mat4(1), draw.scale));
    const auto origin = glm::vec3(inverse * glm::vec4(glm::vec3(ray.origin-draw.position),1));
    const auto direction = glm::vec3(inverse * glm::vec4(ray.direction,0));
    const auto minimum = draw.mesh->minimum-glm::vec3(0,verticalMargin,0);
    const auto maximum = draw.mesh->maximum+glm::vec3(0,verticalMargin,0);
    float near = .02f, far = maxDistance;
    for (int axis = 0; axis < 3; ++axis) {
        if (std::abs(direction[axis]) < 1e-6f) {
            if (origin[axis] < minimum[axis] || origin[axis] > maximum[axis]) return false;
        } else {
            float a = (minimum[axis]-origin[axis])/direction[axis];
            float b = (maximum[axis]-origin[axis])/direction[axis];
            near = std::max(near,std::min(a,b)); far = std::min(far,std::max(a,b));
            if (near > far) return false;
        }
    }
    distance = near;
    return true;
}
} // namespace yonder
