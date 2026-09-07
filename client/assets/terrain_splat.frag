#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 cameraPosition;
    uniform vec4 lightPos;
    uniform vec4 lightDiffuse;
    uniform vec4 ambient;
    uniform vec4 fogColour;
    uniform vec4 fogParams;
    uniform vec4 skyUp;
    uniform vec4 skyDown;
    uniform float shadowStrength;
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

void addLayer(sampler2D tex, sampler2D pbr, float weight, vec3 wp, vec3 dx, vec3 dy,
              vec3 projection, inout vec3 albedo, inout vec3 packed)
{
    if (weight <= 0.0) return;
    vec3 col = splatAlbedo(tex, wp.xz, dx.xz, dy.xz) * projection.y;
    if (projection.x > 0.0)
        col += splatAlbedo(tex, wp.zy, dx.zy, dy.zy) * projection.x;
    if (projection.z > 0.0)
        col += splatAlbedo(tex, wp.xy, dx.xy, dy.xy) * projection.z;
    albedo += col * weight;
    packed += sampleGrad(pbr, wp.xz * 0.35, dx.xz * 0.35, dy.xz * 0.35) * weight;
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
    vec3 projection = pow(abs(ng), vec3(3.6));
    projection /= max(projection.x + projection.y + projection.z, 1e-4);
    projection = mix(vec3(0.0, 1.0, 0.0), projection, steep);
    vec3 dx = dFdx(oWorldPos);
    vec3 dy = dFdy(oWorldPos);
    vec3 albedo = vec3(0.0, 0.0, 0.0);
    vec3 packed = vec3(0.0, 0.0, 0.0);
    addLayer(grassMap, grassPbr, w.r, oWorldPos, dx, dy, projection, albedo, packed);
    addLayer(dirtMap, dirtPbr, w.g, oWorldPos, dx, dy, projection, albedo, packed);
    addLayer(sandMap, sandPbr, w.b, oWorldPos, dx, dy, projection, albedo, packed);
    addLayer(peatMap, peatPbr, w.a, oWorldPos, dx, dy, projection, albedo, packed);
    addLayer(rockMap, rockPbr, rock, oWorldPos, dx, dy, projection, albedo, packed);
    vec2 detailN = (packed.xy * 2.0 - 1.0) * 1.45;
    packed.xy = clamp(detailN * 0.5 + 0.5, 0.0, 1.0);
    float rough = packed.b;
    vec3 n = yonderApplyPbrNormal(ng, packed);
    n = normalize(mix(n, yonderPerturbNormal(n, albedo), 0.42));
    vec3 V = cameraPosition.xyz - oWorldPos;
    vec3 L = lightPos.xyz;
    float shadow = sampleFocusedShadow(oShadowPos);
    vec3 col = yonderLight(albedo, n, V, L, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, rough, shadow);
    col = yonderFog(col, fogColour.rgb, fogParams, length(V), oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col, 1.0);
}
