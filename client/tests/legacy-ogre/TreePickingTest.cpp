#include "TriangleBvh.h"
#include <chrono>
#include <fstream>
#include <iostream>
#include <random>
#include <stdexcept>

using Clock = std::chrono::steady_clock;

int main(int argc, char** argv) {
    if (argc != 2) throw std::runtime_error("Pass pine_lod0.yms as the only argument");
    std::ifstream file(argv[1], std::ios::binary);
    uint32_t header[7]{};
    file.read(reinterpret_cast<char*>(header), sizeof(header));
    if (!file || header[0] != 0x31534d59) throw std::runtime_error("Invalid YMS fixture");
    std::vector<Ogre::Vector3> vertices(header[2]);
    for (auto& v : vertices) {
        float packed[13]; // YMS includes joints and weights even for static vertices.
        file.read(reinterpret_cast<char*>(packed), sizeof(packed));
        v = {packed[0], packed[1], packed[2]};
    }
    std::vector<uint32_t> indices(header[3]);
    file.read(reinterpret_cast<char*>(indices.data()), indices.size() * sizeof(uint32_t));
    if (!file) throw std::runtime_error("Truncated YMS fixture");
    yonder::TriangleBvh bvh;
    bvh.build(vertices, indices);
    std::mt19937 random(109);
    std::uniform_real_distribution<float> d(-1.f, 1.f);
    std::vector<Ogre::Ray> rays;
    for (int i = 0; i < 2000; ++i) {
        // Includes misses, rays starting inside the bounds, and non-unit directions.
        Ogre::Vector3 origin(d(random) * 12, 8 + d(random) * 12, d(random) * 12);
        Ogre::Vector3 target(d(random) * 4, 8 + d(random) * 10, d(random) * 4);
        auto direction = (target - origin).normalisedCopy() * (0.5f + float(i % 7));
        rays.emplace_back(origin, direction);
    }
    rays.emplace_back(Ogre::Vector3(0, 40, 0), Ogre::Vector3(0, -1, 0));
    rays.emplace_back(Ogre::Vector3(40, 4, 0), Ogre::Vector3(-1, 0, 0));
    std::vector<float> expected;
    const auto start = Clock::now();
    for (const auto& ray : rays) {
        float best = 100.f;
        for (size_t i = 0; i < indices.size(); i += 3) {
            const auto hit = Ogre::Math::intersects(ray, vertices[indices[i]],
                vertices[indices[i + 1]], vertices[indices[i + 2]], true, true);
            if (hit.first && hit.second > 0.02f && hit.second < best) best = hit.second;
        }
        expected.push_back(best);
    }
    const auto middle = Clock::now();
    size_t hits = 0;
    for (size_t i = 0; i < rays.size(); ++i) {
        float hit = 100.f;
        const bool found = bvh.intersect(rays[i], 0.02f, 100.f, hit);
        if (found != (expected[i] < 100.f) || std::abs(hit - expected[i]) > 0.002f)
            throw std::runtime_error("BVH disagrees with brute-force picking at ray " + std::to_string(i));
        if (found) {
            ++hits;
            float clipped = 0;
            if (bvh.intersect(rays[i], 0.02f, hit * 0.99f, clipped))
                throw std::runtime_error("BVH ignored closest-hit cutoff");
        }
    }
    const auto end = Clock::now();
    bvh.build({}, {});
    float unused = 0;
    if (bvh.intersect(rays[0], 0, 100, unused)) throw std::runtime_error("Stale BVH after clear");
    std::cout << rays.size() << " rays, " << hits << " hits: brute force "
              << std::chrono::duration<double, std::milli>(middle - start).count()
              << " ms, BVH (including cutoff checks) "
              << std::chrono::duration<double, std::milli>(end - middle).count() << " ms\n";
}
