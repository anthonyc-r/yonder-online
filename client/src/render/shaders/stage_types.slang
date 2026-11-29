struct WorldVaryings {
    precise float4 clipPosition : SV_Position;
    float clipDistance : SV_ClipDistance;
    [[vk::location(0)]] float3 worldPosition : TEXCOORD0;
    [[vk::location(1)]] float3 worldNormal : TEXCOORD1;
    [[vk::location(2)]] float2 texCoord : TEXCOORD2;
    [[vk::location(3)]] float4 tint : TEXCOORD3;
    [[vk::location(4)]] nointerpolation uint flags : TEXCOORD4;
    [[vk::location(5)]] nointerpolation float4 materialFactors : TEXCOORD5;
    [[vk::location(6)]] nointerpolation uint terrainMaterial : TEXCOORD6;
    [[vk::location(7)]] nointerpolation float4 lodTransition : TEXCOORD7;
    [[vk::location(8)]] nointerpolation uint terrainPage : TEXCOORD8;
    [[vk::location(9)]] float localHeight : TEXCOORD9;
    [[vk::location(10)]] float4 rockBroad : TEXCOORD10;
    [[vk::location(11)]] float4 rockJoints : TEXCOORD11;
    [[vk::location(12)]] nointerpolation uint mirror : TEXCOORD12;
    [[vk::location(13)]] float4 previousClip : TEXCOORD13;
    [[vk::location(14)]] float4 currentClip : TEXCOORD14;
    [[vk::location(15)]] nointerpolation uint temporalHistory : TEXCOORD15;
};
struct VertexInput {
    [[vk::location(0)]] float3 position : TEXCOORD0;
    [[vk::location(1)]] float3 normal : TEXCOORD1;
    [[vk::location(2)]] float2 uv : TEXCOORD2;
    [[vk::location(3)]] uint4 joints : TEXCOORD3;
    [[vk::location(4)]] float4 weights : TEXCOORD4;
    [[vk::location(5)]] float4 color : TEXCOORD5;
};
struct SurfaceOutput {
    float4 outColor : SV_Target0;
    float4 outSelection : SV_Target1;
    float2 outMotion : SV_Target2;
    float outReactive : SV_Target3;
};
