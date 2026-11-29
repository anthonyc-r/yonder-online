interface IBRDF { float3 evaluate(float3 n, float3 v, float3 l, float rough, float3 f0); };
struct GGX<let specularLimit : int> : IBRDF {
    // GGX / Smith / Schlick, shared by mine sunlight and finite-radius local lights.
    // See https://google.github.io/filament/Filament.md.html#materialsystem
    float3 evaluate(float3 n, float3 v, float3 l, float rough, float3 f0) {
        // Opposing view/light directions have no defined half vector. Keep the
        // limiting vector finite, and bound cosines against normalization roundoff.
        float3 halfVector = v + l;
        float3 h = halfVector * rsqrt(max(dot(halfVector, halfVector), 1e-12));
        float nl = saturate(dot(n, l)), nv = max(saturate(dot(n, v)), .001), nh = saturate(dot(n, h));
        float a2 = pow(rough, 4), denominator = nh * nh * (a2 - 1) + 1;
        float distribution = a2 / max(.00001, 3.14159 * denominator * denominator);
        float k = (rough + 1) * (rough + 1) * .125;
        float geometry = nv / (nv * (1 - k) + k) * nl / max(.001, nl * (1 - k) + k);
        float grazing = 1 - saturate(dot(v, h));
        float3 fresnel = f0 + (1 - f0) * grazing * grazing * grazing * grazing * grazing;
        return min(float3(specularLimit), distribution * geometry * fresnel / max(.001, 4 * nv * nl)) * nl;
    }
};
// Retain the existing object highlight model as an interchangeable BRDF.
struct BlinnPhong : IBRDF {
    float3 evaluate(float3 n, float3 v, float3 l, float rough, float3 f0) {
        float3 halfVector = v + l;
        float3 h = halfVector * rsqrt(max(dot(halfVector, halfVector), 1e-12));
        return f0 * pow(saturate(dot(n, h)), lerp(96, 3, rough)) * (1 - rough * .7);
    }
};
float3 evaluateSpecular<B : IBRDF>(float3 n, float3 v, float3 l, float rough, float3 f0) {
    B brdf = {};
    return brdf.evaluate(n, v, l, rough, f0);
}
