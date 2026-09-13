import shader_math;
import frame;
float distantLandHash(int2 p) {
    uint h = uint(p.x) * 1597334677u ^ uint(p.y) * 3812015801u;
    h = (h ^ (h >> 16)) * 2246822519u;
    return float((h ^ (h >> 13)) >> 8) / 8388607.5 - 1;
}
float3 distantLandNoise(float2 p) {
    int2 c = int2(floor(p));
    float2 f = frac(p);
    float a = distantLandHash(c), b = distantLandHash(c + int2(1, 0));
    float d = distantLandHash(c + int2(0, 1)), e = distantLandHash(c + 1);
    return float3(lerp(lerp(a, b, f.x), lerp(d, e, f.x), f.y), lerp(b - a, e - d, f.y), lerp(d - a, e - b, f.x));
}
// Tessellation evaluation uses the same displacement for the main view and
// shadow passes; no dense CPU mesh or per-frame vertex upload is needed.
void displaceDistantLand(inout float3 p, inout float3 n, float2 uv, float seamWeight) {
    float height = p.y + frame.atmosphere.y;
    float shore = clamp((height - frame.ambient.w - 2) / 14, 0, 1);
    float coast = shore * shore * (3 - 2 * shore);
    if (seamWeight <= 0 || coast <= 0)
        return;
    float2 q = float2(uv.x * 2 + uv.y, uv.y * 2 - uv.x + height * .15);
    float3 broad = distantLandNoise(q / 64) * float3(1, 1.0 / 64, 1.0 / 64);
    float3 ridge = distantLandNoise(q / 16 + float2(17, 9)) * float3(1, 1.0 / 16, 1.0 / 16);
    float3 chips = distantLandNoise(q / 4 + float2(31, 47)) * float3(1, .25, .25);
    ridge = float3(1 - 2 * abs(ridge.x), -2 * sign(ridge.x) * ridge.yz);
    float3 field = broad * 2.5 + ridge * 1.7 + chips * .7;
    float amplitude = (.65 + .8 * min(1, length(n.xz) / max(.02, abs(n.y)))) * seamWeight;
    float3 gradient = float3(field.y - .5 * field.z, .15 * field.z, -.5 * field.y - field.z) * coast;
    gradient.y += field.x * 6 * shore * (1 - shore) / 14;
    gradient *= amplitude;
    p.y += field.x * amplitude * coast;
    // Inverse transpose of the vertical displacement's analytic Jacobian.
    n = normalize(n - gradient * n.y / max(.5, 1 + gradient.y));
}
