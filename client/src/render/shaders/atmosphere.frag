#version 450
#extension GL_GOOGLE_include_directive : require
#include "frame.glsl"
layout(set = 1, binding = 1) uniform sampler2D volume;
layout(set = 1, binding = 2) uniform sampler2D sceneDepth;
layout(location = 0) out vec4 outColor;
float linearDepth(float d) {
    return frame.atmosphere.z * frame.atmosphere.w /
           (frame.atmosphere.w - d * (frame.atmosphere.w - frame.atmosphere.z));
}
void main() {
    vec2 uv = gl_FragCoord.xy / vec2(textureSize(sceneDepth, 0));
    float depth = min(70, linearDepth(texture(sceneDepth, uv).r));
    vec2 size = vec2(textureSize(volume, 0)), pixel = uv * size - .5, f = fract(pixel);
    vec4 sum = vec4(0), nearest = vec4(0);
    float total = 0, best = -1;
    for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x) {
        vec2 p = (floor(pixel) + vec2(x, y) + .5) / size;
        float tapDepth = min(70, linearDepth(texture(sceneDepth, p).r));
        vec4 value = texture(volume, p);
        float spatial = (x == 0 ? 1 - f.x : f.x) * (y == 0 ? 1 - f.y : f.y);
        float weight = spatial * exp(-abs(tapDepth - depth) / max(.25, depth * .025));
        if (weight > best) { best = weight; nearest = value; }
        sum += value * weight;
        total += weight;
    }
    vec4 fog = total > .00001 ? sum / total : nearest;
    float alpha = clamp(1 - fog.a, 0, 1);
    outColor = vec4(fog.rgb, alpha);
}
