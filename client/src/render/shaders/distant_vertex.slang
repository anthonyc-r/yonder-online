import shader_math;
import frame;
import scene_types;
import stage_types;
import terrain_stages;
import terrain_pages;
[[vk::binding(1, 0)]] StructuredBuffer<Instance> instances;
[[vk::binding(2, 0)]] StructuredBuffer<uint> visible;
[[vk::binding(4, 0)]] StructuredBuffer<Command> commands;
[shader("vertex")]
TerrainControlPoint main(VertexInput input, uint instanceID : SV_VulkanInstanceID) {
    TerrainControlPoint output = {};
    // Submit a bounded direct patch draw, but retain GPU culling/visibility.
    // MoltenVK's indirect tessellation path otherwise reserves enormous scratch
    // buffers for counts that are unknown to the driver at encoding time.
    uint remaining = instanceID, candidate = 0;
    bool found = false;
    for (uint bin = 0; bin < (push.unused0 == 0 ? 8u : 1u); ++bin) {
        Command command = commands[push.base + bin];
        if (remaining < command.instanceCount) {
            candidate = visible[command.firstInstance + remaining];
            found = true;
            break;
        }
        remaining -= command.instanceCount;
    }
    if (!found) {
        output.worldPosition = float3(0);
        output.worldNormal = float3(0, 1, 0);
        output.texCoord = float2(0);
        output.tint = float4(0);
        output.flags = 2147483648u;
        output.materialFactors = float4(0);
        output.terrainMaterial = 1;
        output.terrainPage = 0;
        output.clipPosition = float4(0, 0, 0, 1);
        return output;
    }
    Instance item = instances[candidate];
    output.worldPosition = (mul(item.model, float4(input.position, 1))).xyz - frame.cameraOffset.xyz;
    float3x3 m = ((float3x3)(item.model));
    float3 scaleSquared =
        float3(dot(column(m, 0), column(m, 0)), dot(column(m, 1), column(m, 1)), dot(column(m, 2), column(m, 2)));
    output.worldNormal = normalize(mul(m, (input.normal / max(scaleSquared, float3(1e-12)))));
    output.texCoord = input.uv;
    output.tint = input.color;
    output.flags = item.data.z;
    output.materialFactors = item.material;
    output.terrainMaterial = input.joints.x;
    output.terrainPage = item.data.y;
    if ((output.flags & 8388608u) != 0u) {
        int2 tile = int2(item.color.xy);
        uint page = item.data.y * 6601u;
        uint mask = terrain[page + 1089u + uint(tile.y + 1) * 34u + uint(tile.x + 1)];
        if ((mask & 256u) != 0u)
            output.flags |= 2147483648u;
        uint corner = page + uint(tile.y) * 33u + uint(tile.x);
        float4 h = float4(asfloat(terrain[corner]), asfloat(terrain[corner + 1u]), asfloat(terrain[corner + 33u]),
                          asfloat(terrain[corner + 34u]));
        float2 t = input.uv * .5;
        output.worldPosition.y = lerp(lerp(h.x, h.y, t.x), lerp(h.z, h.w, t.x), t.y) - frame.atmosphere.y;
        output.worldNormal =
            normalize(float3(-lerp(h.y - h.x, h.w - h.z, t.y) * .25, 1, lerp(h.z - h.x, h.w - h.y, t.x) * .25));
        // Tile identity and rebased XZ origin remain constant across the patch.
        output.tint = float4(item.color.xy, column(item.model, 3).xz);
        output.terrainMaterial = mask & 255u;
    }
    output.clipPosition = float4(output.worldPosition, 1);
    return output;
}
