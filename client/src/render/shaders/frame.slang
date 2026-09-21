import shader_math;
struct Frame {
    float4x4 vp;
    float4 skyFog;
    float4 sunTime;
    float4 sunColorRain;
    float4 ambient;
    float4 cameraOffset;
    float4 lightPosition[8];
    float4 lightColor[8];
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
