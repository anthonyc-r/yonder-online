#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform mat4 worldViewProj;
    uniform mat4 world;
    uniform mat4 texViewProj;
    uniform vec4 cameraPosition;
)

MAIN_PARAMETERS
IN(vec4 vertex, POSITION)
IN(vec2 uv0, TEXCOORD0)
IN(vec3 uv1, TEXCOORD1)
OUT(vec3 oWorldPos, TEXCOORD0)
OUT(vec3 oNormal, TEXCOORD1)
OUT(vec2 oUv, TEXCOORD2)
OUT(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec3 cardCentre = uv1;
    // Rotate about the trunk, independently for the main and reflection cameras.
    vec2 facing = cameraPosition.xz - mul(world, vec4(cardCentre, 1.0)).xz;
    facing = dot(facing, facing) > 1e-6 ? normalize(facing) : vec2(0.0, 1.0);
    vec3 right = vec3(facing.y, 0.0, -facing.x);
    vec3 p = cardCentre + right * (vertex.x - cardCentre.x);
    p.y = vertex.y;
    gl_Position = mul(worldViewProj, vec4(p, 1.0));
    oWorldPos = mul(world, vec4(p, 1.0)).xyz;
    oNormal = vec3(facing.x, 0.0, facing.y);
    oUv = uv0;
    oShadowPos = mul(texViewProj, vec4(oWorldPos, 1.0));
}
