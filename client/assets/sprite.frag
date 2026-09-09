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
    uniform float roughness;
)

SAMPLER2D(tex, 0);
SAMPLER2D(shadowMap, 1);

#include "shadow.inc"
#include "lighting.inc"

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
    vec3 n = yonderPerturbNormal(normalize(oNormal), albedo);
    vec3 V = cameraPosition.xyz - oWorldPos;
    vec3 L = lightPos.xyz;
    float shadow = sampleFocusedShadow(oShadowPos);
    vec3 col = yonderLight(albedo, n, V, L, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, roughness, shadow);
    col = mineLight > 0.0 ? albedo * max(mineAmbient, 0.003) * (0.75 + 0.25 * abs(n.y)) : col;
    col += yonderLocalLight(albedo, n, V, oWorldPos, roughness, 0.0, mineLight);
    if (mineLight <= 0.0)
        col = yonderFog(col, fogColour.rgb, fogParams, length(V), oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col, 1.0);
}
