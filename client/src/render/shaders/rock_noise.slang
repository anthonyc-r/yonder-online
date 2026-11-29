import shader_math;
// World-space geology, shared by resident ground and the distant overview.
// Every lattice/texture repeats on 512 m boundaries, including vertically, so
// camera-relative origin rebasing cannot slide the rock across the terrain.
float rockHash(int3 cell, int3 period) {
    // All geology periods are powers of two; masking also wraps negative cells.
    uint3 c = uint3(cell) & uint3(period - 1);
    uint h = c.x * 1597334677u ^ c.y * 3812015801u ^ c.z * 2798796415u;
    h = (h ^ (h >> 16)) * 2246822519u;
    return float(h ^ (h >> 13)) / 4294967295.0;
}
// Value and analytic gradient. Filtering removes unresolved octaves without
// screen-derivative bump normals (which can reveal coarse triangle edges).
float4 rockNoise(float3 p, float3 frequency, float3 px, float3 py) {
    float3 q = p * frequency, f = frac(q), u = f * f * (3 - 2 * f);
    float3 du = 6 * f * (1 - f);
    int3 cell = int3(floor(q));
    float4 value = float4(0);
    for (int z = 0; z < 2; ++z)
        for (int y = 0; y < 2; ++y)
            for (int x = 0; x < 2; ++x) {
                float3 corner = float3(x, y, z), s = corner * 2 - 1;
                float3 w = lerp(1 - u, u, corner);
                float h = rockHash(cell + int3(x, y, z), int3(frequency * 512));
                value +=
                    h * float4(w.x * w.y * w.z, s.x * du.x * w.y * w.z, s.y * du.y * w.x * w.z, s.z * du.z * w.x * w.y);
            }
    float footprint = max(length(px * frequency), length(py * frequency));
    float resolved = 1 - smoothstep(.35, 1, footprint);
    return float4(lerp(.5, value.x, resolved), value.yzw * frequency * resolved);
}
void rockGeology(float3 p, float3 px, float3 py, out float4 broad, out float4 joints) {
    broad = rockNoise(p, float3(1.0 / 64), px, py);
    // Continuous gradients remove the rectangular slab boundaries. A sheared,
    // elongated field supplies joints without aligning them to the terrain grid.
    const float3x3 lattice = fromColumns(float3(1, 0, -1), float3(0, 1, 0), float3(1, 0, 1));
    joints = rockNoise(mul(lattice, p), float3(1.0 / 16, 1.0 / 64, 1.0 / 16), mul(lattice, px), mul(lattice, py));
    joints.yzw = mul(transpose(lattice), joints.yzw);
}
