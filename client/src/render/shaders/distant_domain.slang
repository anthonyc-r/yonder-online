import shader_math;
import frame;
import scene_types;
import terrain_stages;
import stage_types;
import distant_relief;
import terrain_relief;
import near_relief;
import rock_noise;
[shader("domain")]
[domain("tri")]
[partitioning("fractional_even")]
[outputtopology("triangle_ccw")]
WorldVaryings main(OutputPatch<TerrainControlPoint, 3> patch, float3 barycentric : SV_DomainLocation) {
    WorldVaryings output = {};
    float3 b = barycentric;
    output.rockBroad = output.rockJoints = float4(0);
    output.worldPosition = patch[0].worldPosition * b.x + patch[1].worldPosition * b.y + patch[2].worldPosition * b.z;
    output.worldNormal =
        normalize(patch[0].worldNormal * b.x + patch[1].worldNormal * b.y + patch[2].worldNormal * b.z);
    output.texCoord = patch[0].texCoord * b.x + patch[1].texCoord * b.y + patch[2].texCoord * b.z;
    float seamWeight = patch[0].tint.r * b.x + patch[1].tint.r * b.y + patch[2].tint.r * b.z;
    output.flags = patch[0].flags;
    output.materialFactors = patch[0].materialFactors;
    output.terrainMaterial = patch[0].terrainMaterial;
    output.terrainPage = patch[0].terrainPage;
    output.tint = float4(1);
    output.lodTransition = float4(0);
    output.localHeight = output.worldPosition.y;
    if ((output.flags & 8388608u) != 0u) {
        float2 uv = output.texCoord * .5;
        uint page = output.terrainPage * 6601u;
        int2 tile = int2(patch[0].tint.xy);
        float2 origin = patch[0].tint.zw;
        float3 p = nearTerrainPoint(page, tile, uv, origin, push.unused0 == 0u, output.worldNormal);
        output.localHeight = p.y;
        output.worldPosition = p - float3(frame.cameraOffset.x, frame.atmosphere.y, frame.cameraOffset.z);
        output.texCoord += float2(tile) * 2;
        if (push.unused0 == 0u)
            rockGeology(output.worldPosition + frame.cameraOffset.xyz, float3(0), float3(0), output.rockBroad,
                        output.rockJoints);
    } else {
        displaceDistantLand(output.worldPosition, output.worldNormal, output.texCoord, seamWeight);
    }
    output.clipDistance=push.unused0>=10u ? dot(frame.mirrorPlane[push.unused0-10u],float4(output.worldPosition,1))-.005 : 1;
    output.clipPosition = mul(passViewProjection(push.unused0), float4(output.worldPosition, 1));
    if (push.unused0 == 0u && frame.temporal.x > 0) {
        output.currentClip = mul(frame.unjitteredViewProjection, float4(output.worldPosition, 1));
        output.previousClip = mul(frame.previousViewProjection, float4(output.worldPosition, 1));
    }
    return output;
}
