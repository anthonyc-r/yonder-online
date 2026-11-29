import shader_math;
import frame;
import scene_types;
import terrain_stages;
struct TerrainFactors {
    float outer[3] : SV_TessFactor;
    float inner : SV_InsideTessFactor;
};
bool outside(InputPatch<TerrainControlPoint, 3> patch, float4 plane, float4x4 vp, float3 displacement) {
    float a = dot(plane, mul(vp, float4(patch[0].worldPosition, 1)));
    float b = dot(plane, mul(vp, float4(patch[1].worldPosition, 1)));
    float c = dot(plane, mul(vp, float4(patch[2].worldPosition, 1)));
    float3 projected = float3(dot(plane, column(vp, 0)), dot(plane, column(vp, 1)), dot(plane, column(vp, 2)));
    return max(a, max(b, c)) + dot(displacement, abs(projected)) < 0;
}
float edgeLevel(InputPatch<TerrainControlPoint, 3> patch, int a, int b) {
    if ((patch[0].flags & 8388608u) != 0u) {
        // Edge endpoints give identical factors on neighbouring patches. Actual
        // 3D length matters: a four-metre tile can contain a tall rock face.
        float distance = length((patch[a].worldPosition + patch[b].worldPosition) * .5);
        float3 edge = patch[a].worldPosition - patch[b].worldPosition;
        // Use the edge slope, not tile normals: adjacent tiles may disagree on
        // their normals but must still choose exactly the same boundary factor.
        float exposure = 1 - smoothstep(.35, .68, length(edge.xz) / max(.001, length(edge)));
        // Walking must not move the vertices that sample the folded rock field:
        // changing their spacing also changes interpolated facets and shadows.
        // Keep all fully formed rock on a fixed world-space mesh. Starting the
        // reduction at 8 m resampled facets in the walking view, well before the
        // relief itself begins its 32–64 m fade.
        float distantWeight = smoothstep(32, 64, distance);
        float spacing = lerp(lerp(.18, .10, exposure),
                             max(lerp(.5, .20, exposure), distance * .025), distantWeight);
        // Sub-texel caster triangles cannot add shadow detail. Use the same
        // world-space edge rule on both sides of a patch to retain watertight edges.
        // Nearby casters must sample the same facets as the visible surface.
        // A separate coarser shadow mesh leaves moving self-shadow patches.
        if (push.unused0 > 0u && push.unused0 < 4u)
            spacing = lerp(spacing, max(spacing, frame.shadowRanges[push.unused0-1u] * 2.25 * frame.shadowRanges.w * 2),
                           distantWeight);
        else if (push.unused0 >= 4u && push.unused0 < 10u)
            spacing = lerp(spacing, max(spacing, .15), distantWeight);
        return clamp(length(patch[a].worldPosition - patch[b].worldPosition) / spacing, 2, 32);
    }
    if (max(patch[a].tint.r, patch[b].tint.r) <= 0 ||
        max(patch[a].worldPosition.y, patch[b].worldPosition.y) + frame.atmosphere.y <= frame.ambient.w + 2)
        return 1;
    // Endpoints alone choose the factor, independently of the other triangle.
    // Matching factors + the shared edge vertices prevent LOD cracks.
    float distance = length((patch[a].worldPosition + patch[b].worldPosition) * .5);
    // Small surface features belong in the filtered material; subdivision
    // only needs to retain metre-scale silhouette relief.
    return clamp(length(patch[a].worldPosition - patch[b].worldPosition) / max(16, distance * .025), 1, 8);
}
TerrainFactors terrainFactors(InputPatch<TerrainControlPoint, 3> patch) {
    TerrainFactors factors;
    float4x4 vp = passViewProjection(push.unused0);
    float3 displacement = float3(0, 8, 0);
    if ((patch[0].flags & 8388608u) != 0u) {
        // Bound both outward relief and the bilinear bow away from the
        // control triangle. This lets the GPU reject offscreen parts of
        // tall tiles before subdivision, without clipping the visible rock.
        int other = abs(patch[1].texCoord.y - patch[0].texCoord.y) > .001 ? 1 : 2;
        float dy = (patch[other].texCoord.y - patch[0].texCoord.y) * .5;
        float h0u = -4 * patch[0].worldNormal.x / max(.000001, patch[0].worldNormal.y);
        float h1u = -4 * patch[other].worldNormal.x / max(.000001, patch[other].worldNormal.y);
        float mixed = abs(dy) > .001 ? abs((h1u - h0u) / dy) : 0;
        float2 span = (max(patch[0].texCoord, max(patch[1].texCoord, patch[2].texCoord)) -
                       min(patch[0].texCoord, min(patch[1].texCoord, patch[2].texCoord))) *
                      .5;
        displacement = float3(.6, .6 + mixed * span.x * span.y * .25, .6);
    }
    bool culled =
        (patch[0].flags & 2147483648u) != 0u || outside(patch, float4(1, 0, 0, 1), vp, displacement) ||
        outside(patch, float4(-1, 0, 0, 1), vp, displacement) || outside(patch, float4(0, 1, 0, 1), vp, displacement) ||
        outside(patch, float4(0, -1, 0, 1), vp, displacement) || outside(patch, float4(0, 0, 1, 0), vp, displacement) ||
        outside(patch, float4(0, 0, -1, 1), vp, displacement);
    factors.outer[0] = culled ? 0 : edgeLevel(patch, 1, 2);
    factors.outer[1] = culled ? 0 : edgeLevel(patch, 2, 0);
    factors.outer[2] = culled ? 0 : edgeLevel(patch, 0, 1);
    factors.inner = max(factors.outer[0], max(factors.outer[1], factors.outer[2]));
    return factors;
}
[shader("hull")]
[domain("tri")]
[partitioning("fractional_even")]
[outputtopology("triangle_ccw")]
[outputcontrolpoints(3)]
[patchconstantfunc("terrainFactors")]
TerrainControlPoint main(InputPatch<TerrainControlPoint, 3> patch, uint id : SV_OutputControlPointID) {
    return patch[id];
}
