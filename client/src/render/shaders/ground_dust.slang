import stage_types;
import frame;
import scene_types;
import temporal;

// Keep the GroundDust math aligned with surface.slang. Isolating its coverage
// discard from the general material shader's runtime loops avoids Radeon/Metal
// timeouts on wind-blown sand, including when all fragments have zero opacity.
[[vk::binding(5, 0)]] Sampler2DArrayShadow shadowMap;
[[vk::binding(8, 0)]] Sampler2D depthPyramid;

struct DustShader {
    float3 worldPosition;
    uint flags;
    float visibility(float3 n, float3 sun) {
        if ((flags & 8u) != 0u)
            return 1;
        float distance = length(worldPosition);
        int layer = distance < frame.shadowRanges.x ? 0 : distance < frame.shadowRanges.y ? 1 : 2;
        float4 clip = mul(frame.shadowVp[layer], float4(worldPosition, 1));
        float3 p = clip.xyz / clip.w;
        p.xy = p.xy * .5 + .5;
        if (any((p < float3(0))) || any((p > float3(1))))
            return 1;
        float bias = max(.00015, .001 * (1 - max(dot(n, sun), 0)));
        float sum = 0;
        // Separable 3x3 tent, reconstructed by four hardware bilinear comparisons.
        float2 texel = p.xy / frame.shadowRanges.w - .5, f = frac(texel), base = floor(texel) + .5;
        float2 w0 = 3 - 2 * f, w1 = 1 + 2 * f, o0 = (2 - f) / w0 - 1, o1 = f / w1 + 1;
        sum += w0.x * w0.y *
               shadowMap.SampleCmpLevelZero(float3((base + float2(o0.x, o0.y)) * frame.shadowRanges.w, float(layer)),
                                            p.z - bias);
        sum += w1.x * w0.y *
               shadowMap.SampleCmpLevelZero(float3((base + float2(o1.x, o0.y)) * frame.shadowRanges.w, float(layer)),
                                            p.z - bias);
        sum += w0.x * w1.y *
               shadowMap.SampleCmpLevelZero(float3((base + float2(o0.x, o1.y)) * frame.shadowRanges.w, float(layer)),
                                            p.z - bias);
        sum += w1.x * w1.y *
               shadowMap.SampleCmpLevelZero(float3((base + float2(o1.x, o1.y)) * frame.shadowRanges.w, float(layer)),
                                            p.z - bias);
        return lerp(sum / 16, 1, smoothstep(frame.shadowRanges.z * .85, frame.shadowRanges.z, distance));
    }
};

[shader("fragment")]
SurfaceOutput main(WorldVaryings input) {
    if (push.unused0 >= 10u &&
        dot(frame.mirrorPlane[push.unused0 - 10u], float4(input.worldPosition, 1)) < .005)
        discard;
    float2 texCoord = input.texCoord;
    float3 worldPosition = input.worldPosition;
    float4 fragmentPosition = input.clipPosition;
    float localHeight = input.localHeight;
    float4 outColor;
    float4 outSelection = float4((input.flags & 4u) != 0u ? 1 : 0, 0, 0, 1);
    DustShader dust = {worldPosition, input.flags};
    float2 p = texCoord * 2 - 1;
    float life = localHeight;
    float alpha = max(0, 1 - dot(p, p));
    alpha = alpha * alpha * sin(life * 3.14159) * .15 * frame.surfaceWeather.w * (1 - frame.surfaceWeather.x);
    alpha *= 1 - smoothstep(6, 10, length(worldPosition.xz));
    float4 clip = mul(frame.vp, float4(worldPosition, 1));
    float behind = depthPyramid.SampleLevel(clip.xy / clip.w * .5 + .5, 0).r;
    alpha *= clamp((viewDepth(behind) - viewDepth(fragmentPosition.z)) / .08, 0, 1);
    if (alpha < .002)
        discard;
    float3 light = frame.ambient.rgb + frame.sunColorRain.rgb * dust.visibility(float3(0, 1, 0), frame.sunTime.xyz);
    outColor = float4(float3(.48, .36, .22) * light, alpha);
    outSelection.a = alpha;
    return temporalSurface(input, outColor, outSelection);
}
