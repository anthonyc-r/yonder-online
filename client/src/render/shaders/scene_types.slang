struct Instance {
    float4x4 model;
    float4 color;
    uint4 data;
    float4 bounds;
    float4 lod;
    float4 material;
    float4x4 previousModel;
    uint4 previousData;
};
struct Command {
    uint indexCount;
    uint instanceCount;
    uint firstIndex;
    int vertexOffset;
    uint firstInstance;
};
struct Push {
    uint base;
    uint count;
    uint unused0;
    uint unused1;
};
[[vk::push_constant]] ConstantBuffer<Push> push;
