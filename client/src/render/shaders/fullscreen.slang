[shader("vertex")]
float4 main(uint vertexID : SV_VulkanVertexID) : SV_Position {
    float2 p = float2((vertexID << 1) & 2, vertexID & 2);
    return float4(p * 2 - 1, 0, 1);
}
