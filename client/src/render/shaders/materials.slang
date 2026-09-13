struct MaterialResources {
    Sampler2D albedo;
    Sampler2D normalMap;
    Sampler2D ormMap;
    Sampler2DArray terrainAlbedo;
    Sampler2DArray terrainDetail;
};
[[vk::binding(0, 1)]] ParameterBlock<MaterialResources> material;
interface IMaterialPolicy { static uint surfaceClass(); };
struct ObjectMaterial : IMaterialPolicy {
    static uint surfaceClass() { return 0; }
};
struct ReliefMaterial : IMaterialPolicy {
    static uint surfaceClass() { return 1; }
};
struct TerrainMaterial : IMaterialPolicy {
    static uint surfaceClass() { return 2; }
};
struct TransparentMaterial : IMaterialPolicy {
    static uint surfaceClass() { return 3; }
};
