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

vec3 splatAlbedo(sampler2D tex, vec2 uvA, vec2 uvB)
{
    return mix(texture2D(tex, uvA).rgb, texture2D(tex, uvB).rgb, 0.38);
}

vec3 triplanarAlbedo(sampler2D tex, vec3 wp, vec3 n)
{
    vec3 an = abs(n);
    an = pow(an, vec3(3.6));
    an /= max(an.x + an.y + an.z, 1e-4);
    vec3 cx = splatAlbedo(tex, wp.zy * 0.35, wp.zy * 0.16 + vec2(17.3, 9.1));
    vec3 cy = splatAlbedo(tex, wp.xz * 0.35, wp.xz * 0.16 + vec2(17.3, 9.1));
    vec3 cz = splatAlbedo(tex, wp.xy * 0.35, wp.xy * 0.16 + vec2(17.3, 9.1));
    return cx * an.x + cy * an.y + cz * an.z;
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

    vec2 uvA = oWorldPos.xz * 0.35;
    vec2 uvB = oWorldPos.xz * 0.16 + vec2(17.3, 9.1);
    vec3 flatA =
        splatAlbedo(grassMap, uvA, uvB) * w.r +
        splatAlbedo(dirtMap, uvA, uvB) * w.g +
        splatAlbedo(sandMap, uvA, uvB) * w.b +
        splatAlbedo(peatMap, uvA, uvB) * w.a +
        splatAlbedo(rockMap, uvA, uvB) * rock;
    vec3 tri =
        triplanarAlbedo(grassMap, oWorldPos, ng) * w.r +
        triplanarAlbedo(dirtMap, oWorldPos, ng) * w.g +
        triplanarAlbedo(sandMap, oWorldPos, ng) * w.b +
        triplanarAlbedo(peatMap, oWorldPos, ng) * w.a +
        triplanarAlbedo(rockMap, oWorldPos, ng) * rock;
    float steep = clamp((1.0 - ng.y - 0.28) / 0.42, 0.0, 1.0);
    vec3 albedo = mix(flatA, tri, steep);

    vec3 packed =
        texture2D(grassPbr, uvA).rgb * w.r +
        texture2D(dirtPbr, uvA).rgb * w.g +
        texture2D(sandPbr, uvA).rgb * w.b +
        texture2D(peatPbr, uvA).rgb * w.a +
        texture2D(rockPbr, uvA).rgb * rock;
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
