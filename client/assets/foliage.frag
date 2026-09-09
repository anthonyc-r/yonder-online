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
    uniform float shadowStrength;
)

SAMPLER2D(shadowMap, 0);

#include "shadow.inc"
#include "lighting.inc"

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
IN(vec4 oTint, TEXCOORD4)
IN(vec2 oBlade, TEXCOORD5)
MAIN_DECLARATION
{
    float dist = length(cameraPosition.xyz - oWorldPos);
    float fade = 1.0 - smoothstep(22.0, 34.0, dist);
    // Fade complete blades rather than thinning their silhouettes.
    float cardNoise = fract(sin(oBlade.y * 12.9898) * 43758.5453);
    if (fade < cardNoise)
        discard;

    vec3 V = cameraPosition.xyz - oWorldPos;
    vec3 n = normalize(oNormal);
    n.y = abs(n.y);
    if (dot(n.xz, V.xz) < 0.0)
        n.xz = -n.xz;
    n = normalize(n);
    vec3 L = lightPos.xyz;
    float shadow = mix(1.0, sampleFocusedShadow(oShadowPos), 0.55);
    float rootAo = mix(0.58, 1.0, smoothstep(0.0, 0.42, oBlade.x));
    float tipWarmth = smoothstep(0.55, 1.0, oBlade.x);
    float centreLight = 0.88 + 0.12 * (1.0 - abs(oUv.x * 2.0 - 1.0));
    vec3 albedo = oTint.rgb * rootAo * centreLight;
    albedo *= mix(vec3_splat(1.0), vec3(1.08, 1.035, 0.82), tipWarmth * 0.22);
    vec3 col = yonderLight(albedo, n, V, L, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, 0.78, shadow);
    // Thin leaves transmit warm sunlight when viewed against the light.
    vec3 Ln = normalize(L);
    vec3 Vn = normalize(V);
    float transmission = pow(max(dot(-Ln, Vn), 0.0), 2.2) *
                         (0.35 + 0.65 * (1.0 - abs(dot(n, Ln))));
    col += albedo * lightDiffuse.rgb * transmission * 0.34 * shadow;
    float rim = pow(1.0 - abs(dot(n, Vn)), 3.0);
    col += skyUp.rgb * albedo * rim * 0.08;
    col += yonderLocalLight(albedo, n, V, oWorldPos, 0.78, 0.0, 0.0);
    col = yonderFog(col, fogColour.rgb, fogParams, dist, oWorldPos, cameraPosition.xyz);
    gl_FragColor = vec4(col, 1.0);
}
