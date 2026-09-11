#include <OgreUnifiedShader.h>

#include "local_lights.inc"

OGRE_UNIFORMS(
    YONDER_LOCAL_LIGHT_UNIFORMS
    uniform vec4 cameraPosition;
    uniform vec4 lightPos;
    uniform vec4 lightDiffuse;
    uniform vec4 ambient;
    uniform vec4 fogColour;
    uniform vec4 fogParams;
    uniform vec4 skyUp;
    uniform vec4 skyDown;
    uniform float shadowStrength;
    uniform vec4 forestGrid;
)

SAMPLER2D(grassMap, 0);
SAMPLER2D(dirtMap, 1);
SAMPLER2D(sandMap, 2);
SAMPLER2D(peatMap, 3);
SAMPLER2D(rockMap, 4);
SAMPLER2D(grassPbr, 5);
SAMPLER2D(dirtPbr, 6);
SAMPLER2D(sandPbr, 7);
SAMPLER2D(peatPbr, 8);
SAMPLER2D(rockPbr, 9);
SAMPLER2D(shadowMap, 10);
#ifdef YONDER_DISTANT_FOREST
SAMPLER2D(forestMap, 11);
#endif

#include "shadow.inc"
#include "lighting.inc"

// Derivatives are computed before material/slope branches so mip selection stays
// valid at blend boundaries on both GL and D3D11.
vec3 sampleGrad(sampler2D tex, vec2 uv, vec2 dx, vec2 dy)
{
#if defined(OGRE_HLSL)
    return tex2D(tex, uv, dx, dy).rgb;
#else
    return textureGrad(tex, uv, dx, dy).rgb;
#endif
}

vec3 splatAlbedo(sampler2D tex, vec2 p, vec2 dx, vec2 dy)
{
    return mix(sampleGrad(tex, p * 0.35, dx * 0.35, dy * 0.35),
               sampleGrad(tex, p * 0.16 + vec2(17.3, 9.1), dx * 0.16, dy * 0.16), 0.38);
}

// Smooth world-space variation survives texture minification. Unlike another
// enlarged grass texture, this gives hills patches of colour without giant blades.
float terrainHash(vec2 p)
{
    vec3 q = fract(vec3(p.x, p.y, p.x) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

float terrainNoise(vec2 p)
{
    vec2 cell = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(terrainHash(cell), terrainHash(cell + vec2(1.0, 0.0)), f.x),
               mix(terrainHash(cell + vec2(0.0, 1.0)), terrainHash(cell + vec2(1.0, 1.0)), f.x), f.y);
}

void addLayer(sampler2D tex, sampler2D pbr, float weight, vec3 wp, vec3 dx, vec3 dy,
              vec3 projection, inout vec3 albedo, inout vec3 packedSample)
{
    if (weight <= 0.0) return;
    vec3 col = splatAlbedo(tex, wp.xz, dx.xz, dy.xz) * projection.y;
    if (projection.x > 0.0)
        col += splatAlbedo(tex, wp.zy, dx.zy, dy.zy) * projection.x;
    if (projection.z > 0.0)
        col += splatAlbedo(tex, wp.xy, dx.xy, dy.xy) * projection.z;
    albedo += col * weight;
    packedSample += sampleGrad(pbr, wp.xz * 0.35, dx.xz * 0.35, dy.xz * 0.35) * weight;
}

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec4 oWeights, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec3 ng = normalize(oNormal);
    vec4 w = max(oWeights, vec4(0.0, 0.0, 0.0, 0.0));
    float rock = max(1.0 - (w.r + w.g + w.b + w.a), 0.0);
    float sum = w.r + w.g + w.b + w.a + rock;
    w /= max(sum, 1e-4);
    rock /= max(sum, 1e-4);

    float steep = clamp((1.0 - ng.y - 0.28) / 0.42, 0.0, 1.0);
    vec3 projection = pow(abs(ng), vec3_splat(3.6));
    projection /= max(projection.x + projection.y + projection.z, 1e-4);
    projection = mix(vec3(0.0, 1.0, 0.0), projection, steep);
    vec3 dx = dFdx(oWorldPos);
    vec3 dy = dFdy(oWorldPos);
    vec3 albedo = vec3(0.0, 0.0, 0.0);
    vec3 packedSample = vec3(0.0, 0.0, 0.0);
    addLayer(grassMap, grassPbr, w.r, oWorldPos, dx, dy, projection, albedo, packedSample);
    addLayer(dirtMap, dirtPbr, w.g, oWorldPos, dx, dy, projection, albedo, packedSample);
    addLayer(sandMap, sandPbr, w.b, oWorldPos, dx, dy, projection, albedo, packedSample);
    addLayer(peatMap, peatPbr, w.a, oWorldPos, dx, dy, projection, albedo, packedSample);
    addLayer(rockMap, rockPbr, rock, oWorldPos, dx, dy, projection, albedo, packedSample);
    vec3 V = cameraPosition.xyz - oWorldPos;
    float dist = length(V);
    float landscape = smoothstep(40.0, 220.0, dist);
    vec2 macroUV = oWorldPos.xz;
    float broad = terrainNoise(macroUV * 0.008);
    float patches = terrainNoise(macroUV * 0.027 + vec2(19.7, 5.3));
    float macro = clamp((broad * 0.65 + patches * 0.35 - 0.5) * 1.6 + 0.5, 0.0, 1.0);
    vec3 meadow = mix(vec3(0.72, 0.80, 0.65), vec3(1.48, 1.20, 0.95), macro);
    vec3 mineral = vec3_splat(mix(0.84, 1.12, macro));
    albedo *= mix(vec3_splat(1.0), mix(mineral, meadow, w.r), landscape);

    // Keep nearby ground intact; unresolved bump detail should become a rough
    // surface, rather than broad glossy highlights or screen-space ripples.
    float footprint = max(length(dx), length(dy));
    float detail = (1.0 - smoothstep(60.0, 320.0, dist)) *
                   (1.0 - smoothstep(0.35, 1.8, footprint));
    vec2 detailN = (packedSample.xy * 2.0 - 1.0) * 1.45 * detail;
    packedSample.xy = clamp(detailN * 0.5 + 0.5, 0.0, 1.0);
    float rough = mix(max(packedSample.b, 0.82), packedSample.b, detail);
    vec3 n = yonderApplyPbrNormal(ng, packedSample);
    n = normalize(mix(n, yonderPerturbNormal(n, albedo), 0.42 * detail));
    vec3 L = lightPos.xyz;
    float shadow = sampleFocusedShadow(oShadowPos);
#ifdef YONDER_DISTANT_FOREST
    // Occupancy is a cell-centred, mipmapped world-space field, independent of
    // the adaptive terrain vertices and the silhouette card budget. Keep the
    // near ground shader unchanged; only unloaded terrain represents a canopy.
    vec2 forestUV = vec2(oWorldPos.x, -oWorldPos.z) * forestGrid.xy;
    float cover = texture2D(forestMap, forestUV).r;
    cover *= smoothstep(80.0, 200.0, dist);
    cover *= smoothstep(forestGrid.z, forestGrid.z + 3.0, oWorldPos.y);
    float crownDetail = 1.0 - smoothstep(3.0, 14.0, footprint);
    float crowns = mix(0.5, terrainNoise(macroUV * 0.16), crownDetail);
    vec3 needles = mix(vec3(0.035, 0.065, 0.016), vec3(0.095, 0.145, 0.038),
                       crowns * 0.75 + broad * 0.25);
    // At a grazing angle the visible forest is mostly shaded crown sides.
    // Match the vertical tree cards, instead of lighting it like open grass.
    vec3 canopyNormal = normalize(mix(ng, normalize(vec3(V.x, 0.01, V.z)),
        (1.0 - abs(normalize(V).y)) * 0.75));
    albedo = mix(albedo, needles, cover);
    n = mix(n, canopyNormal, cover);
    rough = mix(rough, 0.95, cover);
#endif
    vec3 col = yonderLight(albedo, n, V, L, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, rough, shadow);
    col += yonderLocalLight(albedo, n, V, oWorldPos, rough, 0.0, 0.0);
    col = yonderFog(col, fogColour.rgb, fogParams, dist, oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col, 1.0);
}
