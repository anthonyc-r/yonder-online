#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform mat4 worldViewProj;
    uniform mat4 world;
    uniform mat4 texViewProj;
    uniform float time;
)

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec3 normal, NORMAL)
IN(vec4 colour, COLOR)
IN(vec2 uv0, TEXCOORD0)
IN(vec2 bladeData, TEXCOORD1)
OUT(vec3 oWorldPos, TEXCOORD0)
OUT(vec3 oNormal, TEXCOORD1)
OUT(vec2 oUv, TEXCOORD2)
OUT(vec4 oShadowPos, TEXCOORD3)
OUT(vec4 oTint, TEXCOORD4)
OUT(vec2 oBlade, TEXCOORD5)
MAIN_DECLARATION
{
    vec4 wp = mul(world, vertex);
    float gust = sin(time * 1.05 + wp.x * 0.24 + wp.z * 0.19)
               + 0.42 * sin(time * 1.73 + wp.x * 0.57 - wp.z * 0.41 + bladeData.y);
    float bend = bladeData.x * bladeData.x * (0.052 + gust * 0.034);
    vec2 windDir = normalize(vec2(0.82, 0.57) +
                             vec2(sin(bladeData.y), cos(bladeData.y)) * 0.18);
    wp.xz += windDir * bend;
    gl_Position = mul(worldViewProj, wp);
    oWorldPos = wp.xyz;
    oNormal = mul(world, vec4(normal, 0.0)).xyz;
    oUv = uv0;
    oTint = colour;
    oBlade = bladeData;
    oShadowPos = mul(texViewProj, vec4(oWorldPos, 1.0));
}
