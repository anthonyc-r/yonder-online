#pragma once

#include <Ogre.h>
#include <algorithm>
#include <numeric>
#include <stdexcept>
#include <vector>

namespace yonder {

// Built once in mesh space and shared by every copy of a static model.
class TriangleBvh {
public:
    void build(std::vector<Ogre::Vector3> vertices, const std::vector<uint32_t>& indices) {
        if (indices.size() % 3 != 0 ||
            std::any_of(indices.begin(), indices.end(), [&](uint32_t i) { return i >= vertices.size(); }))
            throw std::invalid_argument("Invalid triangle indices");
        vertices_ = std::move(vertices);
        indices_ = indices;
        triangles_.resize(indices_.size() / 3);
        std::iota(triangles_.begin(), triangles_.end(), 0u);
        nodes_.clear();
        if (!triangles_.empty()) buildNode(0, uint32_t(triangles_.size()));
    }

    bool intersect(const Ogre::Ray& ray, float minT, float maxT, float& hitT) const {
        if (nodes_.empty()) return false;
        float best = maxT;
        intersectNode(0, ray, minT, best);
        if (best >= maxT) return false;
        hitT = best;
        return true;
    }

private:
    struct Node {
        Ogre::AxisAlignedBox bounds;
        uint32_t begin = 0, count = 0, left = 0, right = 0;
    };
    std::vector<Ogre::Vector3> vertices_;
    std::vector<uint32_t> indices_, triangles_;
    std::vector<Node> nodes_;

    Ogre::Vector3 centroid(uint32_t tri) const {
        return (vertices_[indices_[tri * 3]] + vertices_[indices_[tri * 3 + 1]] +
                vertices_[indices_[tri * 3 + 2]]) / 3.f;
    }

    uint32_t buildNode(uint32_t begin, uint32_t count) {
        const uint32_t index = uint32_t(nodes_.size());
        nodes_.emplace_back();
        Ogre::AxisAlignedBox bounds, centres;
        for (uint32_t i = begin; i < begin + count; ++i) {
            const auto tri = triangles_[i];
            for (unsigned k = 0; k < 3; ++k) bounds.merge(vertices_[indices_[tri * 3 + k]]);
            centres.merge(centroid(tri));
        }
        nodes_[index].bounds = bounds;
        if (count <= 8) {
            nodes_[index].begin = begin;
            nodes_[index].count = count;
            return index;
        }
        const auto size = centres.getSize();
        const unsigned axis = size.x > size.y ? (size.x > size.z ? 0 : 2) : (size.y > size.z ? 1 : 2);
        const uint32_t middle = begin + count / 2;
        std::nth_element(triangles_.begin() + begin, triangles_.begin() + middle,
                         triangles_.begin() + begin + count, [&](uint32_t a, uint32_t b) {
            return centroid(a)[axis] < centroid(b)[axis];
        });
        // Recursive appends may reallocate nodes_; keep indices, not references.
        const auto left = buildNode(begin, middle - begin);
        const auto right = buildNode(middle, begin + count - middle);
        nodes_[index].left = left;
        nodes_[index].right = right;
        return index;
    }

    void intersectNode(uint32_t index, const Ogre::Ray& ray, float minT, float& best) const {
        const auto& node = nodes_[index];
        const auto boxHit = ray.intersects(node.bounds);
        if (!boxHit.first || boxHit.second >= best) return;
        if (!node.count) {
            const auto leftHit = ray.intersects(nodes_[node.left].bounds);
            const auto rightHit = ray.intersects(nodes_[node.right].bounds);
            const bool leftFirst = !rightHit.first || (leftHit.first && leftHit.second <= rightHit.second);
            intersectNode(leftFirst ? node.left : node.right, ray, minT, best);
            intersectNode(leftFirst ? node.right : node.left, ray, minT, best);
            return;
        }
        for (uint32_t i = node.begin; i < node.begin + node.count; ++i) {
            const auto tri = triangles_[i] * 3;
            const auto& a = vertices_[indices_[tri]];
            const auto e1 = vertices_[indices_[tri + 1]] - a;
            const auto e2 = vertices_[indices_[tri + 2]] - a;
            const auto p = ray.getDirection().crossProduct(e2);
            const float det = e1.dotProduct(p);
            if (std::abs(det) < 1e-8f) continue;
            const auto fromA = ray.getOrigin() - a;
            const float u = fromA.dotProduct(p) / det;
            if (u < 0.f || u > 1.f) continue;
            const auto q = fromA.crossProduct(e1);
            const float v = ray.getDirection().dotProduct(q) / det;
            if (v < 0.f || u + v > 1.f) continue;
            const float t = e2.dotProduct(q) / det;
            if (t > minT && t < best) best = t;
        }
    }
};

} // namespace yonder
