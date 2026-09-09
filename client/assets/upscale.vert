#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform mat4 worldViewProj;
)

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec2 uv0, TEXCOORD0)
OUT(vec2 oUv, TEXCOORD0)
MAIN_DECLARATION
{
    // Ogre supplies identity view/projection for the compositor rectangle,
    // including the render target convention on GL and D3D.
    gl_Position = mul(worldViewProj, vec4(vertex.xy, 0.0, 1.0));
    oUv = uv0;
}
