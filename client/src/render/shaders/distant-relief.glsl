float distantLandHash(ivec2 p) {
    uint h = uint(p.x) * 1597334677u ^ uint(p.y) * 3812015801u;
    h = (h ^ (h >> 16)) * 2246822519u;
    return float((h ^ (h >> 13)) >> 8) / 8388607.5 - 1;
}
vec3 distantLandNoise(vec2 p) {
    ivec2 c = ivec2(floor(p));
    vec2 f = fract(p);
    float a = distantLandHash(c), b = distantLandHash(c + ivec2(1, 0));
    float d = distantLandHash(c + ivec2(0, 1)), e = distantLandHash(c + 1);
    return vec3(mix(mix(a, b, f.x), mix(d, e, f.x), f.y),
                mix(b-a, e-d, f.y), mix(d-a, e-b, f.x));
}
// Tessellation evaluation uses the same displacement for the main view and
// shadow passes; no dense CPU mesh or per-frame vertex upload is needed.
void displaceDistantLand(inout vec3 p, inout vec3 n, vec2 uv, float seamWeight) {
    float height = p.y + frame.atmosphere.y;
    float shore = clamp((height - frame.ambient.w - 2) / 14, 0, 1);
    float coast = shore * shore * (3 - 2 * shore);
    if (seamWeight <= 0 || coast <= 0) return;
    vec2 q = vec2(uv.x * 2 + uv.y, uv.y * 2 - uv.x + height * .15);
    vec3 broad = distantLandNoise(q / 64) * vec3(1, 1.0 / 64, 1.0 / 64);
    vec3 ridge = distantLandNoise(q / 16 + vec2(17, 9)) * vec3(1, 1.0 / 16, 1.0 / 16);
    vec3 chips = distantLandNoise(q / 4 + vec2(31, 47)) * vec3(1, .25, .25);
    ridge = vec3(1 - 2 * abs(ridge.x), -2 * sign(ridge.x) * ridge.yz);
    vec3 field = broad * 2.5 + ridge * 1.7 + chips * .7;
    float amplitude = (.65 + .8 * min(1, length(n.xz) / max(.02, abs(n.y)))) * seamWeight;
    vec3 gradient = vec3(field.y - .5 * field.z, .15 * field.z, -.5 * field.y - field.z) * coast;
    gradient.y += field.x * 6 * shore * (1 - shore) / 14;
    gradient *= amplitude;
    p.y += field.x * amplitude * coast;
    // Inverse transpose of the vertical displacement's analytic Jacobian.
    n = normalize(n - gradient * n.y / max(.5, 1 + gradient.y));
}
