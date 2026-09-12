#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
layout(push_constant) uniform Push { uint base; uint count; uint pass; uint unused; } push;
#include "distant-relief.glsl"
layout(triangles, fractional_even_spacing, ccw) in;
invariant gl_Position;
layout(location=0) in vec3 c0[];
layout(location=1) in vec3 c1[];
layout(location=2) in vec2 c2[];
layout(location=3) in vec4 c3[];
layout(location=4) flat in uint c4[];
layout(location=5) flat in vec4 c5[];
layout(location=6) flat in uint c6[];
layout(location=7) flat in uint c7[];
layout(location=0) out vec3 worldPosition;
layout(location=1) out vec3 worldNormal;
layout(location=2) out vec2 texCoord;
layout(location=3) out vec4 tint;
layout(location=4) flat out uint flags;
layout(location=5) flat out vec4 materialFactors;
layout(location=6) flat out uint terrainMaterial;
layout(location=7) flat out vec4 lodTransition;
layout(location=8) flat out uint terrainPage;
layout(location=9) out float localHeight;
void main() {
    vec3 b = gl_TessCoord;
    worldPosition = c0[0]*b.x + c0[1]*b.y + c0[2]*b.z;
    worldNormal = normalize(c1[0]*b.x + c1[1]*b.y + c1[2]*b.z);
    texCoord = c2[0]*b.x + c2[1]*b.y + c2[2]*b.z;
    float seamWeight = c3[0].r*b.x + c3[1].r*b.y + c3[2].r*b.z;
    flags = c4[0]; materialFactors = c5[0]; terrainMaterial = c6[0]; terrainPage = c7[0];
    tint = vec4(1); lodTransition = vec4(0); localHeight = worldPosition.y;
    displaceDistantLand(worldPosition, worldNormal, texCoord, seamWeight);
    gl_Position = passViewProjection(push.pass) * vec4(worldPosition, 1);
}
