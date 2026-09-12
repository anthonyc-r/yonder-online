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
    vec4 celestial;
    vec4 sunSky;
    vec4 moonSky;
}
frame;

// Main view uses floating-point reversed Z (near=1, far=0). Shadow maps
// retain conventional orthographic depth and their comparison sampler.
float viewDepth(float depth) {
    float near = frame.atmosphere.z, far = frame.atmosphere.w;
    return near * far / (near + depth * (far - near));
}
