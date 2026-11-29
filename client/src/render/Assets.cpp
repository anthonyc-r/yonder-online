#include "RenderTypes.h"
#define STB_IMAGE_IMPLEMENTATION
#include <stb_image.h>
#include <fstream>
#include <cstring>
#include <functional>
#include <stdexcept>
#include <algorithm>
#include <array>
#include <set>
namespace yonder::graphics {
namespace {
struct Reader {
    std::vector<uint8_t> data;
    size_t offset = 0;
    explicit Reader(const std::string &path) {
        std::ifstream in(path, std::ios::binary | std::ios::ate);
        if (!in)
            throw std::runtime_error("Cannot open asset: " + path);
        auto size = in.tellg();
        if (size < 0 || size > 256 * 1024 * 1024)
            throw std::runtime_error("Invalid asset size: " + path);
        data.resize(size_t(size));
        in.seekg(0);
        in.read(reinterpret_cast<char *>(data.data()), size);
        if (!in)
            throw std::runtime_error("Cannot read asset: " + path);
    }
    void bytes(void *out, size_t n) {
        if (n > data.size() - offset)
            throw std::runtime_error("Truncated YMS asset");
        std::memcpy(out, data.data() + offset, n);
        offset += n;
    }
    template <class T> T read() {
        T v;
        bytes(&v, sizeof(v));
        return v;
    }
    float scalar() {
        float f = read<float>();
        if (!std::isfinite(f))
            throw std::runtime_error("Nonfinite YMS value");
        return f;
    }
    glm::vec3 vector() {
        float x = scalar(), y = scalar(), z = scalar();
        return {x, y, z};
    }
    glm::quat quaternion() {
        float x = scalar(), y = scalar(), z = scalar(), w = scalar();
        glm::quat q{w, x, y, z};
        if (glm::length(q) < 1e-6f)
            throw std::runtime_error("Invalid YMS quaternion");
        return glm::normalize(q);
    }
    std::string name() {
        char s[33]{};
        bytes(s, 32);
        return s;
    }
};
glm::mat4 transform(glm::vec3 p, glm::quat q, glm::vec3 s) {
    return glm::translate(glm::mat4(1), p) * glm::mat4_cast(q) * glm::scale(glm::mat4(1), s);
}
} // namespace
std::shared_ptr<Texture> decodeTexture(const std::vector<uint8_t> &bytes, bool srgb) {
    if (bytes.empty() || bytes.size() > 256 * 1024 * 1024)
        throw std::runtime_error("Invalid texture bytes");
    int w, h, n;
    if (!stbi_info_from_memory(bytes.data(), int(bytes.size()), &w, &h, &n) || w < 1 || h < 1 || w > 8192 || h > 8192)
        throw std::runtime_error("Invalid texture dimensions");
    auto pixels = stbi_load_from_memory(bytes.data(), int(bytes.size()), &w, &h, &n, 4);
    if (!pixels)
        throw std::runtime_error("Cannot decode texture");
    auto texture = std::make_shared<Texture>();
    texture->width = w;
    texture->height = h;
    texture->srgb = srgb;
    texture->rgba.assign(pixels, pixels + size_t(w) * h * 4);
    stbi_image_free(pixels);
    return texture;
}
std::shared_ptr<Texture> readTexture(const std::string &path, bool srgb) {
    Reader r(path);
    return decodeTexture(r.data, srgb);
}
void cutoutMipmaps(Texture &texture, float cutoff) {
    if (texture.layers != 1 || texture.width < 1 || texture.height < 1 || cutoff <= 0 || cutoff >= 1 ||
        texture.rgba.size() != size_t(texture.width) * texture.height * 4)
        throw std::runtime_error("Invalid cutout texture");
    auto coverage = [&](const auto &pixels, float scale) {
        size_t covered = 0;
        for (size_t i = 3; i < pixels.size(); i += 4)
            covered += std::min(255.f, std::round(pixels[i] * scale)) >= cutoff * 255;
        return double(covered) / (pixels.size() / 4);
    };
    const double target = coverage(texture.rgba, 1);
    texture.mipmaps.clear();
    int width = texture.width, height = texture.height;
    while (width > 1 || height > 1) {
        const auto &source = texture.mipmaps.empty() ? texture.rgba : texture.mipmaps.back();
        int w = std::max(1, width / 2), h = std::max(1, height / 2);
        std::vector<uint8_t> pixels(size_t(w) * h * 4);
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                float alpha = 0;
                glm::vec3 color{0};
                for (int dy = 0; dy < 2; ++dy)
                    for (int dx = 0; dx < 2; ++dx) {
                        size_t at =
                            size_t(std::min(height - 1, y * 2 + dy) * width + std::min(width - 1, x * 2 + dx)) * 4;
                        float a = source[at + 3] / 255.f;
                        glm::vec3 rgb{source[at] / 255.f, source[at + 1] / 255.f, source[at + 2] / 255.f};
                        if (texture.srgb)
                            rgb = glm::pow(rgb, glm::vec3(2.2f));
                        color += rgb * a;
                        alpha += a;
                    }
                if (alpha > 0)
                    color /= alpha;
                if (texture.srgb)
                    color = glm::pow(color, glm::vec3(1 / 2.2f));
                size_t at = size_t(y * w + x) * 4;
                for (int c = 0; c < 3; ++c)
                    pixels[at + c] = uint8_t(std::clamp(std::round(color[c] * 255), 0.f, 255.f));
                pixels[at + 3] = uint8_t(std::round(alpha * 255 / 4));
            }
        float low = 0, high = 16, scale = 1;
        double error = std::abs(coverage(pixels, scale) - target);
        for (int step = 0; step < 20; ++step) {
            float mid = (low + high) * .5f;
            double value = coverage(pixels, mid);
            if (std::abs(value - target) < error) {
                scale = mid;
                error = std::abs(value - target);
            }
            if (value < target)
                low = mid;
            else
                high = mid;
        }
        for (size_t i = 3; i < pixels.size(); i += 4)
            pixels[i] = uint8_t(std::min(255.f, std::round(pixels[i] * scale)));
        texture.mipmaps.push_back(std::move(pixels));
        width = w;
        height = h;
    }
}
std::shared_ptr<Mesh> readYms(const std::string &path) {
    Reader r(path);
    char magic[4];
    r.bytes(magic, 4);
    if (std::memcmp(magic, "YMS1", 4))
        throw std::runtime_error("Invalid YMS magic");
    r.read<uint32_t>();
    const auto nv = r.read<uint32_t>(), ni = r.read<uint32_t>(), nb = r.read<uint32_t>(), na = r.read<uint32_t>(),
               nt = r.read<uint32_t>();
    if (!nv || !ni || nv > 2000000 || ni > 6000000 || ni % 3 || nb > 256 || na > 256 || nt > 128 * 1024 * 1024)
        throw std::runtime_error("YMS counts exceed asset limits");
    auto mesh = std::make_shared<Mesh>();
    mesh->vertices.resize(nv);
    mesh->indices.resize(ni);
    mesh->bones.resize(nb);
    for (auto &v : mesh->vertices) {
        v.position = r.vector();
        v.normal = r.vector();
        v.uv.x = r.scalar();
        v.uv.y = r.scalar();
        for (int j = 0; j < 4; ++j)
            v.joints[j] = r.read<uint8_t>();
        v.weights = {r.scalar(), r.scalar(), r.scalar(), r.scalar()};
        if (!nb)
            v.weights = glm::vec4(0);
        for (int j = 0; j < 4; ++j)
            if (v.weights[j] < 0 || (v.weights[j] > 0 && v.joints[j] >= nb))
                throw std::runtime_error("Invalid YMS skin weights");
        for (int j = 0; j < 4; ++j)
            if (v.weights[j] == 0)
                v.joints[j] = 0;
    }
    for (auto &index : mesh->indices) {
        index = r.read<uint32_t>();
        if (index >= nv)
            throw std::runtime_error("Invalid YMS index");
    }
    for (auto &b : mesh->bones) {
        r.name();
        b.parent = r.read<int16_t>();
        r.read<uint16_t>();
        b.position = r.vector();
        b.rotation = r.quaternion();
        b.scale = r.vector();
        if (b.parent < -1 || b.parent >= int(nb))
            throw std::runtime_error("Invalid YMS parent");
    }
    std::vector<glm::mat4> bind(nb);
    std::vector<uint8_t> seen(nb, 0);
    std::function<void(size_t)> visit = [&](size_t i) {
        if (seen[i] == 2)
            return;
        if (seen[i] == 1)
            throw std::runtime_error("Cyclic YMS skeleton");
        seen[i] = 1;
        auto &b = mesh->bones[i];
        auto local = transform(b.position, b.rotation, b.scale);
        if (b.parent >= 0) {
            visit(b.parent);
            bind[i] = bind[b.parent] * local;
        } else
            bind[i] = local;
        if (std::abs(glm::determinant(bind[i])) < 1e-10f)
            throw std::runtime_error("Singular YMS bone");
        b.inverseBind = glm::inverse(bind[i]);
        seen[i] = 2;
    };
    for (size_t i = 0; i < nb; ++i)
        visit(i);
    for (uint32_t i = 0; i < na; ++i) {
        Animation a;
        a.name = r.name();
        a.duration = r.scalar();
        auto tracks = r.read<uint32_t>();
        if (tracks > nb || a.duration <= 0)
            throw std::runtime_error("Invalid YMS animation");
        for (uint32_t j = 0; j < tracks; ++j) {
            Track t;
            t.bone = r.read<uint16_t>();
            r.read<uint16_t>();
            auto keys = r.read<uint32_t>();
            if (t.bone >= nb || !keys || keys > 100000)
                throw std::runtime_error("Invalid YMS animation track");
            float previous = -1;
            for (uint32_t k = 0; k < keys; ++k) {
                Keyframe f;
                f.time = r.scalar();
                f.position = r.vector();
                f.rotation = r.quaternion();
                f.scale = r.vector();
                if (f.time < previous || f.time < 0)
                    throw std::runtime_error("Unordered YMS keys");
                previous = f.time;
                t.keys.push_back(f);
            }
            a.tracks.push_back(std::move(t));
        }
        mesh->animations.push_back(std::move(a));
    }
    if (nt) {
        std::vector<uint8_t> bytes(nt);
        r.bytes(bytes.data(), nt);
        mesh->material.albedo = decodeTexture(bytes);
    }
    mesh->bounds();
    if(!mesh->bones.empty()) {
        const float ceiling=mesh->minimum.y+(mesh->maximum.y-mesh->minimum.y)*.25f;
        std::set<std::array<float,11>> unique;
        for(uint32_t i=0;i<mesh->vertices.size();++i) {
            const auto& v=mesh->vertices[i];
            if(v.position.y>ceiling)continue;
            const std::array<float,11> key={v.position.x,v.position.y,v.position.z,
                float(v.joints.x),float(v.joints.y),float(v.joints.z),float(v.joints.w),
                v.weights.x,v.weights.y,v.weights.z,v.weights.w};
            if(unique.insert(key).second)mesh->groundSupport.push_back(i);
        }
    }
    return mesh;
}

float liftPenetratingPose(const Mesh& mesh,std::vector<glm::mat4>& skin) {
    if(skin.size()!=mesh.bones.size() || mesh.groundSupport.empty())return 0;
    float lowest=0;
    for(const auto index:mesh.groundSupport) {
        const auto& v=mesh.vertices[index];
        float height=0;
        for(int influence=0;influence<4;++influence)if(v.weights[influence]>0) {
            const auto& m=skin[v.joints[influence]];
            height+=(m[0][1]*v.position.x+m[1][1]*v.position.y+m[2][1]*v.position.z+m[3][1])*v.weights[influence];
        }
        lowest=std::min(lowest,height);
    }
    const float lift=std::min(maximumBlendContactLift,-lowest);
    if(lift>0)for(auto& matrix:skin)matrix[3][1]+=lift;
    return lift;
}
std::vector<JointPose> sampleAnimationPose(const Mesh &mesh, const std::string &clip, float seconds, bool loop) {
    if (mesh.bones.empty()) return {};
    if(!std::isfinite(seconds)) seconds=0;
    const Animation *animation = nullptr;
    for (const auto &a : mesh.animations)
        if (a.name == clip) {
            animation = &a;
            break;
        }
    if (!animation && (clip == "walk" || clip == "run" || clip == "swim"))
        for (const auto &a : mesh.animations)
            if (a.name == "move") {
                animation = &a;
                break;
            }
    if (!animation && (clip == "idle" || clip == "swim_idle" || clip == "attack" || clip == "die" || clip == "craft")) {
        // Imported animals can have only a movement clip. Its armature scale
        // is part of the authored pose; their bind mesh is a different size.
        // Rest on the first visible pose instead of reverting to that bind
        // mesh whenever motion expires. Explicit idle/action clips still win.
        for (const auto &a : mesh.animations)
            if (a.name == "idle") { animation = &a; break; }
        if (!animation)
            for (const auto &a : mesh.animations)
                if (a.name == "move") { animation = &a; break; }
        seconds = 0;
    }
    std::vector<JointPose> joints;
    joints.reserve(mesh.bones.size());
    for (const auto &b : mesh.bones)
        joints.push_back({b.position,b.rotation,b.scale});
    if (animation) {
        float time = loop ? std::fmod(std::max(0.f, seconds), animation->duration)
                          : std::clamp(seconds, 0.f, animation->duration);
        for (const auto &t : animation->tracks) {
            auto upper = std::upper_bound(t.keys.begin(), t.keys.end(), time,
                                          [](float s, const Keyframe &k) { return s < k.time; });
            const auto &b = upper == t.keys.end() ? t.keys.back() : *upper;
            const auto &a = upper == t.keys.begin() ? t.keys.front() : *(upper - 1);
            float f = b.time > a.time ? std::clamp((time - a.time) / (b.time - a.time), 0.f, 1.f) : 0;
            const auto &bind = mesh.bones[t.bone];
            joints[t.bone] = {bind.position + glm::mix(a.position, b.position, f),
                                      bind.rotation * glm::slerp(a.rotation, b.rotation, f),
                                      bind.scale * glm::mix(a.scale, b.scale, f)};
        }
    }
    return joints;
}
std::vector<glm::mat4> animate(const Mesh &mesh, const std::string &clip, float seconds, bool loop,
                             const std::vector<JointPose>* target, float blend) {
    if (mesh.bones.empty()) return {};
    blend=std::clamp(blend,0.f,1.f);
    const bool completeTarget=target && target->size()==mesh.bones.size() && blend==1.f;
    // A settled target replaces every joint; avoid sampling an unused clip.
    const auto joints=completeTarget?*target:sampleAnimationPose(mesh,clip,seconds,loop);
    std::vector<glm::mat4> local, global(mesh.bones.size()), skin(mesh.bones.size());
    local.reserve(mesh.bones.size());
    for(size_t i=0;i<joints.size();++i) {
        auto p=joints[i];
        if(!completeTarget && target && target->size()==joints.size() && blend>0) {
            p.position=glm::mix(p.position,(*target)[i].position,blend);
            p.rotation=glm::slerp(p.rotation,(*target)[i].rotation,blend);
            p.scale=glm::mix(p.scale,(*target)[i].scale,blend);
        }
        local.push_back(transform(p.position,p.rotation,p.scale));
    }
    std::vector<bool> visited(mesh.bones.size(), false);
    std::function<void(size_t)> visit = [&](size_t i) {
        if (visited[i])
            return;
        int parent = mesh.bones[i].parent;
        if (parent >= 0) {
            visit(parent);
            global[i] = global[parent] * local[i];
        } else
            global[i] = local[i];
        skin[i] = global[i] * mesh.bones[i].inverseBind;
        visited[i] = true;
    };
    for (size_t i = 0; i < mesh.bones.size(); ++i)
        visit(i);
    return skin;
}
} // namespace yonder::graphics
