#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 cameraPosition;
    uniform vec4 lightPos;
    uniform vec4 lightDiffuse;
    uniform vec4 ambient;
    uniform vec4 fogColour;
    uniform vec4 fogParams;
    uniform float shadowStrength;
)

SAMPLER2D(tex, 0);
SAMPLER2D(shadowMap, 1);

#include "shadow.inc"

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec4 samp = texture2D(tex, oUv);
    if (samp.a < 0.47)
        discard;

    vec3 n = normalize(oNormal);
    vec3 L = normalize(lightPos.xyz);
    vec3 albedo = samp.rgb;

    float wrap = 0.32;
    float ndl = clamp((abs(dot(n, L)) + wrap) / (1.0 + wrap), 0.0, 1.0);
    float hemi = n.y * 0.5 + 0.5;
    vec3 amb = mix(ambient.rgb * 0.55, ambient.rgb * 1.25, hemi);
    float shadow = sampleFocusedShadow(oShadowPos);

    vec3 col = albedo * (amb + lightDiffuse.rgb * ndl * shadow);
    float dist = length(cameraPosition.xyz - oWorldPos);
    float fogF = 1.0 - exp(-dist * dist * fogParams.x * fogParams.x);
    col = mix(col, fogColour.rgb, clamp(fogF, 0.0, 1.0));
    gl_FragColor = vec4(col, 1.0);
}
