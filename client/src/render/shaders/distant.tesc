#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
layout(push_constant) uniform Push { uint base; uint count; uint pass; uint unused; } push;
layout(vertices=3) out;
layout(location=0) in vec3 v0[];
layout(location=1) in vec3 v1[];
layout(location=2) in vec2 v2[];
layout(location=3) in vec4 v3[];
layout(location=4) flat in uint v4[];
layout(location=5) flat in vec4 v5[];
layout(location=6) flat in uint v6[];
layout(location=7) flat in uint v7[];
layout(location=0) out vec3 c0[];
layout(location=1) out vec3 c1[];
layout(location=2) out vec2 c2[];
layout(location=3) out vec4 c3[];
layout(location=4) flat out uint c4[];
layout(location=5) flat out vec4 c5[];
layout(location=6) flat out uint c6[];
layout(location=7) flat out uint c7[];

bool outside(vec4 plane, mat4 vp) {
    float a = dot(plane, vp * vec4(v0[0], 1));
    float b = dot(plane, vp * vec4(v0[1], 1));
    float c = dot(plane, vp * vec4(v0[2], 1));
    return max(a, max(b, c)) + 8 * abs(dot(plane, vp[1])) < 0;
}
float edgeLevel(int a, int b) {
    if (max(v3[a].r, v3[b].r) <= 0 ||
        max(v0[a].y, v0[b].y) + frame.atmosphere.y <= frame.ambient.w + 2) return 1;
    // Endpoints alone choose the factor, independently of the other triangle.
    // Matching factors + the shared edge vertices prevent LOD cracks.
    float distance = length((v0[a] + v0[b]) * .5);
    // Small surface features belong in the filtered material; subdivision
    // only needs to retain metre-scale silhouette relief.
    return clamp(length(v0[a] - v0[b]) / max(16, distance * .025), 1, 8);
}
void main() {
    c0[gl_InvocationID] = v0[gl_InvocationID];
    c1[gl_InvocationID] = v1[gl_InvocationID];
    c2[gl_InvocationID] = v2[gl_InvocationID];
    c3[gl_InvocationID] = v3[gl_InvocationID];
    c4[gl_InvocationID] = v4[gl_InvocationID];
    c5[gl_InvocationID] = v5[gl_InvocationID];
    c6[gl_InvocationID] = v6[gl_InvocationID];
    c7[gl_InvocationID] = v7[gl_InvocationID];
    if (gl_InvocationID == 0) {
        mat4 vp = passViewProjection(push.pass);
        bool culled = (v4[0] & 2147483648u) != 0u || outside(vec4(1,0,0,1),vp) || outside(vec4(-1,0,0,1),vp) ||
                      outside(vec4(0,1,0,1),vp) || outside(vec4(0,-1,0,1),vp) ||
                      outside(vec4(0,0,1,0),vp) || outside(vec4(0,0,-1,1),vp);
        gl_TessLevelOuter[0] = culled ? 0 : edgeLevel(1,2);
        gl_TessLevelOuter[1] = culled ? 0 : edgeLevel(2,0);
        gl_TessLevelOuter[2] = culled ? 0 : edgeLevel(0,1);
        gl_TessLevelInner[0] = max(gl_TessLevelOuter[0], max(gl_TessLevelOuter[1], gl_TessLevelOuter[2]));
    }
}
