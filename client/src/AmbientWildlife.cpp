#include "AmbientWildlife.h"
#include "CrawlingWildlife.h"
#include <algorithm>
#include <cmath>

namespace yonder::wildlife {
namespace {
constexpr double tau = 6.2831853071795864769;
// All periods divide 240 seconds, so reducing the clock first preserves every
// phase across midnight and long-running sessions.
double phase(double time, double period, double offset) {
    return std::fmod(time, 240.0) * (tau / period) + offset;
}
void triangle(graphics::Mesh &mesh, glm::vec3 a, glm::vec3 b, glm::vec3 c, glm::vec4 color, float wing = 0) {
    auto normal = glm::normalize(glm::cross(b - a, c - a));
    const auto first = uint32_t(mesh.vertices.size());
    for (auto p : {a, b, c}) {
        graphics::Vertex v;
        v.position = p; v.normal = normal; v.color = color; v.uv.x = wing;
        mesh.vertices.push_back(v);
    }
    mesh.indices.insert(mesh.indices.end(), {first, first + 1, first + 2});
    // Wings and tails have a lit underside, without relying on material culling.
    for (auto p : {a, c, b}) {
        graphics::Vertex v;
        v.position = p; v.normal = -normal; v.color = color; v.uv.x = wing;
        mesh.vertices.push_back(v);
    }
    mesh.indices.insert(mesh.indices.end(), {first + 3, first + 4, first + 5});
}
}
uint32_t seed(int x, int y, uint32_t salt) {
    uint32_t h = uint32_t(x) * 73856093u ^ uint32_t(y) * 19349663u ^ salt;
    h = (h ^ (h >> 16)) * 0x7feb352du;
    h = (h ^ (h >> 15)) * 0x846ca68bu;
    return h ^ (h >> 16);
}
uint64_t groupKey(int x, int y, bool bird) {
    // World dimensions are u16 tiles; insect cell indices need only 15 bits.
    return (uint64_t(bird) << 32) | (uint64_t(uint16_t(x)) << 16) | uint16_t(y);
}
Group generate(int x, int y, bool bird, const Habitat &habitat) {
    Group g;
    g.x = x; g.y = y; g.bird = bird;
    g.seed = seed(x, y, bird ? 0x7193a251u : 0x249ac59bu);
    const double side = (bird ? birdCellTiles : insectCellTiles) * 4;
    g.anchor = {(x + .5) * side, habitat.height, -(y + .5) * side};
    if (!habitat.suitable || (!habitat.garden && g.seed % 3 != 0)) return g;
    if (bird) {
        g.species = habitat.water ? Species::Gull : Species::InlandBird;
        g.count = 1 + (g.seed >> 8) % 2;
        g.anchor.y += 8 + (g.seed >> 16) % 4;
    } else {
        if (!habitat.grass && !habitat.wet) return g;
        g.species = habitat.wet ? Species::Midge : Species::Butterfly;
        g.count = habitat.wet ? 8 : 2;
        g.anchor.y += habitat.wet ? 1.5 : 1.1;
    }
    return g;
}
Pose sample(const Group &g, unsigned member, double time) {
    Pose p;
    p.key = (groupKey(g.x, g.y, g.bird) << 5) | (uint64_t(g.species) << 3) | member;
    const uint32_t s = seed(g.x, g.y, g.seed ^ uint32_t(g.species) * 0x9e3779b9u ^ member * 0x85ebca6bu);
    const double offset = double(s & 65535) / 65536 * tau;
    const double period = g.bird ? 24 : g.species == Species::Butterfly ? 8 : 4;
    const double a = phase(time, period, offset);
    const double radius = g.bird ? 7 + double((s >> 16) % 400) / 100 :
                          g.species == Species::Butterfly ? 1.4 : .35 + double((s >> 16) % 100) / 100;
    const double height = g.bird ? .65 : .2;
    p.position = g.anchor + glm::dvec3(std::cos(a) * radius, std::sin(a * 2) * height, std::sin(a) * radius * .65);
    const double dx = -std::sin(a), dz = std::cos(a) * .65;
    const float yaw = float(std::atan2(-dx, -dz)); // meshes face local -Z
    const float bank = g.bird ? .15f + float(std::sin(a)) * .08f : float(std::sin(a * 2)) * .15f;
    p.rotation = glm::angleAxis(yaw, glm::vec3(0, 1, 0)) * glm::angleAxis(bank, glm::vec3(0, 0, 1));
    const double flap = phase(time, g.bird ? .5 : g.species == Species::Butterfly ? .25 : .125, offset);
    const double activity = g.bird ? glm::smoothstep(-.3, .3, std::sin(phase(time, 8, offset))) : 1;
    p.wingAngle = float(.08 + std::sin(flap) * (g.bird ? .65 : 1.05) * activity);
    return p;
}
double worldSeconds(uint32_t day, uint32_t tod, uint32_t length, double age) {
    return (double(day) * (length ? length : 21600000u) + tod) / 1000.0 + age;
}
std::shared_ptr<graphics::Mesh> mesh(Species species) {
    if (species >= Species::Beetle) return crawlerMesh(species);
    auto out = std::make_shared<graphics::Mesh>();
    const bool bird = species == Species::InlandBird || species == Species::Gull;
    const bool gull = species == Species::Gull;
    const float span = bird ? (gull ? .62f : .34f) : species == Species::Butterfly ? .065f : .018f;
    const float body = bird ? (gull ? .25f : .15f) : species == Species::Butterfly ? .033f : .015f;
    const float width = body * .2f;
    const glm::vec4 tone = gull ? glm::vec4(.86, .88, .87, 1) : bird ? glm::vec4(.22, .17, .12, 1) :
                           species == Species::Butterfly ? glm::vec4(.95, .52, .08, 1) : glm::vec4(.28, .25, .18, 1);
    // Faceted body with a distinct head/beak and tapered tail, in the game's
    // existing procedural art style. Vertex UV.x marks only hinged wing faces.
    glm::vec3 nose{0, 0, -body}, tail{0, 0, body}, top{0, width, 0}, bottom{0, -width, 0};
    glm::vec3 left{-width, 0, 0}, right{width, 0, 0};
    for (auto end : {nose, tail}) {
        triangle(*out, end, left, top, tone);
        triangle(*out, end, top, right, tone);
        triangle(*out, end, right, bottom, tone);
        triangle(*out, end, bottom, left, tone);
    }
    for (float sign : {-1.f, 1.f}) {
        if (bird) {
            triangle(*out, {0, 0, -body * .35f}, {sign * span * .55f, 0, -body * .3f},
                     {sign * span * .75f, 0, body * .65f}, tone, sign);
            triangle(*out, {0, 0, -body * .35f}, {sign * span * .75f, 0, body * .65f}, {0, 0, body * .5f}, tone, sign);
            triangle(*out, {sign * span * .55f, 0, -body * .3f}, {sign * span, 0, body * .35f},
                     {sign * span * .75f, 0, body * .65f}, gull ? glm::vec4(.14, .16, .18, 1) : tone * glm::vec4(.7,.7,.7,1), sign);
        } else {
            triangle(*out, {0, 0, 0}, {sign * span * .7f, 0, -body * 1.2f}, {sign * span, 0, 0}, tone, sign);
            triangle(*out, {0, 0, 0}, {sign * span, 0, 0}, {sign * span * .65f, 0, body}, tone, sign);
            if (species == Species::Butterfly)
                triangle(*out, {sign * span * .55f, .001f, -body * .65f}, {sign * span * .85f, .001f, 0},
                         {sign * span * .6f, .001f, body * .4f}, { .14f, .1f, .07f, 1}, sign);
        }
    }
    if (bird) {
        triangle(*out, {0, 0, body * .5f}, {-width * 1.6f, 0, body * 1.5f}, {width * 1.6f, 0, body * 1.5f}, tone);
        triangle(*out, {-width * .5f, 0, -body * .8f}, {0, 0, -body * 1.3f}, {width * .5f, 0, -body * .8f},
                 gull ? glm::vec4(.8, .6, .17, 1) : glm::vec4(.12, .1, .08, 1));
    }
    if (!bird) for (auto& v : out->vertices) v.position *= .75f;
    // Conservative for the entire wing stroke, not just the rest mesh.
    out->minimum = {-span, -span, -body * 1.5f};
    out->maximum = {span, span, body * 1.5f};
    if (!bird) {out->minimum *= .75f;out->maximum *= .75f;}
    return out;
}
} // namespace yonder::wildlife
