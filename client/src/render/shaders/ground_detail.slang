// Fixed pixel coverage: no texture fetch, frame noise or transparency pass.
float groundDetailNoise(float2 pixel) {
    return frac(52.9829189 * frac(dot(floor(pixel), float2(.06711056, .00583715))));
}
float groundClutterCoverage(float2 worldRoot, float distance) {
    // A clump keeps one fade profile across camera motion and 512 m rebases.
    // Stagger the onset inward; the existing ten-metre endpoint, full shape,
    // instance budget and pixel-coverage fade remain unchanged.
    uint2 root = uint2(int2(floor(worldRoot * 256))) & 131071u;
    uint seed = root.x * 1664525u ^ root.y * 1013904223u;
    seed = (seed ^ (seed >> 16)) * 2246822519u;
    float start = 2 + 3 * float(seed >> 8) / 16777216.0;
    return 1 - smoothstep(start, 10, distance);
}
