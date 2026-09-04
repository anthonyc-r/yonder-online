#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform mat4 worldViewProj;
    uniform mat4 world;
)

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec2 uv0, TEXCOORD0)
OUT(vec3 oWorldPos, TEXCOORD0)
OUT(float oDepth, TEXCOORD1)
MAIN_DECLARATION
{
    gl_Position = mul(worldViewProj, vertex);
    oWorldPos = mul(world, vertex).xyz;
    oDepth = uv0.x;
}
