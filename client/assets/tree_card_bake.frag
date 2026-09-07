#include <OgreUnifiedShader.h>
SAMPLER2D(tex, 0);
MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD2)
MAIN_DECLARATION
{
    vec4 colour = texture2D(tex, oUv);
    if (colour.a < 0.30) discard;
    gl_FragColor = vec4(colour.rgb, 1.0);
}
