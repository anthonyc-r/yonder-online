#include "WorldView.h"
#include <chrono>
#include <cmath>
#include <iostream>
#include <stdexcept>
#include <thread>

using namespace yonder;
namespace {
void require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}
bool close(float a, float b) { return std::abs(a - b) < .0001f; }
ChunkData flatChunk(int height = 20, Material material = Material::Grass) {
    ChunkData chunk;
    chunk.tileW = chunk.tileH = 32;
    chunk.corners.assign(33 * 33, {height, material});
    return chunk;
}
GroundItem fire(EntityId id, float seconds, int x = 11, bool underground = false) {
    GroundItem item;
    item.id = id; item.type = ItemType(136); item.tileX = uint16_t(x); item.tileY = 10;
    item.lightSeconds = seconds;
    item.mineCell = underground ? 500 : 0;
    item.floorZ = underground ? -4.f : 2.f;
    return item;
}
}

int main() {
    try {
        WorldView world;
        world.init();
        ZoneSnapshot snapshot;
        snapshot.width = snapshot.height = 32;
        world.applySnapshot(snapshot);
        require(!world.audioFrame(10.5f, 10.5f, 2.05f, 0).active, "Unloaded terrain activated world audio");
        world.applyChunk(flatChunk());
        const auto until = std::chrono::steady_clock::now() + std::chrono::seconds(10);
        while (!world.assetsReady() && std::chrono::steady_clock::now() < until) {
            world.tick(.001f);
            std::this_thread::sleep_for(std::chrono::milliseconds(1));
        }
        require(world.assetsReady(), "Audio context assets failed to load");
        Climate climate;
        climate.worldHeight = 32; climate.temperatureOverride = 50;
        climate.timeOfDayMs = climate.dayLengthMs / 2;
        world.applyClimate(climate);
        auto frame = world.audioFrame(10.5f, 10.5f, 2.05f, .7f);
        require(frame.active && frame.insects > 0 && frame.birds > 0 && frame.grass > 0, "Warm grass habitat lost its ambient layers");
        require(frame.surface == SoundSurface::Grass && close(frame.x, 42) && close(frame.y, 2.05f) && close(frame.z, -42) && close(frame.yaw, .7f),
                "Audio listener did not use renderer world coordinates");
        const float dayInsects = frame.insects;
        climate.timeOfDayMs = 0; world.applyClimate(climate);
        frame = world.audioFrame(10.5f, 10.5f, 2.05f, 0);
        require(frame.birds == 0 && frame.insects > dayInsects, "Day and night wildlife audio did not change");

        WeatherSystem rain;
        rain.x = rain.y = 10.5f; rain.radius = 4; rain.intensity = 255;
        climate.systems = {rain}; world.applyClimate(climate);
        frame = world.audioFrame(10.5f, 10.5f, 2.05f, 0);
        require(close(frame.rain, 1) && frame.snow == 0 && frame.thunder > 0, "Warm rain storm did not produce rain and thunder");
        require(world.audioFrame(20.5f, 20.5f, 2.05f, 0).rain == 0, "Weather audio ignored its spatial radius");
        climate.temperatureOverride = 5; world.applyClimate(climate);
        frame = world.audioFrame(10.5f, 10.5f, 2.05f, 0);
        require(frame.rain == 0 && close(frame.snow, 1) && frame.thunder == 0 && frame.insects == 0,
                "Freezing rain did not become snow or quiet the insects");

        Incoming environment;
        environment.revision = 1; environment.ecology.assign(6144, 0);
        const size_t cell = (10 * 32 + 10) * 4;
        environment.ecology[cell] = 100;
        world.applyEnvironment(environment);
        require(world.audioFrame(10.5f, 10.5f, 2.05f, 0).surface == SoundSurface::Snow, "Settled snow did not change footsteps");

        GroundItem roof;
        roof.id = 400; roof.type = ItemType(86); roof.tileX = roof.tileY = 10;
        RenderPart part;
        part.type = 86; part.y = 3; part.targetX = part.targetY = 10; part.sx = .5f;
        roof.renderParts = {part}; world.spawnItem(roof);
        require(!world.audioFrame(10.5f, 10.5f, 2.05f, 0).sheltered, "Incomplete roof suppressed the outdoors");
        roof.renderParts[0].sx = 1; world.spawnItem(roof);
        climate.temperatureOverride = 50; world.applyClimate(climate);
        frame = world.audioFrame(10.5f, 10.5f, 2.05f, 0);
        require(frame.sheltered && close(frame.rain, .2f) && frame.insects == 0 && frame.birds == 0 && frame.grass == 0,
                "Roof failed to suppress outdoor wildlife and soften weather");
        require(frame.surface == SoundSurface::Grass, "Snow on the roof became snow footsteps below it");
        require(!world.audioFrame(10.5f, 10.5f, 6, 0).sheltered, "Standing above a roof remained sheltered");
        world.removeItem(roof.id);

        GroundItem shelter;
        shelter.id = 401; shelter.type = ItemType(512); shelter.tileX = shelter.tileY = 10;
        RenderPart shelterPart; shelterPart.type = 512;
        shelter.renderParts = {shelterPart}; world.spawnItem(shelter);
        require(world.audioFrame(10.5f, 10.5f, 2.05f, 0).sheltered, "Lean-to did not shelter its centre");
        require(world.audioFrame(10.84f, 10.5f, 2.05f, 0).sheltered, "Lean-to coverage lost its width");
        require(!world.audioFrame(10.5f, 10.84f, 2.05f, 0).sheltered, "Lean-to sheltered beyond its roof");
        require(!world.audioFrame(10.5f, 10.5f, 5.f, 0).sheltered, "Lean-to sheltered a listener above it");
        graphics::Camera underRoof; underRoof.position = {42, 3.65, -42};
        auto hasRain=[&]() {
            for(const auto& draw:world.extract(underRoof).draws) if(draw.flags & graphics::Rain) return true;
            return false;
        };
        require(!hasRain(), "Rain rendered beneath the lean-to");
        shelter.renderParts[0].yaw = 1.570796327f; world.spawnItem(shelter);
        require(!world.audioFrame(10.84f, 10.5f, 2.05f, 0).sheltered &&
                world.audioFrame(10.5f, 10.84f, 2.05f, 0).sheltered, "Lean-to shelter did not rotate with its mesh");
        shelter.damage = 100; world.spawnItem(shelter);
        require(!world.audioFrame(10.5f, 10.5f, 2.05f, 0).sheltered && hasRain(), "Destroyed lean-to retained shelter");
        shelter.damage = 0; world.spawnItem(shelter); world.removeItem(shelter.id);
        require(!world.audioFrame(10.5f, 10.5f, 2.05f, 0).sheltered && hasRain(), "Removed lean-to retained shelter");

        world.spawnItem(fire(100, 0));
        auto candle = fire(101, 100); candle.type = ItemType(133); world.spawnItem(candle);
        world.spawnItem(fire(102, 100));
        world.spawnItem(fire(103, 100, 11, true));
        frame = world.audioFrame(10.5f, 10.5f, 2.05f, 0);
        require(frame.fireCount == 1 && frame.fires[0].id == 102 && close(frame.fires[0].x, 46) && close(frame.fires[0].z, -42),
                "Unlit, candle or underground source became a surface fire sound");
        auto shortFire = fire(102, .1f); world.spawnItem(shortFire); world.tick(.2f);
        require(world.audioFrame(10.5f, 10.5f, 2.05f, 0).fireCount == 0, "Expired fire fuel continued to crackle");

        GroundItem mine;
        mine.id = 500; mine.tileX = mine.tileY = 10;
        mine.mine.present = true; mine.mine.status = 1; mine.mine.floor = -4;
        world.spawnItem(mine);
        frame = world.audioFrame(10.5f, 10.5f, -3.95f, 0);
        require(frame.underground && frame.sheltered && frame.rain == 0 && frame.snow == 0 && frame.wind == 0 &&
                frame.birds == 0 && frame.insects == 0 && frame.grass == 0 && frame.water == 0 && frame.thunder == 0,
                "Surface ambience leaked into an underground mine");
        require(frame.surface == SoundSurface::Stone && frame.fireCount == 1 && frame.fires[0].id == 103,
                "Underground footing or fire context was lost");
        world.removeItem(mine.id);
        world.removeItem(103);
        for (unsigned n = 0; n < 12; ++n) world.spawnItem(fire(200 + n, 100, 10 + int(n % 6)));
        frame = world.audioFrame(10.5f, 10.5f, 2.05f, 0);
        require(frame.fireCount == frame.fires.size(), "Nearby fires exceeded or failed to fill the bounded source budget");
        for (size_t n = 1; n < frame.fireCount; ++n)
            require(std::abs(frame.fires[n - 1].x - frame.x) <= std::abs(frame.fires[n].x - frame.x), "Fire source selection was not nearest first");
        const auto started = std::chrono::steady_clock::now();
        float measured = 0;
        for (int n = 0; n < 1000; ++n) measured += world.audioFrame(10.5f + n % 10 * .01f, 10.5f, 2.05f, 0).rain;
        require(measured > 0, "Audio context benchmark lost weather");
        const auto averageMicros = std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now() - started).count() / 1000;

        world.applySnapshot(snapshot); world.applyChunk(flatChunk(-20)); world.applyClimate(climate);
        frame = world.audioFrame(10.5f, 10.5f, .05f, 0);
        require(frame.surface == SoundSurface::Water && frame.swimming && frame.water > 0, "Open water lost its movement and ambient sounds");
        require(!frame.underwater && frame.waterDepth == 0, "Surface swimmer was treated as submerged");
        frame = world.audioFrame(10.5f, 10.5f, -.7f, 0);
        require(frame.swimming && frame.underwater && close(frame.waterDepth, .45f),
                "Diving listener lost its underwater depth and ambience state");
        environment.revision = 1; environment.ecology.assign(6144, 0);
        for (size_t n = 0; n < 1024; ++n) environment.ecology[n * 4 + 2] = 200;
        world.applyEnvironment(environment);
        frame = world.audioFrame(10.5f, 10.5f, .05f, 0);
        require(frame.surface == SoundSurface::Stone && !frame.swimming && frame.water == 0, "Frozen lake still sounded like open water");
        require(!world.audioFrame(-.1f, 10, 0, 0).active && !world.audioFrame(32, 10, 0, 0).active,
                "Out-of-world listener activated sound");
        std::cout << "World audio context passed (" << averageMicros << " microseconds per frame)\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
