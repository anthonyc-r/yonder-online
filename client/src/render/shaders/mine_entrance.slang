import shader_math;
import frame;
import materials;
import terrain_rock;
import ground_variation;
import sky;

// The excavated bank meets the very same world-anchored material as the ground
// above it. Only the narrow collar supplies a nonzero blend weight; deep tunnel
// walls retain their authored mineral maps and relief.
void blendMineEntrance(uint layer, float weight, float3 position, float3 px, float3 py,
                       float3 geometricNormal, float3 mineralTint, inout float4 base, inout float3 n,
                       inout float roughness, inout float occlusion) {
    float3 world = position + frame.cameraOffset.xyz;
    bool outcrop = layer == 4u || layer == 12u || layer == 13u;
    float exposure = 1 - smoothstep(.35, .68, abs(geometricNormal.y));
    float rockWeight = outcrop ? 1 : exposure;
    float4 ground = float4(1), detail = float4(.5, .5, .9, .5);
    float3 normal = geometricNormal;
    float cavity = 1;
    if (rockWeight < .999) {
        float2 uv = world.xz * float2(.5, -.5);
        float2 dx = px.xz * float2(.5, -.5), dy = py.xz * float2(.5, -.5);
        GroundVariation variation = groundVariation(world.xz);
        ground = variedGroundSample(material.terrainAlbedo, layer, uv, dx, dy, variation, false);
        detail = variedGroundSample(material.terrainDetail, layer, uv, dx, dy, variation, true);
        float distant = smoothstep(48, 320, length(position));
        float2 slopes = (detail.xy * 2 - 1) * .42 * lerp(1, .12, distant);
        float3 t = normalize(float3(1, -normal.x / max(.1, normal.y), 0));
        float3 b = normalize(cross(normal, t));
        normal = normalize(t * slopes.x + b * slopes.y + normal * sqrt(max(.01, 1 - dot(slopes, slopes))));
        float2 macroUv = world.xz * .0625;
        float macro = terrainNoise(macroUv) * .65 + terrainNoise(macroUv * 2) * .35;
        float3 broad = groundField(macroUv * .25, 8);
        ground.rgb *= lerp(.82 + .30 * macro, .70 + .42 * broad.x + .16 * macro, distant);
        bool grass = layer == 0u || layer == 7u || layer == 8u || layer == 18u || layer == 21u;
        bool plant = grass || layer == 9u || layer == 19u;
        if (grass)
            ground.rgb *= lerp(float3(1), lerp(float3(.80, .94, 1.05), float3(1.10, 1.02, .76), broad.x),
                               lerp(.35, .75, distant));
        if (plant)
            normal = normalize(normal - float3(broad.y, 0, broad.z) *
                               ((1 - rockWeight) * smoothstep(.55, .9, geometricNormal.y) * .12));
    }
    if (rockWeight > .001) {
        float3 layers = layer == 12u ? float3(0, 1, 0) : layer == 13u ? float3(0, 0, 1) : float3(1, 0, 0);
        terrainRock(world, px, py, geometricNormal, rockWeight, ground, detail, normal, cavity,
                    0u, float4(0), float4(0), float4(1), layers);
    }
    bool sand = layer == 2u;
    bool looseStone = layer == 10u || layer == 16u;
    bool soil = layer == 1u || layer == 3u || layer == 5u || layer == 6u || layer == 7u || layer == 9u ||
                layer == 11u || layer == 15u || layer == 17u || layer == 18u;
    float wet = (1 - smoothstep(.04, .45, position.y + frame.atmosphere.y - frame.ambient.w)) * .65;
    float loose = looseStone ? 1 : 0;
    wet = max(wet, frame.surfaceWeather.x * ((soil ? 1 : sand ? .7 : 0) * (1 - exposure) + loose * .7));
    ground.rgb *= 1 - wet * lerp(.40, .25, loose);
    float groundRoughness = lerp(detail.b, lerp(.29, max(.55, detail.b * .85), loose), wet);
    ground.rgb *= mineralTint;
    base.rgb = lerp(base.rgb, ground.rgb, weight);
    n = normalize(lerp(n, normal, weight));
    roughness = lerp(roughness, clamp(groundRoughness, .08, 1), weight);
    occlusion = lerp(occlusion, lerp(.74, 1, detail.a) * cavity, weight);
}
