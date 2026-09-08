#include <OgreUnifiedShader.h>

SAMPLER2D(tex, 0);
MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD2)
MAIN_DECLARATION
{
    if (texture2D(tex, oUv).a < 0.30) discard;
    gl_FragColor = vec4_splat(1.0);
}
