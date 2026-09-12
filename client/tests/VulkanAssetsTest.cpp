#include "render/RenderTypes.h"
#include <filesystem>
#include <iostream>
#include <stdexcept>
using namespace yonder::graphics;
void require(bool value, const char *text) {
    if (!value)
        throw std::runtime_error(text);
}
int main(int argc, char **argv) {
    try {
        require(argc == 2, "asset directory required");
        size_t count = 0, animated = 0;
        for (const auto &entry : std::filesystem::directory_iterator(argv[1]))
            if (entry.path().extension() == ".yms") {
                auto mesh = readYms(entry.path().string());
                require(!mesh->vertices.empty() && !mesh->indices.empty(), "empty asset");
                for (const auto &v : mesh->vertices)
                    require(std::isfinite(v.position.x) && std::isfinite(v.position.y) && std::isfinite(v.position.z),
                            "nonfinite vertex");
                for (auto index : mesh->indices)
                    require(index < mesh->vertices.size(), "invalid index");
                if (!mesh->bones.empty()) {
                    ++animated;
                    auto bind = animate(*mesh, "no_clip", 0);
                    for (const auto &m : bind)
                        for (int c = 0; c < 4; ++c)
                            for (int r = 0; r < 4; ++r)
                                require(std::abs(m[c][r] - (c == r ? 1.f : 0.f)) < .003f,
                                        "bind pose does not produce identity skinning");
                    for (const auto &clip : mesh->animations) {
                        auto matrices = animate(*mesh, clip.name, clip.duration * .37f);
                        for (const auto &m : matrices)
                            require(std::isfinite(m[3][0]), "invalid animation matrix");
                    }
                }
                ++count;
            }
        require(count > 80 && animated > 1, "asset coverage missing");
        auto card = readTexture(std::string(argv[1]) + "/pine-card.png");
        cutoutMipmaps(*card);
        auto coverage = [](const auto &pixels) {
            size_t count = 0;
            for (size_t i = 3; i < pixels.size(); i += 4)
                count += pixels[i] >= 90;
            return double(count) / (pixels.size() / 4);
        };
        double baseCoverage = coverage(card->rgba);
        require(card->mipmaps.size() >= 8 && baseCoverage > .02, "tree billboard lacks cutout mipmaps");
        for (const auto &mip : card->mipmaps)
            if (mip.size() >= 16 * 16 * 4)
                require(std::abs(coverage(mip) - baseCoverage) < .04, "tree canopy disappears in distant mipmaps");
        auto tree = readYms(std::string(argv[1]) + "/pine_lod0.yms");
        Mesh reference = *tree;
        reference.picking.reset();
        for (int i = 0; i < 120; ++i) {
            float angle = i * .618f;
            Ray ray;
            ray.origin = {std::sin(angle) * 15, 1 + (i % 20) * .6f, std::cos(angle) * 15};
            ray.direction = glm::normalize(glm::vec3(0, ray.origin.y, 0) - glm::vec3(ray.origin));
            float accelerated = 0, linear = 0;
            bool a = intersect(*tree, ray, 0, 40, accelerated), b = intersect(reference, ray, 0, 40, linear);
            require(a == b && (!a || std::abs(accelerated - linear) < .0002f),
                    "BVH differs from triangle picking reference");
        }
        Camera c;
        c.position = {8294817.32, 10, 4192817.91};
        auto ray = c.ray(.5, .5);
        require(glm::length(ray.direction - glm::vec3(0, 0, -1)) < .0001f, "camera ray direction");
        require(sphereVisible(c.viewProjection(), {0, 0, -10}, 1) && !sphereVisible(c.viewProjection(), {0, 0, 10}, 1),
                "frustum classification");
        std::cout << "Loaded " << count << " YMS assets, " << animated
                  << " skeletons; skinning, bounds and camera checks passed\n";
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
