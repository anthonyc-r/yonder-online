interface IBRDF { float3 evaluate(float3 n, float3 v, float3 l, float rough, float3 f0); };
struct GGX<let specularLimit : int> : IBRDF {
    // GGX / Smith / Schlick, shared by mine sunlight and finite-radius local lights.
    // See https://google.github.io/filament/Filament.md.html#materialsystem
    float3 evaluate(float3 n, float3 v, float3 l, float rough, float3 f0) {
        float3 h = normalize(v + l);
        float nl = max(dot(n, l), 0), nv = max(dot(n, v), .001), nh = max(dot(n, h), 0);
        float a2 = pow(rough, 4), denominator = nh * nh * (a2 - 1) + 1;
        float distribution = a2 / max(.00001, 3.14159 * denominator * denominator);
        float k = (rough + 1) * (rough + 1) * .125;
        float geometry = nv / (nv * (1 - k) + k) * nl / max(.001, nl * (1 - k) + k);
        float3 fresnel = f0 + (1 - f0) * pow(1 - max(dot(v, h), 0), 5);
        return min(float3(specularLimit), distribution * geometry * fresnel / max(.001, 4 * nv * nl)) * nl;
    }
};
// Retain the existing object highlight model as an interchangeable BRDF.
struct BlinnPhong : IBRDF {
    float3 evaluate(float3 n, float3 v, float3 l, float rough, float3 f0) {
        return f0 * pow(max(dot(n, normalize(v + l)), 0), lerp(96, 3, rough)) * (1 - rough * .7);
    }
};
float3 evaluateSpecular<B : IBRDF>(float3 n, float3 v, float3 l, float rough, float3 f0) {
    B brdf = {};
    return brdf.evaluate(n, v, l, rough, f0);
}
