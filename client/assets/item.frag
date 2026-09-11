#include <OgreUnifiedShader.h>

#include "local_lights.inc"

OGRE_UNIFORMS(
    YONDER_LOCAL_LIGHT_UNIFORMS
    uniform vec4 cameraPosition;
    uniform vec4 lightPos;
    uniform vec4 lightDiffuse;
    uniform vec4 ambient;
    uniform vec4 fogColour;
    uniform vec4 fogParams;
    uniform vec4 skyUp;
    uniform vec4 skyDown;
    uniform vec4 surfaceDiffuse;
    uniform vec4 metalTint;
    uniform vec4 albedoTint;
    uniform float shadowStrength;
    uniform float mineLight;
    uniform float roughness;
    uniform float metallicFactor;
    uniform float normalScale;
)
SAMPLER2D(tex, 0);
SAMPLER2D(normalMap, 1);
SAMPLER2D(ormMap, 2);
SAMPLER2D(shadowMap, 3);
#include "shadow.inc"
#include "lighting.inc"

vec3 itemNormal(vec3 p, vec2 uv, vec3 normal, vec3 packedSample)
{
#if defined(OGRE_HLSL)
    vec3 px = ddx(p), py = ddy(p);
    vec2 ux = ddx(uv), uy = ddy(uv);
#else
    vec3 px = dFdx(p), py = dFdy(p);
    vec2 ux = dFdx(uv), uy = dFdy(uv);
#endif
    vec3 n = normalize(normal);
    float det = ux.x * uy.y - ux.y * uy.x;
    if (abs(det) < 1e-10) return n;
    vec3 t = (px * uy.y - py * ux.y) / det;
    vec3 b = (py * ux.x - px * uy.x) / det;
    t -= n * dot(n,t);
    if (dot(t,t) < 1e-10) return n;
    t = normalize(t);
    b = normalize(cross(n,t)) * (dot(cross(n,t),b) < 0.0 ? -1.0 : 1.0);
    vec3 mapped = packedSample * 2.0 - 1.0;
    mapped.xy *= normalScale;
    return normalize(t * mapped.x + b * mapped.y + n * mapped.z);
}

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec4 samp = texture2D(tex,oUv);
    if (samp.a < 0.30) discard;
    vec3 orm = texture2D(ormMap,oUv).rgb;
    float metal = clamp(orm.b * metallicFactor,0.0,1.0);
    float rough = clamp(orm.g * roughness,0.08,1.0);
    vec3 albedo = samp.rgb * albedoTint.rgb * surfaceDiffuse.rgb * mix(vec3(1.0,1.0,1.0),metalTint.rgb,metal);
    vec3 n = itemNormal(oWorldPos,oUv,oNormal,texture2D(normalMap,oUv).rgb);
    vec3 V = cameraPosition.xyz-oWorldPos;
    vec3 v = normalize(V), l = normalize(lightPos.xyz), h = normalize(v+l);
    float ndl = max(dot(n,l),0.0), ndv = max(dot(n,v),0.0);
    vec3 F = yonderF_Schlick(max(dot(v,h),0.0),mix(vec3(.04,.04,.04),albedo,metal));
    float D = yonderD_GGX(max(dot(n,h),0.0),rough);
    float G = yonderG_Schlick(ndl,rough)*yonderG_Schlick(ndv,rough);
    vec3 spec = D*G*F/max(4.0*ndv*ndl,1e-4);
    vec3 direct = (albedo*(1.0-metal)*(1.0-F)+spec*YONDER_PI)*lightDiffuse.rgb*ndl*sampleFocusedShadow(oShadowPos);
    vec3 sky = mix(skyDown.rgb,skyUp.rgb,n.y*.5+.5);
    vec3 indirect = albedo*mix(ambient.rgb,sky,.62)*(1.0-(1.0-abs(n.y))*.28);
    vec3 col = indirect + direct;
    col = mineLight > 0.0 ? albedo * max(mineAmbient, 0.003) * (0.75 + 0.25 * abs(n.y)) : col;
    col += yonderLocalLight(albedo, n, V, oWorldPos, rough, metal, mineLight);
    if (mineLight <= 0.0)
        col = yonderFog(col, fogColour.rgb, fogParams, length(V), oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col,1.0);
}
