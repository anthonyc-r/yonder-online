#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform mat4 worldViewProj;
    uniform mat4 world;
)

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec3 normal, NORMAL)
IN(vec2 uv0, TEXCOORD0)
OUT(vec3 oWorldPos, TEXCOORD0)
OUT(vec3 oNormal, TEXCOORD1)
OUT(vec2 oUv, TEXCOORD2)
MAIN_DECLARATION
{
    gl_Position = mul(worldViewProj, vertex);
    oWorldPos = mul(world, vertex).xyz;
    oNormal = mul(world, vec4(normal, 0.0)).xyz;
    oUv = uv0;
}
