#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 blurDir;
)

SAMPLER2D(src, 0);

MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD0)
MAIN_DECLARATION
{
    vec2 d = blurDir.xy;
    vec3 c = texture2D(src, oUv).rgb * 0.227027;
    c += texture2D(src, oUv + d * 1.384615).rgb * 0.316216;
    c += texture2D(src, oUv - d * 1.384615).rgb * 0.316216;
    c += texture2D(src, oUv + d * 3.230769).rgb * 0.070270;
    c += texture2D(src, oUv - d * 3.230769).rgb * 0.070270;
    gl_FragColor = vec4(c, 1.0);
}
