#include <OgreUnifiedShader.h>

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
OUT(vec2 oUv, TEXCOORD0)
MAIN_DECLARATION
{
    // Rectangle2D is already NDC xy. Derive UVs from position so we do not
    // depend on a TEXCOORD attribute location. V is flipped to match Ogre's
    // default Rectangle2D layout (top-left is uv 0,0).
    gl_Position = vec4(vertex.xy, 0.0, 1.0);
    oUv = vertex.xy * vec2(0.5, -0.5) + vec2(0.5, 0.5);
}
