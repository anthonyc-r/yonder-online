import shader_math;
[[vk::binding(0, 1)]] Sampler2D selection;

[shader("fragment")]
float4 main(float4 fragmentPosition : SV_Position) : SV_Target0 {
    int2 p = int2(fragmentPosition.xy), size = textureExtent(selection, 0);
    float center = selection.Load(int3(p, 0)).r;
    if (center < .5)
        discard;
    // Erode the visible mask by two pixels: only its inner silhouette is colored,
    // including leaf cutouts, without drawing over foreground occluders.
    float interior = center;
    for (int y = -2; y <= 2; ++y)
        for (int x = -2; x <= 2; ++x)
            if (x * x + y * y <= 4)
                interior = min(interior, selection.Load(int3(clamp(p + int2(x, y), int2(0), size - 1), 0)).r);
    float edge = smoothstep(.1, .5, center - interior);
    if (edge == 0)
        discard;
    return float4(.015, .8, .55, edge);
}
