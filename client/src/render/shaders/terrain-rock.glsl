// World-space geology, shared by resident ground and the distant overview.
// Every lattice/texture repeats on 512 m boundaries, including vertically, so
// camera-relative origin rebasing cannot slide the rock across the terrain.
float rockHash(ivec3 cell, ivec3 period) {
    uvec3 c = uvec3((cell % period + period) % period);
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
// Unsmoothed interpolation retains sharp breaks between fracture cells without
// imposing the visible triangular tessellation of a tetrahedral noise field.
// Rotate the horizontal lattice away from the terrain grid; integer shears
// preserve the same 512 m rebase period.
vec4 rockFacets(vec3 p, vec3 frequency, vec3 px, vec3 py) {
    mat3 lattice = mat3(vec3(1, 0, -1), vec3(0, 1, 0), vec3(1, 0, 1));
    vec3 q = (lattice * p) * frequency, f = fract(q);
    ivec3 cell = ivec3(floor(q)), period = ivec3(frequency * 512);
    vec4 value = vec4(0);
    for (int z = 0; z < 2; ++z) for (int y = 0; y < 2; ++y) for (int x = 0; x < 2; ++x) {
        vec3 corner = vec3(x, y, z), s = corner * 2 - 1;
        vec3 w = mix(1 - f, f, corner);
        float h = rockHash(cell + ivec3(x, y, z), period);
        value += h * vec4(w.x * w.y * w.z,
            s.x * w.y * w.z, s.y * w.x * w.z, s.z * w.x * w.y);
    }
    float footprint = max(length((lattice * px) * frequency), length((lattice * py) * frequency));
    float resolved = 1 - smoothstep(.25, .8, footprint);
    return vec4(mix(.5, value.x, resolved), transpose(lattice) * (value.yzw * frequency) * resolved);
}
void terrainRock(vec3 p, vec3 px, vec3 py, vec3 geometricNormal, float weight,
                 inout vec4 base, inout vec4 detail, inout vec3 n, out float cavity) {
    vec3 axes = pow(abs(geometricNormal), vec3(4));
    axes /= max(dot(axes, vec3(1)), .0001);
    vec4 stone = vec4(0), data = vec4(0);
    vec3 micro = vec3(0);
    // The side projections include height: vertical cliffs no longer stretch
    // a single row of the horizontal ground texture over hundreds of metres.
    for (int axis = 0; axis < 3; ++axis) {
        if (axes[axis] < .001) continue;
        vec2 uv = axis == 0 ? p.zy : axis == 1 ? p.xz : p.xy;
        vec2 dx = axis == 0 ? px.zy : axis == 1 ? px.xz : px.xy;
        vec2 dy = axis == 0 ? py.zy : axis == 1 ? py.xz : py.xy;
        vec4 sampleDetail = textureGrad(terrainDetail, vec3(uv * .25, 4), dx * .25, dy * .25);
        stone += textureGrad(terrainAlbedo, vec3(uv * .25, 4), dx * .25, dy * .25) * axes[axis];
        data += sampleDetail * axes[axis];
        vec2 slope = sampleDetail.xy * 2 - 1;
        micro += (axis == 0 ? vec3(0, slope.y, slope.x) :
                  axis == 1 ? vec3(slope.x, 0, slope.y) : vec3(slope.x, slope.y, 0)) * axes[axis];
    }
    vec4 broad = rockNoise(p, vec3(1.0 / 64), px, py);
    vec4 slabs = rockFacets(p + vec3(37, 19, 53), vec3(1.0 / 32), px, py);
    vec4 joints = rockFacets(p, vec3(1.0 / 16, 1.0 / 64, 1.0 / 16), px, py);
    vec4 chips = rockNoise(p, vec3(1.0 / 4), px, py);
    // Tall irregular joints break up the face; warped bedding cuts across them.
    float seam = abs(joints.x - .5);
    float recess = 1 - smoothstep(.025, .16, seam);
    float phase = p.y * .3926990817 + broad.x * 12 + joints.x * 3;
    vec3 phaseGradient = vec3(0, .3926990817, 0) + broad.yzw * 12 + joints.yzw * 3;
    float layerFade = 1 - smoothstep(.8, 3, max(abs(dot(phaseGradient, px)), abs(dot(phaseGradient, py))));
    float layerStrength = .3 + .7 * chips.x;
    float bedding = sin(phase) * layerFade * layerStrength;
    vec3 gradient = slabs.yzw * 12 + joints.yzw * sign(joints.x - .5) * 9 +
                    chips.yzw * .45 + cos(phase) * phaseGradient * .075 * layerFade * layerStrength;
    gradient -= micro * .30;
    vec3 rockNormal = normalize(geometricNormal - (gradient - geometricNormal * dot(gradient, geometricNormal)));
    vec3 mineral = mix(vec3(.80, .86, .92), vec3(1.10, 1.02, .88), broad.x);
    stone.rgb *= mineral * (.72 + .38 * chips.x + .28 * broad.x + .035 * bedding) * (1 - .22 * recess);
    base = mix(base, stone * tint, weight);
    detail = mix(detail, data, weight);
    n = normalize(mix(n, rockNormal, weight));
    cavity = 1 - recess * weight * .22;
}
