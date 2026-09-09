#include <OgreUnifiedShader.h>
OGRE_UNIFORMS(uniform mat4 worldViewProj;)
MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec4 colour, COLOR)
IN(vec2 uv0, TEXCOORD0)
OUT(vec2 oUv, TEXCOORD0)
OUT(vec4 oColour, TEXCOORD1)
MAIN_DECLARATION
{
    gl_Position=mul(worldViewProj,vertex);
    oUv=uv0;
    oColour=colour;
}
