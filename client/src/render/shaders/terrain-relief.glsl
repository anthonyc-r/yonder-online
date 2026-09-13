// Periodic world-space height field: the 64-cell hash period divides every
// 512-metre origin rebase. Height and analytic derivatives share the same field.
float reliefHash(ivec2 cell) {
    uvec2 q = uvec2(cell) & 63u;
    uint h = q.x * 1664525u ^ q.y * 1013904223u;
    h = (h ^ (h >> 16)) * 2246822519u;
    h = (h ^ (h >> 13)) * 3266489917u;
    return float(h >> 8) / 16777216.0;
}
vec3 reliefNoise(vec2 p) {
    ivec2 cell = ivec2(floor(p));
    vec2 f = fract(p), u = f * f * (3 - 2 * f), du = 6 * f * (1 - f);
    float a = reliefHash(cell), b = reliefHash(cell + ivec2(1, 0)),
          c = reliefHash(cell + ivec2(0, 1)), d = reliefHash(cell + ivec2(1));
    return vec3(mix(mix(a, b, u.x), mix(c, d, u.x), u.y) * 2 - 1,
                mix(b - a, d - c, u.y) * du.x * 2, mix(c - a, d - b, u.x) * du.y * 2);
}
vec3 reliefField(vec2 world) {
    return reliefNoise(world * .75) * vec3(.10, .075, .075) +
           reliefNoise(world * 1.5) * vec3(.035, .0525, .0525);
}
float reliefDistanceWeight(vec2 world, float height) {
    return frame.cameraOffset.w * (1 - smoothstep(6, 8, length(world - frame.cameraOffset.xz))) *
           smoothstep(.08, .4, height - frame.ambient.w);
}
float reliefAmplitude(uint mask) {
    uint material = mask & 255u;
    return material == 0u ? 1 : material == 2u ? .8 : material == 4u ? .2 : .7;
}
uint reliefMask(uint page, ivec2 tile) {
    return terrain[page + 1089u + uint(tile.y + 1) * 34u + uint(tile.x + 1)];
}
vec3 terrainReliefAt(uint page, ivec2 tile, vec2 uv, vec2 world, float height, vec3 normal) {
    float distance = length(world - frame.cameraOffset.xz);
    if (frame.cameraOffset.w == 0 || distance >= 8) return vec3(0);
    uint mask = reliefMask(page, tile);
    if ((mask & 1536u) != 0u) return vec3(0);
    float weight = (1 - smoothstep(6, 8, distance)) * smoothstep(.08, .4, height - frame.ambient.w) *
                   smoothstep(.65, .95, normal.y);
    if (weight <= 0) return vec3(0);
    // Bit 256 also marks padded tiles; only settled ground (512) and actual
    // mine openings (1024) suppress relief, including across chunk boundaries.
    if ((reliefMask(page, tile + ivec2(-1, 0)) & 1536u) != 0u) weight *= smoothstep(0, .3, uv.x);
    if ((reliefMask(page, tile + ivec2(1, 0)) & 1536u) != 0u) weight *= 1 - smoothstep(.7, 1, uv.x);
    if ((reliefMask(page, tile + ivec2(0, -1)) & 1536u) != 0u) weight *= smoothstep(0, .3, uv.y);
    if ((reliefMask(page, tile + ivec2(0, 1)) & 1536u) != 0u) weight *= 1 - smoothstep(.7, 1, uv.y);
    ivec2 corner = tile + ivec2(floor(uv - .5));
    vec2 f = smoothstep(0, 1, fract(uv - .5));
    float amplitude = mix(mix(reliefAmplitude(reliefMask(page, corner)), reliefAmplitude(reliefMask(page, corner + ivec2(1,0))), f.x),
                          mix(reliefAmplitude(reliefMask(page, corner + ivec2(0,1))), reliefAmplitude(reliefMask(page, corner + ivec2(1))), f.x), f.y);
    return reliefField(world) * weight * amplitude;
}

// Must agree with rockReliefTile() in WorldView.cpp. This conservative slope
// bound is constant for the whole tile, so the coarse/fine handoff cannot split
// a triangle when only one of its corners is steep.
bool rockReliefTile(uint mask, vec4 h) {
    if ((mask & 1792u) != 0u) return false;
    if ((mask & 255u) == 4u) return true;
    vec2 dx = abs(h.yw-h.xz), dz = abs(h.zw-h.xy);
    vec2 slope = vec2(max(dx.x,dx.y),max(dz.x,dz.y));
    return dot(slope,slope) > 18;
}
