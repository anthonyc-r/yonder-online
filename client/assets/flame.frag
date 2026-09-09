#include <OgreUnifiedShader.h>
MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD0)
IN(vec4 oColour, TEXCOORD1)
MAIN_DECLARATION
{
    // Analytic teardrop: an amber envelope and a small, hot cream core.
    // Additive, depth-tested quads need no texture fetches or particle simulation.
    float y=1.0-oUv.y;
    float width=max(0.035,0.36*pow(max(1.0-y,0.0),0.65));
    float x=(oUv.x-0.5)/width;
    float envelope=exp(-x*x*3.5)*smoothstep(0.0,0.14,y)*(1.0-smoothstep(0.65,1.0,y));
    float core=exp(-x*x*15.0)*smoothstep(0.0,0.12,y)*(1.0-smoothstep(0.15,0.62,y));
    vec3 flame=oColour.rgb*envelope*1.6+vec3(1.0,0.86,0.53)*core*2.5;
    gl_FragColor=vec4(flame*oColour.a,0.0);
}
