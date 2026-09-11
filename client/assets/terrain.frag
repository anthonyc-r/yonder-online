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
)

SAMPLER2D(tex, 0);
SAMPLER2D(pbr, 1);
SAMPLER2D(shadowMap, 2);

#include "shadow.inc"
#include "lighting.inc"

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec2 uv = oWorldPos.xz * 0.35;
    vec3 albedo = texture2D(tex, uv).rgb;
    vec3 packedSample = texture2D(pbr, uv).rgb;
    vec3 n = yonderApplyPbrNormal(oNormal, packedSample);
    n = yonderPerturbNormal(n, albedo);
    vec3 V = cameraPosition.xyz - oWorldPos;
    vec3 L = lightPos.xyz;
    float shadow = sampleFocusedShadow(oShadowPos);
    vec3 col = yonderLight(albedo, n, V, L, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, packedSample.b, shadow);
    col += yonderLocalLight(albedo, n, V, oWorldPos, packedSample.b, 0.0, 0.0);
    col = yonderFog(col, fogColour.rgb, fogParams, length(V), oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col, 1.0);
}
