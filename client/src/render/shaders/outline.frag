#version 450
layout(set = 1, binding = 0) uniform sampler2D selection;
layout(location = 0) out vec4 outColor;
void main() {
    ivec2 p = ivec2(gl_FragCoord.xy), size = textureSize(selection, 0);
    float center = texelFetch(selection, p, 0).r;
    if (center < .5)
        discard;
    // Erode the visible mask by two pixels: only its inner silhouette is colored,
    // including leaf cutouts, without drawing over foreground occluders.
    float interior = center;
    for (int y = -2; y <= 2; ++y)
        for (int x = -2; x <= 2; ++x)
            if (x * x + y * y <= 4)
                interior = min(interior, texelFetch(selection, clamp(p + ivec2(x, y), ivec2(0), size - 1), 0).r);
    float edge = smoothstep(.1, .5, center - interior);
    if (edge == 0)
        discard;
    outColor = vec4(.015, .8, .55, edge);
}
