#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 pixelSize;
)

SAMPLER2D(depthMap, 0);

MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD0)
MAIN_DECLARATION
{
    vec2 texel = pixelSize.xy;
    float z = texture2D(depthMap, oUv).r;
    vec2 k[8];
    k[0] = vec2( 1.0,  0.0);
    k[1] = vec2(-1.0,  0.0);
    k[2] = vec2( 0.0,  1.0);
    k[3] = vec2( 0.0, -1.0);
    k[4] = vec2( 0.71,  0.71);
    k[5] = vec2(-0.71,  0.71);
    k[6] = vec2( 0.71, -0.71);
    k[7] = vec2(-0.71, -0.71);
    float occ = 0.0;
    float radius = 2.6;
    for (int i = 0; i < 8; ++i)
    {
        float zs = texture2D(depthMap, oUv + k[i] * texel * radius).r;
        float dz = abs(z - zs);
        float range = 1.0 - smoothstep(0.0, 0.035, dz);
#if defined(OGRE_REVERSED_Z)
        occ += step(z, zs) * range;
#else
        occ += step(zs, z) * range;
#endif
    }
    float ao = 1.0 - (occ / 8.0) * 0.72;
    ao = mix(ao, 1.0, smoothstep(0.92, 1.0, z) * 0.85);
    gl_FragColor = vec4(ao, ao, ao, 1.0);
}
