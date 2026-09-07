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
    if (samp.a < 0.30) discard;
    // A rounded crown receives light across its volume instead of exposing
    // the flat card normal. Fine needle colour must not become a bump map.
    vec3 facing = normalize(oNormal);
    vec3 right = vec3(facing.z, 0.0, -facing.x);
    float side = (oUv.x * 2.0 - 1.0) * 0.85;
    vec3 n = normalize(right * side + facing * sqrt(max(0.0, 1.0 - side * side)) +
                       vec3(0.0, 0.45, 0.0));
    vec3 V = cameraPosition.xyz - oWorldPos;
    float shadow = sampleFocusedShadow(oShadowPos);
    vec3 col = yonderLight(samp.rgb, n, V, lightPos.xyz, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, 0.9, shadow);
    float backlight = pow(max(dot(-normalize(lightPos.xyz), normalize(V)), 0.0), 2.0);
    col += samp.rgb * lightDiffuse.rgb * backlight * 0.14 * shadow;
    col = yonderFog(col, fogColour.rgb, fogParams, length(V), oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col, 1.0);
}
