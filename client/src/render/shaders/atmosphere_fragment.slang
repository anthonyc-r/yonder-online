import shader_math;
import frame;
[[vk::binding(1, 1)]] Sampler2D volume;
[[vk::binding(2, 1)]] Sampler2D sceneDepth;

[shader("fragment")]
float4 main(float4 fragmentPosition : SV_Position) : SV_Target0 {
    float2 uv = fragmentPosition.xy / float2(textureExtent(sceneDepth, 0));
    float depth = min(70, viewDepth(sceneDepth.Sample(uv).r));
    float2 size = float2(textureExtent(volume, 0)), pixel = uv * size - .5, f = frac(pixel);
    float4 sum = float4(0), nearest = float4(0);
    float total = 0, best = -1;
    for (int y = 0; y < 2; ++y)
        for (int x = 0; x < 2; ++x) {
            float2 p = (floor(pixel) + float2(x, y) + .5) / size;
            float tapDepth = min(70, viewDepth(sceneDepth.Sample(p).r));
            float4 value = volume.Sample(p);
            float spatial = (x == 0 ? 1 - f.x : f.x) * (y == 0 ? 1 - f.y : f.y);
            float weight = spatial * exp(-abs(tapDepth - depth) / max(.25, depth * .025));
            if (weight > best) {
                best = weight;
                nearest = value;
            }
            sum += value * weight;
            total += weight;
        }
    float4 fog = total > .00001 ? sum / total : nearest;
    float alpha = clamp(1 - fog.a, 0, 1);
    return float4(fog.rgb, alpha);
}
