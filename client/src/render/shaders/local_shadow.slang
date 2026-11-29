import shader_math;
import frame;
[[vk::binding(10, 0)]] Sampler2DArrayShadow localShadowMap;
float localVisibility(float3 position, float3 normal) {
    if (frame.localShadowLight.w <= 0)
        return 1;
    float3 delta = position - frame.localShadowLight.xyz, a = abs(delta);
    int face = a.x >= a.y && a.x >= a.z ? (delta.x >= 0 ? 0 : 1)
               : a.y >= a.z             ? (delta.y >= 0 ? 2 : 3)
                                        : (delta.z >= 0 ? 4 : 5);
    // World-space normal offset avoids a distance-dependent projected-depth bias.
    float3 towardLight = -delta / max(length(delta), .0001);
    float4 clip = mul(frame.localShadowVp[face], float4(position + normal * .003 + towardLight * .002, 1));
    if (clip.w <= 0)
        return 1;
    float3 p = clip.xyz / clip.w;
    p.xy = p.xy * .5 + .5;
    if (p.z < 0 || p.z > 1)
        return 1;
    float2 texel = 1.0 / float2(textureExtent(localShadowMap, 0).xy);
    float sum = 0;
    for (int y = 0; y < 2; ++y)
        for (int x = 0; x < 2; ++x)
            sum += localShadowMap.SampleCmpLevelZero(float3(p.xy + (float2(x, y) - .5) * texel, float(face)), p.z);
    return sum * .25;
}
