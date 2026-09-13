import stage_types;
struct TerrainControlPoint {
    float4 clipPosition : SV_Position;
    [[vk::location(0)]] float3 worldPosition : TEXCOORD0;
    [[vk::location(1)]] float3 worldNormal : TEXCOORD1;
    [[vk::location(2)]] float2 texCoord : TEXCOORD2;
    [[vk::location(3)]] float4 tint : TEXCOORD3;
    [[vk::location(4)]] nointerpolation uint flags : TEXCOORD4;
    [[vk::location(5)]] nointerpolation float4 materialFactors : TEXCOORD5;
    [[vk::location(6)]] nointerpolation uint terrainMaterial : TEXCOORD6;
    [[vk::location(7)]] nointerpolation uint terrainPage : TEXCOORD7;
};
