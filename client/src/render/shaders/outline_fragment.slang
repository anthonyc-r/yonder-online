import shader_math;
import frame;
[[vk::binding(0, 1)]] Sampler2D selection;

float maskAt(float2 pixel, int2 size) {
    // Selection shares the nearest depth sampler. Interpolate explicitly so
    // native-pixel outline offsets also work between low-resolution texels.
    float2 position = pixel - .5;
    int2 base = int2(floor(position));
    float2 fraction = frac(position);
    float a = selection.Load(int3(clamp(base, int2(0), size - 1), 0)).r;
    float b = selection.Load(int3(clamp(base + int2(1, 0), int2(0), size - 1), 0)).r;
    float c = selection.Load(int3(clamp(base + int2(0, 1), int2(0), size - 1), 0)).r;
    float d = selection.Load(int3(clamp(base + int2(1, 1), int2(0), size - 1), 0)).r;
    return lerp(lerp(a, b, fraction.x), lerp(c, d, fraction.x), fraction.y);
}

[shader("fragment")]
float4 main(float4 fragmentPosition : SV_Position) : SV_Target0 {
    int2 size = textureExtent(selection, 0);
    float2 scale = float2(size) / frame.presentation.zw;
    // FSR removes the scene's raster jitter. Reapply it only to the mask lookup
    // so this native overlay follows the reconstructed, unjittered world.
    float2 p = fragmentPosition.xy * scale + frame.presentation.xy;
    float center = maskAt(p, size);
    if (center < .5)
        discard;
    // Erode by two native pixels: only its inner silhouette is colored,
    // including leaf cutouts, without drawing over foreground occluders.
    float interior = center;
    for (int y = -2; y <= 2; ++y)
        for (int x = -2; x <= 2; ++x)
            if (x * x + y * y <= 4)
                interior = min(interior, maskAt(p + float2(x, y) * scale, size));
    float edge = smoothstep(.1, .5, center - interior);
    if (edge == 0)
        discard;
    return float4(.015, .8, .55, edge);
}
