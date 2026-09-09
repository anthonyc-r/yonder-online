#include <OgreUnifiedShader.h>

SAMPLER2D(scene, 0);
MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD0)
MAIN_DECLARATION
{
    gl_FragColor = texture2D(scene, oUv);
}
