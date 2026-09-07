#include <OgreUnifiedShader.h>

SAMPLER2D(scene, 0);

MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD0)
MAIN_DECLARATION
{
    vec3 c = texture2D(scene, oUv).rgb;
    float lum = dot(c, vec3(0.2126, 0.7152, 0.0722));
    vec3 bright = max(c - vec3(1.05, 1.05, 1.05), vec3(0.0, 0.0, 0.0));
    bright += c * smoothstep(0.85, 1.6, lum) * 0.35;
    gl_FragColor = vec4(bright, 1.0);
}
