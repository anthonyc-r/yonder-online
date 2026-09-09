// Shared outdoor lighting: GGX + sky hemisphere. Output is linear and may
// exceed 1 so the compositor bloom/tonemap pass has highlights to work with.
// Callers supply skyUp/skyDown from the same climate path as ambient/fog.

#ifndef YONDER_LIGHTING_INC
#define YONDER_LIGHTING_INC

#define YONDER_PI 3.14159265

float yonderD_GGX(float ndh, float rough)
{
    float a = rough * rough;
    float a2 = a * a;
    float d = ndh * ndh * (a2 - 1.0) + 1.0;
    return a2 / max(YONDER_PI * d * d, 1e-6);
}

float yonderG_Schlick(float ndx, float rough)
{
    float k = (rough + 1.0);
    k = k * k * 0.125;
    return ndx / max(ndx * (1.0 - k) + k, 1e-6);
}

vec3 yonderF_Schlick(float vdh, vec3 f0)
{
    float m = clamp(1.0 - vdh, 0.0, 1.0);
    float m2 = m * m;
    return f0 + (1.0 - f0) * (m2 * m2 * m);
}

vec3 yonderPerturbNormal(vec3 n, vec3 albedo)
{
    float lum = dot(albedo, vec3(0.299, 0.587, 0.114));
#if defined(OGRE_HLSL)
    float dx = ddx(lum);
    float dy = ddy(lum);
#else
    float dx = dFdx(lum);
    float dy = dFdy(lum);
#endif
    return normalize(n - vec3(dx, 0.0, dy) * 3.1);
}

vec3 yonderApplyPbrNormal(vec3 geomN, vec3 packedN)
{
    vec2 nxy = packedN.xy * 2.0 - 1.0;
    float nz = sqrt(max(0.0, 1.0 - dot(nxy, nxy)));
    vec3 ng = normalize(geomN);
    vec3 t = cross(ng, vec3(0.0, 0.0, 1.0));
    if (dot(t, t) < 0.05)
        t = cross(ng, vec3(1.0, 0.0, 0.0));
    t = normalize(t);
    vec3 b = cross(ng, t);
    return normalize(t * nxy.x + ng * nz + b * nxy.y);
}

vec3 yonderLight(vec3 albedo, vec3 n, vec3 V, vec3 L, vec3 lightCol, vec3 amb,
                 vec3 skyUp, vec3 skyDown, float roughness, float shadow)
{
    n = normalize(n);
    V = normalize(V);
    L = normalize(L);
    vec3 H = normalize(L + V);
    float ndl = max(dot(n, L), 0.0);
    float ndv = max(dot(n, V), 0.0);
    float ndh = max(dot(n, H), 0.0);
    float vdh = max(dot(V, H), 0.0);
    float rough = clamp(roughness, 0.08, 1.0);

    vec3 f0 = vec3(0.04, 0.04, 0.04);
    vec3 F = yonderF_Schlick(vdh, f0);
    float D = yonderD_GGX(ndh, rough);
    float G = yonderG_Schlick(ndl, rough) * yonderG_Schlick(ndv, rough);
    vec3 spec = (D * G) * F / max(4.0 * ndv * ndl, 1e-4);

    vec3 direct = (albedo * (1.0 - F) + spec * YONDER_PI) * lightCol * ndl * shadow;

    float hemi = n.y * 0.5 + 0.5;
    vec3 sky = mix(skyDown, skyUp, hemi);
    vec3 ambientLit = albedo * mix(amb, sky, 0.62);

    float slope = 1.0 - abs(n.y);
    ambientLit *= 1.0 - slope * 0.28;
    return ambientLit + direct;
}

// Radius in position.w; colour.w identifies a source inside a mine.
// Connectivity weights are per receiving mine cell, not screen-space guesses.
vec3 yonderLocalLight(vec3 albedo, vec3 n, vec3 V, vec3 worldPos,
                      float roughness, float metal, float underground)
{
    vec3 result = vec3(0.0, 0.0, 0.0);
    n = normalize(n);
    vec3 v = normalize(V + vec3(0.0, 0.0001, 0.0));
    float ndv = max(dot(n, v), 0.001);
    float rough = clamp(roughness, 0.18, 1.0);
    for (int i = 0; i < LOCAL_LIGHT_CAPACITY; ++i) {
        if (float(i) >= localLightCount) break;
        float reach = underground > 0.0
            ? (i < 4 ? localLightReach0 : localLightReach1)[i % 4]
            : 1.0 - localLightColour[i].w;
        if (reach <= 0.0) continue;
        vec3 delta = localLightPosition[i].xyz - worldPos;
        float d2 = dot(delta, delta);
        float radius = localLightPosition[i].w;
        if (d2 >= radius * radius) continue;
        float edge = max(1.0 - d2 * d2 / (radius * radius * radius * radius), 0.0);
        float attenuation = edge * edge / (1.0 + d2 * 0.12);
        vec3 l = delta * inversesqrt(max(d2, 0.0001));
        vec3 h = normalize(l + v + vec3(0.0, 0.0001, 0.0));
        float ndl = max(dot(n, l), 0.0);
        vec3 F = yonderF_Schlick(max(dot(v, h), 0.0), mix(vec3_splat(0.04), albedo, metal));
        vec3 spec = yonderD_GGX(max(dot(n, h), 0.0), rough) *
            yonderG_Schlick(ndl, rough) * yonderG_Schlick(ndv, rough) * F /
            max(4.0 * ndv * ndl, 0.0001);
        // Small diffuse wrap softens the pool without flattening surface relief.
        result += (albedo * (1.0 - metal) * (1.0 - F) * (0.06 + 0.94 * ndl)
            + spec * YONDER_PI * ndl) * localLightColour[i].rgb * attenuation * reach;
    }
    return result;
}

float yonderFogAmount(vec4 fogParams, float dist, vec3 worldPos, vec3 camPos)
{
    float dens = max(fogParams.x, 0.0);
    float distF = 1.0 - exp(-dist * dist * dens * dens);
    float midH = mix(camPos.y, worldPos.y, 0.55);
    float heightF = exp(-max(midH, 0.0) * max(fogParams.y, 0.008));
    float ground = max(fogParams.z, 0.0);
    float groundF = clamp((1.0 - exp(-dist * 0.010)) * heightF * ground, 0.0, 1.0);
    // Combine transmittance instead of adding opacities and clipping to a wall.
    return 1.0 - (1.0 - distF) * (1.0 - groundF);
}

vec3 yonderFog(vec3 col, vec3 fogColour, vec4 fogParams, float dist, vec3 worldPos, vec3 camPos)
{
    return mix(col, fogColour, yonderFogAmount(fogParams, dist, worldPos, camPos));
}

#endif
