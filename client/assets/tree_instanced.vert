#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform mat4 viewProj;
    uniform mat4 texViewProj;
)

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec3 normal, NORMAL)
IN(vec2 uv0, TEXCOORD0)
IN(vec4 uv1, TEXCOORD1)
IN(vec4 uv2, TEXCOORD2)
IN(vec4 uv3, TEXCOORD3)
OUT(vec3 oWorldPos, TEXCOORD0)
OUT(vec3 oNormal, TEXCOORD1)
OUT(vec2 oUv, TEXCOORD2)
OUT(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    // Ogre HWInstancingBasic supplies three rows of a world transform.
    oWorldPos = vec3(dot(uv1, vertex), dot(uv2, vertex), dot(uv3, vertex));
    oNormal = vec3(dot(uv1.xyz, normal), dot(uv2.xyz, normal), dot(uv3.xyz, normal));
    oUv = uv0;
    gl_Position = mul(viewProj, vec4(oWorldPos, 1.0));
    oShadowPos = mul(texViewProj, vec4(oWorldPos, 1.0));
}
