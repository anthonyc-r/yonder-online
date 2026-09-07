#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform mat4 worldViewProj;
    uniform mat4 world;
    uniform mat4 texViewProj;
)

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec3 normal, NORMAL)
IN(vec4 colour, COLOR)
OUT(vec3 oWorldPos, TEXCOORD0)
OUT(vec3 oNormal, TEXCOORD1)
OUT(vec4 oWeights, TEXCOORD2)
OUT(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    gl_Position = mul(worldViewProj, vertex);
    oWorldPos = mul(world, vertex).xyz;
    oNormal = mul(world, vec4(normal, 0.0)).xyz;
    oWeights = colour;
    oShadowPos = mul(texViewProj, vec4(oWorldPos, 1.0));
}
