// World-space geology, shared by resident ground and the distant overview.
// Every lattice/texture repeats on 512 m boundaries, including vertically, so
// camera-relative origin rebasing cannot slide the rock across the terrain.
float rockHash(ivec3 cell, ivec3 period) {
    // All geology periods are powers of two; masking also wraps negative cells.
    uvec3 c = uvec3(cell) & uvec3(period - 1);
    uint h = c.x * 1597334677u ^ c.y * 3812015801u ^ c.z * 2798796415u;
    h = (h ^ (h >> 16)) * 2246822519u;
    return float(h ^ (h >> 13)) / 4294967295.0;
}
// Value and analytic gradient. Filtering removes unresolved octaves without
// screen-derivative bump normals (which can reveal coarse triangle edges).
vec4 rockNoise(vec3 p, vec3 frequency, vec3 px, vec3 py) {
    vec3 q = p * frequency, f = fract(q), u = f * f * (3 - 2 * f);
    vec3 du = 6 * f * (1 - f);
    ivec3 cell = ivec3(floor(q));
    vec4 value = vec4(0);
    for (int z = 0; z < 2; ++z) for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x) {
        vec3 corner = vec3(x, y, z), s = corner * 2 - 1;
        vec3 w = mix(1 - u, u, corner);
        float h = rockHash(cell + ivec3(x, y, z), ivec3(frequency * 512));
        value += h * vec4(w.x * w.y * w.z,
            s.x * du.x * w.y * w.z, s.y * du.y * w.x * w.z, s.z * du.z * w.x * w.y);
    }
    float footprint = max(length(px * frequency), length(py * frequency));
    float resolved = 1 - smoothstep(.35, 1, footprint);
    return vec4(mix(.5, value.x, resolved), value.yzw * frequency * resolved);
}
void rockGeology(vec3 p, vec3 px, vec3 py, out vec4 broad, out vec4 joints) {
    broad = rockNoise(p, vec3(1.0 / 64), px, py);
    // Continuous gradients remove the rectangular slab boundaries. A sheared,
    // elongated field supplies joints without aligning them to the terrain grid.
    const mat3 lattice = mat3(vec3(1, 0, -1), vec3(0, 1, 0), vec3(1, 0, 1));
    joints = rockNoise(lattice * p, vec3(1.0 / 16, 1.0 / 64, 1.0 / 16),
                           lattice * px, lattice * py);
    joints.yzw = transpose(lattice) * joints.yzw;
}
