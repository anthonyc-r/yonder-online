// Matrix memory is column-major (GLM); Slang indexing is row-first.
float4 column(float4x4 m, uint i) { return float4(m[0][i], m[1][i], m[2][i], m[3][i]); }
float3 column(float3x3 m, uint i) { return float3(m[0][i], m[1][i], m[2][i]); }
float3x3 fromColumns(float3 a, float3 b, float3 c) { return transpose(float3x3(a, b, c)); }
float3x3 identity3() { return float3x3(1, 0, 0, 0, 1, 0, 0, 0, 1); }
float4x4 identity4() { return float4x4(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1); }
float3x3 outerProduct(float3 a, float3 b) { return float3x3(a.x * b, a.y * b, a.z * b); }
float3x3 normalMatrix(float4x4 model) {
    float3 a = column(model, 0).xyz, b = column(model, 1).xyz, c = column(model, 2).xyz;
    return fromColumns(cross(b, c), cross(c, a), cross(a, b)) / dot(a, cross(b, c));
}
// Unlike fmod, this preserves GLSL's wrapping at negative world coordinates.
float2 floorMod(float2 x, float y) { return x - y * floor(x / y); }
float3 floorMod(float3 x, float3 y) { return x - y * floor(x / y); }
int2 textureExtent(Sampler2D t, int mip) {
    uint w, h, n;
    t.GetDimensions(mip, w, h, n);
    return int2(w, h);
}
int3 textureExtent(Sampler2DArray t, int mip) {
    uint w, h, l, n;
    t.GetDimensions(mip, w, h, l, n);
    return int3(w, h, l);
}
int3 textureExtent(Sampler2DArrayShadow t, int mip) {
    uint w, h, l, n;
    t.GetDimensions(mip, w, h, l, n);
    return int3(w, h, l);
}
int textureLevels(Sampler2D t) {
    uint w, h, n;
    t.GetDimensions(0, w, h, n);
    return int(n);
}
int2 imageExtent<T : ITexelElement>(RWTexture2D<T> t) {
    uint w, h;
    t.GetDimensions(w, h);
    return int2(w, h);
}
