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
    // Keep the proxy surface vertical, as on the mesh trunk. Tilting the whole
    // card skyward adds sunlight and sky ambient to shaded bark at the LOD swap.
    // Fine needle colour must not become a bump map.
    vec3 facing = normalize(oNormal);
    vec3 right = vec3(facing.z, 0.0, -facing.x);
    float side = (oUv.x * 2.0 - 1.0) * 0.85;
    vec3 n = normalize(right * side + facing * sqrt(max(0.0, 1.0 - side * side)));
    vec3 V = cameraPosition.xyz - oWorldPos;
    float shadow = sampleFocusedShadow(oShadowPos);
    vec3 col = yonderLight(samp.rgb, n, V, lightPos.xyz, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, 0.76, shadow);
    col += yonderLocalLight(samp.rgb, n, V, oWorldPos, 0.76, 0.0, 0.0);
    col = yonderFog(col, fogColour.rgb, fogParams, length(V), oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col, 1.0);
}
