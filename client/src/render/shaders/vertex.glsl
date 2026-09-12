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
#ifndef SHADOW_ONLY
layout(set = 0, binding = 8) uniform sampler2D depthPyramid;
#endif
layout(set = 0, binding = 1, std430) readonly buffer Candidates { Instance instances[]; };
layout(set = 0, binding = 2, std430) readonly buffer Visible { uint visible[]; };
layout(set = 0, binding = 3, std430) readonly buffer Bones { mat4 bones[]; };
layout(set = 0, binding = 6, std430) readonly buffer TerrainPages { uint terrain[]; };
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
#else
vec3 worldPosition, worldNormal;
vec4 materialFactors;
uint flags, terrainMaterial;
#endif
void main() {
    Instance item = instances[visible[gl_InstanceIndex]];
    vec3 localPosition = position, localNormal = normal;
    float waterAmplitude = 1;
    terrainMaterial = 0u;
#ifndef SHADOW_ONLY
    terrainPage = item.data.y;
#endif
    if ((item.data.z & 128u) != 0u) {
        uint page = item.data.y * 2245u, x = joints.x, y = joints.y, mask = terrain[page + 1089u + (y + 1u) * 34u + x + 1u];
        terrainMaterial = mask & 255u;
        if ((mask & 256u) != 0u) {
            gl_Position = vec4(2, 2, 2, 1);
            return;
        }
        uint corner = page + y * 33u + x;
        float h00 = uintBitsToFloat(terrain[corner]), h10 = uintBitsToFloat(terrain[corner + 1u]),
              h01 = uintBitsToFloat(terrain[corner + 33u]), h11 = uintBitsToFloat(terrain[corner + 34u]);
        float u = position.x * .25 - float(x), v = -position.z * .25 - float(y);
        localPosition.y = mix(mix(h00, h10, u), mix(h01, h11, u), v);
        localNormal = normalize(vec3(-mix(h10 - h00, h11 - h01, v) * .25, 1, mix(h01 - h00, h11 - h10, u) * .25));
    }
    if ((item.data.z & 64u) != 0u) {
        float density = fract(sin(dot(position.xz, vec2(127.1, 311.7))) * 43758.5453);
        if (density > frame.sunColorRain.w) {
            gl_Position = vec4(2, 2, 2, 1);
            return;
        }
        localPosition = (position - .5) * vec3(30, 20, 30);
        localPosition.y = fract(position.y - frame.sunTime.w * .7) * 20 - 10;
        vec3 right = normalize(vec3(frame.vp[0][0], frame.vp[1][0], frame.vp[2][0]));
        localPosition += right * uv.x * .012 + vec3(0, uv.y * .32, 0);
    }
    mat4 skin = mat4(1);
    bool skinned = dot(weights, vec4(1)) > .001 && item.data.y != 0xffffffffu;
    if (skinned)
        skin = bones[item.data.y + joints.x] * weights.x + bones[item.data.y + joints.y] * weights.y +
               bones[item.data.y + joints.z] * weights.z + bones[item.data.y + joints.w] * weights.w;
    vec4 p = item.model * skin * vec4(localPosition, 1);
    if ((item.data.z & 131072u) != 0u) {
        float bend = localPosition.y * localPosition.y;
        p.xz += vec2(.10, .065) * bend * sin(frame.sunTime.w * 1.7 + item.model[3].x * .7 + item.model[3].z * .4);
    }
    if ((item.data.z & 32768u) != 0u && (item.data.z & 133120u) == 0u && uv.x >= .5) {
        float flutter = sin(frame.sunTime.w * 1.6 + item.model[3].x * .13 + item.model[3].z * .17 + localPosition.y);
        p.xz += vec2(.08, .045) * flutter * smoothstep(1, 5, localPosition.y);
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
        vec2 facing = push.unused0 == 0u ? -root.xz : frame.sunTime.xz;
        facing = dot(facing, facing) > 1e-8 ? normalize(facing) : vec2(0, 1);
        vec3 right = vec3(facing.y, 0, -facing.x);
        worldPosition =
            root + right * position.x * length(item.model[0].xyz) + vec3(0, position.y * length(item.model[1].xyz), 0);
        worldNormal = vec3(facing.x, 0, facing.y);
    }
    texCoord = uv;
    tint = color * item.color;
    flags = item.data.z;
    materialFactors = item.material;
#ifndef SHADOW_ONLY
    localHeight = (item.data.z & 2u) != 0u ? waterAmplitude : localPosition.y;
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
    gl_Position = (push.unused0 == 0u ? frame.vp : frame.shadowVp[push.unused0 - 1u]) * vec4(worldPosition, 1);
    if ((item.data.z & 512u) != 0u)
        gl_Position.z = 0;
}
