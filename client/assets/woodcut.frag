#include <OgreUnifiedShader.h>
#if defined(OGRE_HLSL)
#define fwidth(x) (abs(dFdx(x)) + abs(dFdy(x)))
#endif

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
    uniform vec4 surfaceDiffuse;
    uniform float shadowStrength;
    uniform float roughness;
    uniform float mineLight;
)

SAMPLER2D(shadowMap, 0);

#include "shadow.inc"
#include "lighting.inc"

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    float radius=length(oUv+vec2(0.035,-0.025));
    float phase=radius*95.0+sin(oUv.x*13.0)*0.8+sin(oUv.y*19.0)*0.45;
    float rings=cos(phase)*exp(-pow(fwidth(phase),2.0));
    float grain=0.5+0.5*sin(oUv.x*110.0+oUv.y*83.0);
    vec3 albedo=mix(vec3(.42,.24,.10),vec3(.76,.53,.29),.55+.2*rings+.05*grain);
    albedo=mix(albedo,vec3(.24,.13,.055),smoothstep(.88,1.02,radius)*.7);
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
