import shader_math;
import sky;

struct GroundVariation {
    float2 offset0, offset1;
    uint turn0, turn1;
    float blend;
};

uint groundVariantHash(uint value) {
    value = (value ^ 0x9e3779b9u) * 2246822519u;
    value = (value ^ (value >> 13)) * 3266489917u;
    return value ^ (value >> 16);
}

float2 groundQuarterTurn(float2 p, uint turn) {
    if (turn == 1u) return float2(-p.y, p.x);
    if (turn == 2u) return -p;
    if (turn == 3u) return float2(p.y, -p.x);
    return p;
}

GroundVariation groundVariation(float2 position) {
    // A continuous field chooses neighbouring variants. At every integer the
    // departing and arriving pairs share the same sample, so there are no cell
    // edges. Eight-metre noise cells wrap exactly at the 512 m floating origin.
    float variant = periodicGroundNoise(position * .125, 64) * 16;
    uint first = uint(floor(variant));
    uint a = groundVariantHash(first), b = groundVariantHash(first + 1u);
    GroundVariation result;
    result.offset0 = float2(a & 1023u, (a >> 10) & 1023u) / 1024;
    result.offset1 = float2(b & 1023u, (b >> 10) & 1023u) / 1024;
    result.turn0 = a >> 30;
    result.turn1 = b >> 30;
    // Retain single, crisp stone/leaf samples outside the soft transition.
    result.blend = smoothstep(.25, .75, frac(variant));
    return result;
}

float4 groundVariantSample(Sampler2DArray map, uint layer, float2 uv, float2 dx, float2 dy,
                           uint turn, float2 offset, bool detail) {
    float4 value = map.SampleGrad(float3(groundQuarterTurn(uv, turn) + offset, float(layer)),
                                 groundQuarterTurn(dx, turn), groundQuarterTurn(dy, turn));
    // Detail packs the tangent normal in RG, roughness in B and height in A.
    // Rotate the normal back to the original ground tangent frame.
    if (detail) value.xy = groundQuarterTurn(value.xy * 2 - 1, (4u - turn) & 3u) * .5 + .5;
    return value;
}

float4 variedGroundSample(Sampler2DArray map, uint layer, float2 uv, float2 dx, float2 dy,
                         GroundVariation variation, bool detail) {
    float4 a = float4(0), b = float4(0);
    if (variation.blend < 1)
        a = groundVariantSample(map, layer, uv, dx, dy, variation.turn0, variation.offset0, detail);
    if (variation.blend > 0)
        b = groundVariantSample(map, layer, uv, dx, dy, variation.turn1, variation.offset1, detail);
    return lerp(a, b, variation.blend);
}
