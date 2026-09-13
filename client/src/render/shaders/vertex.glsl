layout(location = 0) in vec3 position;
invariant gl_Position;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec2 uv;
layout(location = 3) in uvec4 joints;
layout(location = 4) in vec4 weights;
layout(location = 5) in vec4 color;
struct Instance {
    mat4 model;
    vec4 color;
    uvec4 data;
    vec4 bounds;
    vec4 lod;
    vec4 material;
};
#include "frame.glsl"
#include "water.glsl"
#include "surface-effects.glsl"
#ifndef SHADOW_ONLY
layout(set = 0, binding = 8) uniform sampler2D depthPyramid;
#endif
layout(set = 0, binding = 1, std430) readonly buffer Candidates { Instance instances[]; };
layout(set = 0, binding = 2, std430) readonly buffer Visible { uint visible[]; };
layout(set = 0, binding = 3, std430) readonly buffer Bones { mat4 bones[]; };
layout(set = 0, binding = 6, std430) readonly buffer TerrainPages { uint terrain[]; };
#include "terrain-relief.glsl"
layout(push_constant) uniform Push {
    uint base;
    uint count;
    uint unused0;
    uint unused1;
}
push;
layout(location = 2) out vec2 texCoord;
layout(location = 3) out vec4 tint;
#ifndef SHADOW_ONLY
layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 4) flat out uint flags;
layout(location = 5) flat out vec4 materialFactors;
layout(location = 6) flat out uint terrainMaterial;
layout(location = 7) flat out vec4 lodTransition;
layout(location = 8) flat out uint terrainPage;
layout(location = 9) out float localHeight;
layout(location = 10) out vec4 rockBroad;
layout(location = 11) out vec4 rockJoints;
#else
vec3 worldPosition, worldNormal;
vec4 materialFactors;
uint flags, terrainMaterial;
#endif
void main() {
    Instance item = instances[visible[gl_InstanceIndex]];
    vec3 localPosition = position, localNormal = normal;
    float waterAmplitude = 1, dustLife = 0;
    bool dust = (item.data.z & 2097152u) != 0u;
    bool splash = (item.data.z & 4194304u) != 0u;
    bool relief = (item.data.z & 8388608u) != 0u;
    bool clutter = (item.data.z & 16777216u) != 0u;
    float particleSeed = fract(position.y + sin(dot(item.model[3].xz, vec2(.3558835, .2331651))) * 43.13);
    if (splash) dustLife = fract(particleSeed + frame.sunTime.w * 2.3);
    if (dust) {
        dustLife = fract(particleSeed + frame.sunTime.w * .32);
        localPosition.x = fract(position.x * .25 + dustLife * .7) * 4;
        localPosition.z = -fract(-position.z * .25 + dustLife * .12) * 4;
    }
    terrainMaterial = (item.data.z & 33554432u) != 0u ? joints.x : 0u;
#ifndef SHADOW_ONLY
    terrainPage = item.data.y;
#endif
    if ((item.data.z & 128u) != 0u) {
        bool grass = (item.data.z & 1048576u) != 0u;
        bool tileEffect = (item.data.z & 32505856u) != 0u;
        uint page = item.data.y * 6601u, x = tileEffect ? uint(item.color.x) : joints.x,
             y = tileEffect ? uint(item.color.y) : joints.y;
        uint mask = terrain[page + 1089u + (y + 1u) * 34u + x + 1u];
        terrainMaterial = mask & 255u;
        if ((mask & 256u) != 0u || (clutter && (mask & 512u) != 0u) || (grass && ((mask & 255u) != 0u || (mask & 512u) != 0u)) || (dust && (mask & 255u) != 2u)) {
            gl_Position = vec4(2, 2, 2, 1);
            return;
        }
        uint corner = page + y * 33u + x;
        float h00 = uintBitsToFloat(terrain[corner]), h10 = uintBitsToFloat(terrain[corner + 1u]),
              h01 = uintBitsToFloat(terrain[corner + 33u]), h11 = uintBitsToFloat(terrain[corner + 34u]);
        if (!grass && !dust && !splash && !relief && !clutter && frame.cameraOffset.w > 0) {
            vec2 center = item.model[3].xz + vec2(float(x) * 4 + 2, -float(y) * 4 - 2) - frame.cameraOffset.xz;
            float radius = rockReliefTile(mask, vec4(h00,h10,h01,h11)) ? 68 : 12;
            if (length(center) < radius) { gl_Position = vec4(2, 2, 2, 1); return; }
        }
        float u = localPosition.x * .25 - (tileEffect ? 0 : float(x)),
              v = -localPosition.z * .25 - (tileEffect ? 0 : float(y));
        localPosition.y = mix(mix(h00, h10, u), mix(h01, h11, u), v);
        // Shore rejection must agree for every vertex of a blade or clump.
        // Clipping individual submerged vertices to a fixed screen corner
        // stretches surviving triangles across the water.
        if (grass || clutter) {
            vec2 rootUv = vec2(joints.zw) / 65535;
            float rootHeight = mix(mix(h00, h10, rootUv.x), mix(h01, h11, rootUv.x), rootUv.y);
            if (rootHeight <= frame.ambient.w + .08) { gl_Position = vec4(2, 2, 2, 1); return; }
        }
        localNormal = normalize(vec3(-mix(h10 - h00, h11 - h01, v) * .25, 1, mix(h01 - h00, h11 - h10, u) * .25));
        if (tileEffect) {
            vec2 world = item.model[3].xz + localPosition.xz;
            vec3 shape = terrainReliefAt(page, ivec2(x,y), vec2(u,v), world, localPosition.y, localNormal);
            localPosition.y += shape.x;
            localNormal = normalize(localNormal + vec3(-shape.y, 0, -shape.z));
        }
        if (clutter) {
            float fade = 1 - smoothstep(7, 10, length(item.model[3].xz + localPosition.xz - frame.cameraOffset.xz));
            localPosition.y += (position.y + .035) * item.color.z * fade - .035;
            localNormal = normalize(vec3(normal.x, normal.y / max(.001, item.color.z), normal.z) +
                                     vec3(localNormal.x, 0, localNormal.z));
        }
        if (grass || dust || splash) {
            if (dust && localPosition.y <= frame.ambient.w + .08) { gl_Position = vec4(2, 2, 2, 1); return; }
            if (splash) localPosition.y = max(localPosition.y, frame.ambient.w) + .012;
            else localPosition.y += grass ? position.y * .42 : .025 + dustLife * .23;
            if (grass) localNormal = normal;
        }
    }
    if ((item.data.z & 64u) != 0u) {
        float rain = frame.sunColorRain.w;
        float density = fract(sin(dot(position.xz, vec2(127.1, 311.7))) * 43758.5453);
        if (density > mix(.035 * rain, rain * rain, .85)) {
            gl_Position = vec4(2, 2, 2, 1);
            return;
        }
        float speed = mix(13, 23, rain) * (.8 + position.x * .4);
        float gust = sin(frame.sunTime.w * .8) * .3 + sin(frame.sunTime.w * 1.7) * .12;
        vec2 wind = vec2(2.2 + 4 * rain + gust, 1.1 + rain);
        // World-anchored periodic volume prevents drops following the camera.
        vec3 camera = item.model[3].xyz;
        vec3 travel = vec3(2.2 + 4 * rain, -speed, 1.1 + rain) * frame.sunTime.w;
        travel.x -= cos(frame.sunTime.w * .8) * .375 + cos(frame.sunTime.w * 1.7) * .070588;
        localPosition = mod(position * vec3(32, 16, 32) + travel - camera, vec3(32, 16, 32)) - vec3(16, 8, 16);
        vec3 right = normalize(vec3(frame.vp[0][0], frame.vp[1][0], frame.vp[2][0]));
        float width = mix(.006, .018, rain) * (.7 + position.z * .6);
        float streak = mix(.28, .85, rain) * (.6 + position.x * .8);
        localPosition += right * uv.x * width + normalize(vec3(-wind.x, speed, -wind.y)) * uv.y * streak;
    }
    mat4 skin = mat4(1);
    bool skinned = dot(weights, vec4(1)) > .001 && item.data.y != 0xffffffffu;
    if (skinned)
        skin = bones[item.data.y + joints.x] * weights.x + bones[item.data.y + joints.y] * weights.y +
               bones[item.data.y + joints.z] * weights.z + bones[item.data.y + joints.w] * weights.w;
    vec4 p = item.model * skin * vec4(localPosition, 1);
    if ((item.data.z & 1048576u) != 0u) {
        float h = position.y;
        vec2 root = p.xz - frame.cameraOffset.xz;
        float distanceFade = 1 - smoothstep(7, 10, length(root));
        float variation = .82 + .18 * sin(p.x * .1227185 + sin(p.z * .2086214));
        float pressed = surfaceDisturbance(root).x;
        p.y -= h * .42 * (1 - distanceFade * variation * (1 - pressed * .82));
        float sway = sin(frame.sunTime.w * 1.5 + p.x * .3558835 + p.z * .2331651);
        float flutter = sin(frame.sunTime.w * 3.7 + p.x * 2.1598449 + p.z * 1.7794177) * .16;
        p.xz += vec2(.095, .045) * h * h * ((sway + flutter) * (.3 + frame.surfaceWeather.w * .7) + pressed * 1.5);
    }
    if ((item.data.z & 131072u) != 0u && frame.cameraOffset.w > 0) {
        vec2 root = item.model[3].xz;
        float height = item.model[3].y + frame.atmosphere.y - frame.cameraOffset.y;
        float weight = reliefDistanceWeight(root, height);
        if (weight > 0) p.y += reliefField(root).x * weight;
    }

    if ((item.data.z & 131072u) != 0u) {
        float bend = localPosition.y * localPosition.y;
        p.xz += vec2(.10, .065) * bend * sin(frame.sunTime.w * 1.7 + item.model[3].x * .7 + item.model[3].z * .4);
    }
    if ((item.data.z & 32768u) != 0u && (item.data.z & 133120u) == 0u && uv.x >= .5) {
        float flutter = sin(frame.sunTime.w * 1.6 + item.model[3].x * .13 + item.model[3].z * .17 + localPosition.y);
        p.xz += vec2(.08, .045) * flutter * smoothstep(1, 5, localPosition.y);
    }
    if (dust) {
        vec3 right = normalize(vec3(frame.vp[0][0], frame.vp[1][0], frame.vp[2][0]));
        vec3 up = -normalize(vec3(frame.vp[0][1], frame.vp[1][1], frame.vp[2][1]));
        p.xyz += (right * (uv.x * 2 - 1) + up * (uv.y * 2 - 1)) * (.035 + dustLife * .07);
    }
    if (splash) {
        float size = .012 + dustLife * .075;
        p.xz += (uv * 2 - 1) * size;
    }
    worldPosition = p.xyz - frame.cameraOffset.xyz;
    if (skinned) worldNormal = normalize(transpose(inverse(mat3(item.model * skin))) * localNormal);
    else {
        // Draw transforms are translation/rotation/scale, without shear. Avoid a
        // general matrix inverse for every terrain, trunk and foliage vertex.
        mat3 model = mat3(item.model);
        vec3 scaleSquared = vec3(dot(model[0], model[0]), dot(model[1], model[1]), dot(model[2], model[2]));
        worldNormal = normalize(model * (localNormal / max(scaleSquared, vec3(1e-12))));
    }
    if ((item.data.z & 131072u) != 0u) {
        // Inverse-transpose of the wind shear, matching the displaced surface.
        float sway = sin(frame.sunTime.w * 1.7 + item.model[3].x * .7 + item.model[3].z * .4);
        float slope = 2 * localPosition.y * sway / max(.001, length(item.model[1].xyz));
        worldNormal.y -= dot(worldNormal.xz, vec2(.10, .065)) * slope;
        worldNormal = normalize(worldNormal);
    }
    #ifndef SHADOW_ONLY
    if ((item.data.z & 2u) != 0u) {
        worldPosition.xz = clamp(worldPosition.xz, frame.waterBounds.xy, frame.waterBounds.zw);
        vec3 wave = waterWaves(worldPosition.xz + frame.cameraOffset.xz, frame.sunTime.w);
        float fade = 1 - smoothstep(52, 64, max(abs(localPosition.x), abs(localPosition.z)));
        vec4 baseClip = frame.vp * vec4(worldPosition, 1);
        vec2 screen = baseClip.xy / baseClip.w * .5 + .5;
        if (baseClip.w > 0 && all(greaterThanEqual(screen, vec2(0))) && all(lessThanEqual(screen, vec2(1)))) {
            float depth = textureLod(depthPyramid, screen, 0).r;
            float floorDistance = viewDepth(depth);
            // Keep a small shoreward wave instead of pinning the entire shore to a plane.
            // Deep inland samples still cannot acquire the full ocean crest height.
            fade *= mix(.20, 1, smoothstep(0, .7, floorDistance - baseClip.w));
        }
        waterAmplitude = fade;
        worldPosition.y += wave.x * fade;
        worldNormal = normalize(vec3(-wave.y * fade, 1, -wave.z * fade));
    }
    #endif
    if ((item.data.z & 2048u) != 0u) {
        vec3 root = item.model[3].xyz - frame.cameraOffset.xyz;
        vec2 facing = push.unused0 == 0u ? -root.xz : push.unused0 <= 3u ? frame.sunTime.xz : frame.localShadowLight.xz - root.xz;
        facing = dot(facing, facing) > 1e-8 ? normalize(facing) : vec2(0, 1);
        vec3 right = vec3(facing.y, 0, -facing.x);
        worldPosition =
            root + right * position.x * length(item.model[0].xyz) + vec3(0, position.y * length(item.model[1].xyz), 0);
        worldNormal = vec3(facing.x, 0, facing.y);
    }
    texCoord = relief || clutter ? uv + item.color.xy * 2 : uv;
    tint = (item.data.z & 1048576u) != 0u ? color : color * item.color;
    if (relief) tint = vec4(1);
    if (clutter) tint = vec4(color.rgb, 1);
    if ((item.data.z & 33554432u) != 0u) tint = vec4(1);
    if (splash) tint.a = particleSeed;
    flags = item.data.z;
    materialFactors = item.material;
#ifndef SHADOW_ONLY
    rockBroad = rockJoints = vec4(0);
    localHeight = clutter ? color.a : dust || splash ? dustLife : (item.data.z & 2u) != 0u ? waterAmplitude : (item.data.z & 1048576u) != 0u ? position.y : localPosition.y;
    uint seed = floatBitsToUint(item.lod.z);
    if ((item.data.z & 131072u) != 0u) {
        uvec2 root = floatBitsToUint(vec2(length(item.model[0].xyz), item.model[0].x));
        seed = root.x * 1664525u ^ root.y * 1013904223u;
        seed ^= seed >> 16;
    }
    lodTransition = vec4(length(item.model[3].xyz - frame.cameraOffset.xyz), item.lod.xy, float(seed & 65535u));
#endif
    if (any(notEqual(frame.highlightedObject.xy, uvec2(0))) &&
        all(equal(floatBitsToUint(item.lod.zw), frame.highlightedObject.xy)))
        flags |= 4u;
    gl_Position = passViewProjection(push.unused0) * vec4(worldPosition, 1);
    if ((item.data.z & 512u) != 0u)
        gl_Position.z = 0;
}
