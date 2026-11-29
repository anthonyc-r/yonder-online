import stage_types;
import frame;
import scene_types;
import temporal;

// Keep the Rain branch's math in surface.slang unchanged here. This separate
// module intentionally leaves the established general shader binary unchanged:
// factoring its particle branches into imports changes Radeon/Metal codegen.
[[vk::binding(8, 0)]] Sampler2D depthPyramid;

SurfaceOutput precipitation(float2 texCoord, float4 tint, float3 worldPosition,
                            float4 fragmentPosition, uint flags) {
    float4 outColor;
    float4 outSelection = float4((flags & 4u) != 0u ? 1 : 0, 0, 0, 1);
    float rain = frame.sunColorRain.w;
    float snow=tint.a;
    float edge = 1 - smoothstep(.15, 1, abs(texCoord.x));
    float tail = lerp(smoothstep(0,.08,texCoord.y)*(1-smoothstep(.35,1,texCoord.y)),1-smoothstep(.15,.5,abs(texCoord.y-.5)),snow);
    float distance = length(worldPosition);
    float alpha =
        edge * tail * lerp(.20, .50, rain) * smoothstep(.35, 1.2, distance) * (1 - smoothstep(9, 15, distance));
    float4 clip = mul(frame.vp, float4(worldPosition, 1));
    float behind = depthPyramid.SampleLevel(clip.xy / clip.w * .5 + .5, 0).r;
    alpha *= clamp((viewDepth(behind) - viewDepth(fragmentPosition.z)) / .12, 0, 1);
    if (alpha < .003)
        discard;
    float3 light = frame.skyFog.rgb * .65 + (frame.ambient.rgb + frame.sunColorRain.rgb) * .55;
    [ForceUnroll]
    for (int i = 0; i < 8; ++i) {
        float radius = frame.lightPosition[i].w;
        if (radius <= 0)
            continue;
        float d = length(frame.lightPosition[i].xyz - worldPosition);
        light += frame.lightColor[i].rgb * pow(max(0, 1 - d / radius), 2) / (1 + d * d);
    }
    outColor = float4(light, alpha);
    outSelection.a = alpha;
    return {outColor, outSelection, float2(0), alpha};
}

[shader("fragment")]
SurfaceOutput main(WorldVaryings input) {
    if (push.unused0 >= 10u &&
        dot(frame.mirrorPlane[push.unused0 - 10u], float4(input.worldPosition, 1)) < .005)
        discard;
    SurfaceOutput result = precipitation(input.texCoord, input.tint, input.worldPosition, input.clipPosition, input.flags);
    return temporalSurface(input, result.outColor, result.outSelection);
}
