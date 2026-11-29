import shader_math;
import frame;
import terrain_pages;
// Periodic world-space height field: the 64-cell hash period divides every
// 512-metre origin rebase. Height and analytic derivatives share the same field.
float reliefHash(int2 cell) {
    uint2 q = uint2(cell) & 63u;
    uint h = q.x * 1664525u ^ q.y * 1013904223u;
    h = (h ^ (h >> 16)) * 2246822519u;
    h = (h ^ (h >> 13)) * 3266489917u;
    return float(h >> 8) / 16777216.0;
}
float3 reliefNoise(float2 p) {
    int2 cell = int2(floor(p));
    float2 f = frac(p), u = f * f * (3 - 2 * f), du = 6 * f * (1 - f);
    float a = reliefHash(cell), b = reliefHash(cell + int2(1, 0)), c = reliefHash(cell + int2(0, 1)),
          d = reliefHash(cell + int2(1));
    return float3(lerp(lerp(a, b, u.x), lerp(c, d, u.x), u.y) * 2 - 1, lerp(b - a, d - c, u.y) * du.x * 2,
                  lerp(c - a, d - b, u.x) * du.y * 2);
}
float3 reliefField(float2 world) {
    return reliefNoise(world * .75) * float3(.10, .075, .075) + reliefNoise(world * 1.5) * float3(.035, .0525, .0525);
}
// Retain the eight-metre budget, but introduce the broad ground shape over six
// metres rather than raising a conspicuous narrow ring as the camera moves.
// Return the radial derivative too, so geometry and lighting share the fade.
float2 reliefRange(float distance) {
    float t = clamp((distance - 2) / 6, 0, 1);
    return float2(1 - t * t * (3 - 2 * t), -t * (1 - t));
}
float reliefDistanceWeight(float2 world, float height) {
    return frame.cameraOffset.w * reliefRange(length(world - frame.cameraOffset.xz)).x *
           smoothstep(.08, .4, height - frame.ambient.w);
}
float reliefAmplitude(uint mask) {
    uint material = mask & 255u;
    return material == 0u ? 1 : material == 2u ? .8 : (material == 4u || material == 12u || material == 13u) ? .2 : .7;
}
uint reliefMask(uint page, int2 tile) { return terrain[page + 1089u + uint(tile.y + 1) * 34u + uint(tile.x + 1)]; }
// Canonical corner frames are built from all incident world tiles, including
// across pages. Use them for lighting as well as displacement so tile-local
// bilinear slopes do not leave a visible grid on otherwise continuous ground.
float4 terrainCornerFrame(uint page, int2 corner) {
    uint offset = page + 2245u + uint(corner.y * 33 + corner.x) * 4u;
    return asfloat(uint4(terrain[offset], terrain[offset + 1u], terrain[offset + 2u], terrain[offset + 3u]));
}
float3 terrainSmoothNormal(uint page, int2 tile, float2 uv, float3 fallback) {
    float3 a = terrainCornerFrame(page, tile).xyz, b = terrainCornerFrame(page, tile + int2(1, 0)).xyz;
    float3 c = terrainCornerFrame(page, tile + int2(0, 1)).xyz, d = terrainCornerFrame(page, tile + int2(1)).xyz;
    float3 normal = lerp(lerp(a, b, uv.x), lerp(c, d, uv.x), uv.y);
    return dot(normal, normal) > .000001 ? normalize(normal) : fallback;
}
float3 terrainReliefAt(uint page, int2 tile, float2 uv, float2 world, float height, float3 normal) {
    float distance = length(world - frame.cameraOffset.xz);
    if (frame.cameraOffset.w == 0 || distance >= 8)
        return float3(0);
    uint mask = reliefMask(page, tile);
    if ((mask & 1536u) != 0u)
        return float3(0);
    float2 range = reliefRange(distance);
    float weight = smoothstep(.08, .4, height - frame.ambient.w) *
                   smoothstep(.65, .95, normal.y);
    if (weight <= 0)
        return float3(0);
    // Bit 256 also marks padded tiles; only settled ground (512) and actual
    // mine openings (1024) suppress relief, including across chunk boundaries.
    float2 low = smoothstep(0, .3, uv), high = smoothstep(0, .3, 1 - uv);
    if ((reliefMask(page, tile + int2(-1, 0)) & 1536u) != 0u)
        weight *= low.x;
    if ((reliefMask(page, tile + int2(1, 0)) & 1536u) != 0u)
        weight *= high.x;
    if ((reliefMask(page, tile + int2(0, -1)) & 1536u) != 0u)
        weight *= low.y;
    if ((reliefMask(page, tile + int2(0, 1)) & 1536u) != 0u)
        weight *= high.y;
    // A blocker influences its whole surrounding collar, including diagonals.
    // At either shared edge these factors equal the cardinal fade used by the
    // neighbouring tile; omitting them opens cracks beside settled corners.
    if ((reliefMask(page, tile + int2(-1, -1)) & 1536u) != 0u)
        weight *= 1 - (1 - low.x) * (1 - low.y);
    if ((reliefMask(page, tile + int2(1, -1)) & 1536u) != 0u)
        weight *= 1 - (1 - high.x) * (1 - low.y);
    if ((reliefMask(page, tile + int2(-1, 1)) & 1536u) != 0u)
        weight *= 1 - (1 - low.x) * (1 - high.y);
    if ((reliefMask(page, tile + int2(1, 1)) & 1536u) != 0u)
        weight *= 1 - (1 - high.x) * (1 - high.y);
    int2 corner = tile + int2(floor(uv - .5));
    float2 f = smoothstep(0, 1, frac(uv - .5));
    float amplitude = lerp(
        lerp(reliefAmplitude(reliefMask(page, corner)), reliefAmplitude(reliefMask(page, corner + int2(1, 0))), f.x),
        lerp(reliefAmplitude(reliefMask(page, corner + int2(0, 1))),
             reliefAmplitude(reliefMask(page, corner + int2(1))), f.x),
        f.y);
    float3 field = reliefField(world);
    float2 radial = (world - frame.cameraOffset.xz) / max(.001, distance);
    return float3(field.x * range.x, field.yz * range.x + field.x * range.y * radial) * weight * amplitude;
}

// Must agree with rockReliefTile() in WorldView.cpp. This conservative slope
// bound is constant for the whole tile, so the coarse/fine handoff cannot split
// a triangle when only one of its corners is steep.
bool rockReliefTile(uint mask, float4 h) {
    if ((mask & 1792u) != 0u)
        return false;
    if ((mask & 255u) == 4u || (mask & 255u) == 12u || (mask & 255u) == 13u)
        return true;
    float2 dx = abs(h.yw - h.xz), dz = abs(h.zw - h.xy);
    float2 slope = float2(max(dx.x, dx.y), max(dz.x, dz.y));
    return dot(slope, slope) > 18;
}
