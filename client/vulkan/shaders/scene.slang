// The extraction lab retains its Vulkan 1.1 baseline and the 64-byte GLM camera block.
[[vk::binding(0, 0)]] StructuredBuffer<float> heights;
struct Camera {
    float4x4 viewProjection;
};
[[vk::push_constant]] ConstantBuffer<Camera> camera;
struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(1)]] float3 normal : TEXCOORD1;
    [[vk::location(2)]] float3 color : TEXCOORD2;
    [[vk::location(3)]] float4 offsetScale : TEXCOORD3;
    [[vk::location(4)]] float4 tintPage : TEXCOORD4;
};
struct Varyings {
    float4 position : SV_Position;
    [[vk::location(0)]] float3 litColor : TEXCOORD0;
    [[vk::location(1)]] float distanceToCamera : TEXCOORD1;
};
float sampleHeight(int2 p, int page) {
    p = clamp(p, int2(0), int2(32));
    return heights[page * 1089 + p.y * 33 + p.x];
}
[shader("vertex")] Varyings sceneVertex(VertexInput input) {
    float3 p = input.position, n = input.normal;
    int page = int(input.tintPage.w);
    if (input.tintPage.w >= 0) {
        int2 cell = int2(round(p.xz / 4));
        p.y = sampleHeight(cell, page);
        int dx = min(cell.x + 1, 32) - max(cell.x - 1, 0);
        int dz = min(cell.y + 1, 32) - max(cell.y - 1, 0);
        n = normalize(
            float3((sampleHeight(cell - int2(1, 0), page) - sampleHeight(cell + int2(1, 0), page)) / (4 * dx), 1,
                   (sampleHeight(cell - int2(0, 1), page) - sampleHeight(cell + int2(0, 1), page)) / (4 * dz)));
    }
    p = p * input.offsetScale.w + input.offsetScale.xyz;
    Varyings output;
    output.litColor = input.color * input.tintPage.rgb * (.32 + .85 * max(dot(n, normalize(float3(.4, .8, .3))), 0));
    output.distanceToCamera = length(p);
    output.position = mul(camera.viewProjection, float4(p, 1));
    return output;
}[shader("fragment")] float4 sceneFragment(Varyings input)
    : SV_Target0 {
    float fog = 1 - exp(-input.distanceToCamera * .0013);
    return float4(lerp(input.litColor, float3(.47, .65, .77), fog), 1);
}
