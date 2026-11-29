import shader_math;
import frame;
import scene_types;

[[vk::binding(1, 0)]] StructuredBuffer<Instance> instances;
[[vk::binding(2, 0)]] RWStructuredBuffer<uint> visible;

[[vk::binding(4, 0)]] RWStructuredBuffer<Command> commands;
[[vk::binding(7, 0)]] RWStructuredBuffer<uint> history;
[[vk::binding(8, 0)]] Sampler2D depthPyramid;

bool occluded(float3 center, float radius) {
    float2 lo = float2(1), hi = float2(-1);
    float nearest = 0;
    for (int i = 0; i < 8; ++i) {
        float3 corner = center + float3((i & 1) != 0 ? radius : -radius, (i & 2) != 0 ? radius : -radius,
                                        (i & 4) != 0 ? radius : -radius);
        float4 p = mul(frame.vp, float4(corner, 1));
        if (p.w <= 0 || p.z <= 0 || p.z >= p.w)
            return false;
        float3 ndc = p.xyz / p.w;
        lo = min(lo, ndc.xy);
        hi = max(hi, ndc.xy);
        nearest = max(nearest, ndc.z);
    }
    lo = clamp(lo * .5 + .5, 0, 1);
    hi = clamp(hi * .5 + .5, 0, 1);
    float2 size = float2(textureExtent(depthPyramid, 0));
    int mip = clamp(int(floor(log2(max(1, max((hi.x - lo.x) * size.x, (hi.y - lo.y) * size.y))))), 0,
                    textureLevels(depthPyramid) - 1);
    int2 extent = textureExtent(depthPyramid, mip), a = clamp(int2(lo * extent), int2(0), extent - 1),
         b = clamp(int2(hi * extent), int2(0), extent - 1);
    float farthest = 1;
    for (int y = a.y; y <= b.y; ++y)
        for (int x = a.x; x <= b.x; ++x)
            farthest = min(farthest, depthPyramid.Load(int3(int2(x, y), mip)).r);
    return nearest < farthest - max(1e-8, nearest * .00002);
}
[shader("compute")]
[numthreads(64, 1, 1)]
void main(uint3 dispatchID : SV_DispatchThreadID) {
    uint i = dispatchID.x + (push.unused1 >= 5u ? push.base : 0u);
    if (i >= push.count)
        return;
    if ((instances[i].data.z & 0x80000000u) != 0u)
        return;
    // Modes: 0 all, 1 history early, 2 history late, 3 first-frame late, 4 transparency,
    // 5 dynamic range, 6 explicit range, 7 wind-deformed near groundcover range.
    bool rendered = push.unused1 != 2u || i >= push.base || history[i] != 0u;
    if (push.unused1 == 2u || push.unused1 == 3u)
        history[i] = 0u;
    // Tessellated terrain always draws in the early pass.
    // This avoids a second direct tessellation submission just to discover that
    // its late visibility count is zero. Current-frame frustum culling still applies.
    bool tessellatedTerrain = (instances[i].data.z & (33554432u | 8388608u)) != 0u;
    if (tessellatedTerrain && push.unused0 == 0u && push.unused1 >= 2u && push.unused1 <= 4u)
        return;
    if (!tessellatedTerrain && push.unused1 == 1u && i < push.base && history[i] == 0u)
        return;
    Instance item = instances[i];
    if(push.unused0>=10u && (item.data.w>>1)!=0u) return;
    if (push.unused1 == 7u &&
        ((item.data.z & 131072u) == 0u || length(column(item.model, 3).xyz - frame.cameraOffset.xyz) > 24))
        return;
    float3 p = item.bounds.xyz - frame.cameraOffset.xyz;
    if ((item.data.z & 1024u) != 0u && push.unused0 == 0u) {
        float3 root = column(item.model, 3).xyz - frame.cameraOffset.xyz;
        float2 size = flameBillboardSize(root,
            float2(length(column(item.model, 0).xyz), length(column(item.model, 1).xyz)),
            2 * float(textureExtent(depthPyramid, 0).y));
        p = root + float3(0, size.y * .5, 0);
        item.bounds.w = max(item.bounds.w, length(size * .5));
    }
    if ((item.data.z & 8u) == 0u) {
        // Every LOD uses the same instance origin, not its mesh-dependent bounds center.
        bool tree = (item.data.z & 32768u) != 0u;
        float3 lodPosition = tree ? column(item.model, 3).xyz - frame.cameraOffset.xyz : p;
        float distanceSquared =
            (item.data.z & 32505856u) != 0u ? dot(lodPosition.xz, lodPosition.xz) : dot(lodPosition, lodPosition);
        // A large terrain patch can overlap the view even when its centre is
        // beyond the draw range. Frustum clipping handles its far portion.
        if ((item.data.z & 33554432u) != 0u)
            distanceSquared = pow(max(0, sqrt(distanceSquared) - item.bounds.w), 2);
        // Shadow passes use their own frustum and a coarser LOD at each cascade's texel scale.
        if (push.unused0 > 0u && push.unused0 < 10u) {
            bool local = push.unused0 >= 4u;
            bool plant = (item.data.z & 131072u) != 0u;
            bool nearTerrain = (item.data.z & 8388608u) != 0u;
            if ((item.data.z & 262194u) != 0u || (plant && !local && push.unused1 != 7u))
                return;
            if (local) {
                // A carried source lives inside its owner's hidden body. Only
                // that source omits the body; placed lights and sun still see it.
                if ((item.data.w & 1u) != 0u) {
                    [unroll]
                    for (uint light = 0; light < 8u; ++light)
                        if (frame.lightColor[light].w > 1.5)
                            return;
                }
                float3 fromLight = p - frame.localShadowLight.xyz;
                if (length(fromLight) > frame.localShadowLight.w + item.bounds.w)
                    return;
                // Choose one coherent caster LOD; only nearby groundcover participates.
                if (!nearTerrain)
                    distanceSquared = plant ? 13 * 13 : max(dot(fromLight, fromLight), 30 * 30);
            } else {
                float minimum = frame.shadowRanges[push.unused0 - 1u] * 1.25;
                if (!nearTerrain)
                    distanceSquared = plant ? 13 * 13 : max(distanceSquared, minimum * minimum);
            }
        }
        float2 range = item.lod.xy;
        if (tree && push.unused0 == 0u) {
            bool forest = (item.data.z & 67108864u) != 0u;
            range.x = max(0, range.x - (forest ? 48 : clamp(range.x * .02, .75, 4)));
            range.y += forest ? 200 : clamp(range.y * .02, .75, 4);
        }
        if (distanceSquared < range.x * range.x || distanceSquared >= range.y * range.y)
            return;
        float4x4 vp = passViewProjection(push.unused0);
        float4 rows[4];
        for (int r = 0; r < 4; r++)
            rows[r] = float4(column(vp, 0)[r], column(vp, 1)[r], column(vp, 2)[r], column(vp, 3)[r]);
        for (int plane = 0; plane < 6; plane++) {
            float4 a = plane == 4 ? rows[2] : rows[3] + (plane % 2 == 0 ? 1.0 : -1.0) * rows[plane / 2];
            if (dot(a.xyz, p) + a.w < -item.bounds.w * length(a.xyz))
                return;
        }
    }
    if (push.unused0 == 0u && (item.data.w & 1u) != 0u) return;
    if (push.unused0 > 0u && (item.data.z & 8u) != 0u)
        return;
    if (push.unused1 == 2u || push.unused1 == 3u) {
        if ((item.data.z & 26u) == 0u && occluded(p, item.bounds.w))
            return;
        history[i] = 1u;
    }
    if (push.unused1 >= 2u && push.unused1 <= 4u && rendered && (item.data.z & 18u) == 0u)
        return;
    if (push.unused0 == 0u && push.unused1 <= 1u && (item.data.z & 18u) != 0u)
        return;
    // Order opaque instances near-to-far inside each material batch, entirely on GPU.
    uint bin = push.unused0 == 0u ? uint(clamp(log2(max(length(p), 1) / 4), 0, 7)) : 0u;
    if (push.unused0 == 0u && (item.data.z & 18u) != 0u)
        bin = 7u - bin;
    uint command = push.unused0 == 0u ? item.data.x * 8u + bin : item.data.x;
    uint base = commands[command].firstInstance;
    uint slot;
    InterlockedAdd(commands[command].instanceCount, 1u, slot);
    visible[base + slot] = i;
}
