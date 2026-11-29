#pragma once
#include <glm/glm.hpp>
#include <algorithm>
#include <cstdint>
#include <limits>
#include <numeric>
#include <stdexcept>
#include <vector>
namespace yonder {
// A mesh-space acceleration structure shared by static instances.
class TriangleBvh {
    struct Bounds {
        glm::vec3 low{std::numeric_limits<float>::max()}, high{-std::numeric_limits<float>::max()};
        void merge(glm::vec3 p) {
            low = glm::min(low, p);
            high = glm::max(high, p);
        }
        bool hit(glm::vec3 origin, glm::vec3 direction, float minT, float maxT, float &entry) const {
            for (int axis = 0; axis < 3; ++axis) {
                if (std::abs(direction[axis]) < 1e-9f) {
                    if (origin[axis] < low[axis] || origin[axis] > high[axis])
                        return false;
                    continue;
                }
                float a = (low[axis] - origin[axis]) / direction[axis],
                      b = (high[axis] - origin[axis]) / direction[axis];
                if (a > b)
                    std::swap(a, b);
                minT = std::max(minT, a);
                maxT = std::min(maxT, b);
                if (minT > maxT)
                    return false;
            }
            entry = minT;
            return true;
        }
    };
    struct Node {
        Bounds bounds;
        uint32_t begin = 0, count = 0, left = 0, right = 0;
    };
    std::vector<glm::vec3> vertices_;
    std::vector<uint32_t> indices_, triangles_;
    std::vector<Node> nodes_;
    glm::vec3 centroid(uint32_t tri) const {
        return (vertices_[indices_[tri * 3]] + vertices_[indices_[tri * 3 + 1]] + vertices_[indices_[tri * 3 + 2]]) /
               3.f;
    }
    uint32_t buildNode(uint32_t begin, uint32_t count) {
        uint32_t index = uint32_t(nodes_.size());
        nodes_.emplace_back();
        Bounds centres;
        for (uint32_t i = begin; i < begin + count; ++i) {
            auto tri = triangles_[i];
            for (int k = 0; k < 3; ++k)
                nodes_[index].bounds.merge(vertices_[indices_[tri * 3 + k]]);
            centres.merge(centroid(tri));
        }
        if (count <= 8) {
            nodes_[index].begin = begin;
            nodes_[index].count = count;
            return index;
        }
        auto size = centres.high - centres.low;
        int axis = size.x > size.y ? (size.x > size.z ? 0 : 2) : (size.y > size.z ? 1 : 2);
        uint32_t middle = begin + count / 2;
        std::nth_element(triangles_.begin() + begin, triangles_.begin() + middle, triangles_.begin() + begin + count,
                         [&](auto a, auto b) { return centroid(a)[axis] < centroid(b)[axis]; });
        auto left = buildNode(begin, middle - begin), right = buildNode(middle, begin + count - middle);
        nodes_[index].left = left;
        nodes_[index].right = right;
        return index;
    }
    void intersectNode(uint32_t index, glm::vec3 origin, glm::vec3 direction, float minT, float &best, uint32_t* triangle) const {
        const auto &node = nodes_[index];
        float entry;
        if (!node.bounds.hit(origin, direction, minT, best, entry))
            return;
        if (!node.count) {
            float left = best, right = best;
            nodes_[node.left].bounds.hit(origin, direction, minT, best, left);
            nodes_[node.right].bounds.hit(origin, direction, minT, best, right);
            bool first = left <= right;
            intersectNode(first ? node.left : node.right, origin, direction, minT, best, triangle);
            intersectNode(first ? node.right : node.left, origin, direction, minT, best, triangle);
            return;
        }
        for (uint32_t i = node.begin; i < node.begin + node.count; ++i) {
            auto tri = triangles_[i] * 3;
            auto a = vertices_[indices_[tri]], e1 = vertices_[indices_[tri + 1]] - a,
                 e2 = vertices_[indices_[tri + 2]] - a, p = glm::cross(direction, e2);
            float det = glm::dot(e1, p);
            if (std::abs(det) < 1e-9f)
                continue;
            auto from = origin - a;
            float u = glm::dot(from, p) / det;
            if (u < 0 || u > 1)
                continue;
            auto q = glm::cross(from, e1);
            float v = glm::dot(direction, q) / det;
            if (v < 0 || u + v > 1)
                continue;
            float t = glm::dot(e2, q) / det;
            if (t >= minT && t < best) {
                best = t;
                if (triangle) *triangle = triangles_[i];
            }
        }
    }

  public:
    void build(std::vector<glm::vec3> vertices, const std::vector<uint32_t> &indices) {
        if (indices.size() % 3 ||
            std::any_of(indices.begin(), indices.end(), [&](auto i) { return i >= vertices.size(); }))
            throw std::invalid_argument("Invalid triangle indices");
        vertices_ = std::move(vertices);
        indices_ = indices;
        triangles_.resize(indices.size() / 3);
        std::iota(triangles_.begin(), triangles_.end(), 0u);
        nodes_.clear();
        if (!triangles_.empty())
            buildNode(0, uint32_t(triangles_.size()));
    }
    bool intersect(glm::vec3 origin, glm::vec3 direction, float minT, float maxT, float &hit, uint32_t* triangle = nullptr) const {
        if (nodes_.empty())
            return false;
        float best = maxT;
        intersectNode(0, origin, direction, minT, best, triangle);
        if (best >= maxT)
            return false;
        hit = best;
        return true;
    }
};
} // namespace yonder
