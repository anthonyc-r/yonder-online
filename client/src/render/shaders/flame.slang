import stage_types;
import frame;
import scene_types;
import sky;
import temporal;

// Keep the Flame branch in surface.slang aligned with this isolated program.
// Unrolling sparks alone does not prevent Radeon/Metal hangs when the large
// general shader still contains unrelated loops around discarded flame pixels.
[[vk::binding(8, 0)]] Sampler2D depthPyramid;

[shader("fragment")]
SurfaceOutput main(WorldVaryings input) {
    if (push.unused0 >= 10u &&
        dot(frame.mirrorPlane[push.unused0 - 10u], float4(input.worldPosition, 1)) < .005)
        discard;
    float2 texCoord = input.texCoord;
    float4 tint = input.tint;
    float3 worldPosition = input.worldPosition;
    float4 fragmentPosition = input.clipPosition;
    float4 outColor;
    float4 outSelection = float4((input.flags & 4u) != 0u ? 1 : 0, 0, 0, 1);
    // Advected turbulent tongues and tiny rising hot particles, evaluated on GPU.
    float time = frame.sunTime.w + tint.a;
    float y = texCoord.y, x = texCoord.x - .5;
    float drift = (noise(float2(y * 5 - time * 3, time * .7)) - .5) * .32 * y;
    float width = .34 * pow(max(0, 1 - y), .8) * smoothstep(0, .12, y);
    float edge = abs(x + drift) / max(.001, width);
    float alpha = (1 - smoothstep(.45, 1, edge)) * (1 - smoothstep(.72, 1, y));
    float core = (1 - smoothstep(.05, .62, edge)) * (1 - smoothstep(.20, .65, y));
    float3 fire = lerp(float3(1, .18, .015), float3(1, .72, .20), 1 - edge);
    fire = lerp(fire, float3(1, .96, .72), core);
    fire = lerp(float3(.15, .25, .85), fire, smoothstep(0, .12, y));
    // Keep sparks loop-free: a runtime loop followed by flame discard
    // can time out on Radeon/MoltenVK. [unroll] is only a driver hint.
    [ForceUnroll]
    for (int i = 0; i < 3; ++i) {
        float seed = float(i) * 7.13 + tint.a, life = frac(time * (.65 + float(i) * .13) + seed);
        float2 center = float2(sin(seed + life * 5) * .23 * life, .28 + life * .7);
        float spark = 1 - smoothstep(.012, .035, length((float2(x, y) - center) * float2(1, .6)));
        float hot = spark * sin(life * 3.14159) * .4;
        fire = lerp(fire, float3(1, .65, .12), hot);
        alpha = max(alpha, hot);
    }
    float4 flameClip = mul(frame.vp, float4(worldPosition, 1));
    float behind = depthPyramid.SampleLevel(flameClip.xy / flameClip.w * .5 + .5, 0).r;
    alpha *= tint.r;
    alpha *= clamp((viewDepth(behind) - viewDepth(fragmentPosition.z)) / .025, 0, 1);
    if (alpha < .01)
        discard;
    outColor = float4(fire, alpha);
    outSelection.a = alpha;
    return temporalSurface(input, outColor, outSelection);
}
