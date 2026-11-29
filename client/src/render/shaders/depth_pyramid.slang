import shader_math;

[[vk::binding(0, 0)]] Sampler2D sourceDepth;
[[vk::binding(1, 0)]][format("r32f")] RWTexture2D<float> targetDepth;
[shader("compute")]
[numthreads(8, 8, 1)]
void main(uint3 dispatchID : SV_DispatchThreadID) {
    int2 p = int2(dispatchID.xy), dst = imageExtent(targetDepth), src = textureExtent(sourceDepth, 0);
    if (any((p >= dst)))
        return;
    // Cover the complete source footprint, including odd dimensions. Minimum depth
    // keeps holes and uncovered pixels conservative with a floating-point reversed Z buffer.
    int2 lo = p * src / dst, hi = ((p + 1) * src + dst - 1) / dst;
    float depth = 1;
    for (int y = lo.y; y < hi.y; ++y)
        for (int x = lo.x; x < hi.x; ++x)
            depth = min(depth, sourceDepth.Load(int3(int2(x, y), 0)).r);
    targetDepth[p] = depth;
}
