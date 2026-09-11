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
    uniform float mineLight;
)

SAMPLER2D(tex, 0);
SAMPLER2D(normalMap, 1);
SAMPLER2D(shadowMap, 2);

#include "shadow.inc"
#include "lighting.inc"

vec3 treeMappedNormal(vec3 worldPos, vec2 uv, vec3 geomNormal, vec3 packedSample)
{
    vec3 dpdx = dFdx(worldPos);
    vec3 dpdy = dFdy(worldPos);
    vec2 duvdx = dFdx(uv);
    vec2 duvdy = dFdy(uv);
    vec3 t = dpdx * duvdy.y - dpdy * duvdx.y;
    vec3 b = dpdy * duvdx.x - dpdx * duvdy.x;
    float valid = step(1e-8, dot(t, t) * dot(b, b));
    t = normalize(mix(vec3(1.0, 0.0, 0.0), t, valid));
    b = normalize(mix(vec3(0.0, 0.0, 1.0), b, valid));
    vec3 n = packedSample * 2.0 - 1.0;
    n.xy *= 1.55;
    n = normalize(n);
    return normalize(t * n.x + b * n.y + normalize(geomNormal) * n.z);
}

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec4 samp = texture2D(tex, oUv);
    if (samp.a < 0.30)
        discard;

    vec3 albedo = samp.rgb;
    vec3 n = treeMappedNormal(oWorldPos, oUv, oNormal, texture2D(normalMap, oUv).rgb);
    vec3 V = cameraPosition.xyz - oWorldPos;
    vec3 L = lightPos.xyz;
    float shadow = sampleFocusedShadow(oShadowPos);
    vec3 col = yonderLight(albedo, n, V, L, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, 0.76, shadow);
    col = mineLight > 0.0 ? albedo * max(mineAmbient, 0.003) * (0.75 + 0.25 * abs(n.y)) : col;
    col += yonderLocalLight(albedo, n, V, oWorldPos, 0.76, 0.0, mineLight);
    if (mineLight <= 0.0)
        col = yonderFog(col, fogColour.rgb, fogParams, length(V), oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col, 1.0);
}
