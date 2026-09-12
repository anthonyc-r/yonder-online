#ifndef FRAME_BINDING
#define FRAME_BINDING 0
#endif
layout(set = 0, binding = FRAME_BINDING, std140) uniform Frame {
    mat4 vp;
    vec4 skyFog;
    vec4 sunTime;
    vec4 sunColorRain;
    vec4 ambient;
    vec4 cameraOffset;
    vec4 lightPosition[8];
    vec4 lightColor[8];
    mat4 shadowVp[3];
    vec4 shadowRanges;
    uvec4 highlightedObject;
    mat4 inverseVp;
    vec4 atmosphere;
    vec4 waterBounds;
}
frame;
