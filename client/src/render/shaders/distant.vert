#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
layout(push_constant) uniform Push { uint base; uint count; uint pass; uint unused; } push;
layout(location=0) in vec3 position;
layout(location=1) in vec3 normal;
layout(location=2) in vec2 uv;
layout(location=3) in uvec4 joints;
layout(location=5) in vec4 color;
struct Instance { mat4 model; vec4 color; uvec4 data; vec4 bounds; vec4 lod; vec4 material; };
layout(set=0,binding=1,std430) readonly buffer Candidates { Instance instances[]; };
layout(set=0,binding=2,std430) readonly buffer Visible { uint visible[]; };
struct DrawCommand { uint indexCount; uint instanceCount; uint firstIndex; int vertexOffset; uint firstInstance; };
layout(set=0,binding=4,std430) readonly buffer Commands { DrawCommand commands[]; };
layout(set=0,binding=6,std430) readonly buffer TerrainPages { uint terrain[]; };
layout(location=0) out vec3 v0;
layout(location=1) out vec3 v1;
layout(location=2) out vec2 v2;
layout(location=3) out vec4 v3;
layout(location=4) flat out uint v4;
layout(location=5) flat out vec4 v5;
layout(location=6) flat out uint v6;
layout(location=7) flat out uint v7;
void main() {
    // Submit a bounded direct patch draw, but retain GPU culling/visibility.
    // MoltenVK's indirect tessellation path otherwise reserves enormous scratch
    // buffers for counts that are unknown to the driver at encoding time.
    uint remaining = gl_InstanceIndex, candidate = 0;
    bool found = false;
    for (uint bin = 0; bin < (push.pass == 0 ? 8u : 1u); ++bin) {
        DrawCommand command = commands[push.base + bin];
        if (remaining < command.instanceCount) {
            candidate = visible[command.firstInstance + remaining]; found = true; break;
        }
        remaining -= command.instanceCount;
    }
    if (!found) {
        v0 = vec3(0); v1 = vec3(0,1,0); v2 = vec2(0); v3 = vec4(0);
        v4 = 2147483648u; v5 = vec4(0); v6 = 1; v7 = 0; gl_Position = vec4(0,0,0,1);
        return;
    }
    Instance item = instances[candidate];
    v0 = (item.model * vec4(position, 1)).xyz - frame.cameraOffset.xyz;
    mat3 m = mat3(item.model);
    vec3 scaleSquared = vec3(dot(m[0],m[0]), dot(m[1],m[1]), dot(m[2],m[2]));
    v1 = normalize(m * (normal / max(scaleSquared, vec3(1e-12))));
    v2 = uv; v3 = color; v4 = item.data.z; v5 = item.material;
    v6 = joints.x; v7 = item.data.y;
    if ((v4 & 8388608u) != 0u) {
        ivec2 tile = ivec2(item.color.xy);
        uint page = item.data.y * 6601u;
        uint mask = terrain[page + 1089u + uint(tile.y + 1) * 34u + uint(tile.x + 1)];
        if ((mask & 256u) != 0u) v4 |= 2147483648u;
        uint corner = page + uint(tile.y) * 33u + uint(tile.x);
        vec4 h = vec4(uintBitsToFloat(terrain[corner]), uintBitsToFloat(terrain[corner+1u]),
                      uintBitsToFloat(terrain[corner+33u]), uintBitsToFloat(terrain[corner+34u]));
        vec2 t = uv * .5;
        v0.y = mix(mix(h.x, h.y, t.x), mix(h.z, h.w, t.x), t.y) - frame.atmosphere.y;
        v1 = normalize(vec3(-mix(h.y-h.x, h.w-h.z, t.y) * .25, 1,
                             mix(h.z-h.x, h.w-h.y, t.x) * .25));
        // Tile identity and rebased XZ origin remain constant across the patch.
        v3 = vec4(item.color.xy, item.model[3].xz);
        v6 = mask & 255u;
    }
    gl_Position = vec4(v0, 1);
}
