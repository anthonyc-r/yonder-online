import shader_math;
[[vk::binding(3, 1)]] Sampler2D sceneColor;

[shader("fragment")]
float4 main(float4 fragmentPosition : SV_Position) : SV_Target0 {
    return sceneColor.SampleLevel(fragmentPosition.xy / float2(textureExtent(sceneColor, 0)), 0);
}
