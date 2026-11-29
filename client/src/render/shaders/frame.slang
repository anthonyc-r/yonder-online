import shader_math;
struct Frame {
    float4x4 vp;
    float4 skyFog;
    float4 sunTime;
    float4 sunColorRain;
    float4 ambient;
    float4 cameraOffset;
    float4 lightPosition[8];
    float4 lightColor[8]; // W: 0 unshadowed, 1 shadowed, 2 excludes the local player's reflection body.
    float4x4 shadowVp[3];
    float4 shadowRanges;
    uint4 highlightedObject;
    float4x4 inverseVp;
    float4 atmosphere;
    float4 waterBounds;
    float4 celestial;
    float4 sunSky;
    float4 moonSky;
    float4x4 localShadowVp[6];
    float4 localShadowLight;
    float4 surfaceMarkPosition[16];
    float4 surfaceMarkDirection[16];
    float4 surfaceWeather;
    float4 mineAirPosition[32];
    float4 mineAirSlope[32];
    float4 minePortals[8];
    float4 mineCounts;
    float4 vegetationMotion;
    float4x4 mirrorVp[2];
    float4 mirrorPlane[2];
    float4x4 unjitteredViewProjection;
    float4x4 previousViewProjection;
    float4 temporal;
    float4 presentation;
};
[[vk::binding(0, 0)]] ConstantBuffer<Frame> frame;

// Main view uses floating-point reversed Z (near=1, far=0). Shadow maps
// retain conventional orthographic depth and their comparison sampler.
float viewDepth(float depth) {
    float near = frame.atmosphere.z, far = frame.atmosphere.w;
    return near * far / (near + depth * (far - near));
}

float4x4 passViewProjection(uint pass) {
    if (pass == 0u)
        return frame.vp;
    if (pass <= 3u)
        return frame.shadowVp[pass - 1u];
    if(pass >= 10u) return frame.mirrorVp[pass-10u];
    return frame.localShadowVp[pass - 4u];
}

// Keep a distant emissive wick covered by a few samples instead of letting it
// flicker between pixels. Culling and vertices must use the same expanded size.
float2 flameBillboardSize(float3 root, float2 authoredSize, float viewportHeight) {
    float depth = max(0, mul(frame.vp, float4(root, 1)).w);
    float projectionScale = length(float3(column(frame.vp, 0)[1], column(frame.vp, 1)[1], column(frame.vp, 2)[1]));
    float metresPerPixel = 2 * depth / max(.001, viewportHeight * projectionScale);
    return max(authoredSize, float2(3, 4) * metresPerPixel);
}
