#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform mat4 worldViewProj;
    uniform mat4 world;
    uniform mat4 texViewProj;
)

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec2 uv0, TEXCOORD0)
OUT(vec3 oWorldPos, TEXCOORD0)
OUT(float oDepth, TEXCOORD1)
OUT(vec4 oShadowPos, TEXCOORD2)
MAIN_DECLARATION
{
    gl_Position = mul(worldViewProj, vertex);
    oWorldPos = mul(world, vertex).xyz;
    oDepth = uv0.x;
    oShadowPos = mul(texViewProj, vec4(oWorldPos, 1.0));
}
