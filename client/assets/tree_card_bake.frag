#include <OgreUnifiedShader.h>
SAMPLER2D(tex, 0);
MAIN_PARAMETERS
// Match terrain.vert's complete output order, even for unused inputs: D3D11
// links registers, so declaring UVs alone reads the world-position register.
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec4 colour = texture2D(tex, oUv);
    if (colour.a < 0.30) discard;
    gl_FragColor = vec4(colour.rgb, 1.0);
}
