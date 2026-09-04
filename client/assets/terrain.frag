#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 cameraPosition;
    uniform vec4 lightPos;
    uniform vec4 lightDiffuse;
    uniform sampler2D tex;
)

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
MAIN_DECLARATION
{
    vec3 n = normalize(oNormal);
    vec3 V = normalize(cameraPosition.xyz - oWorldPos);
    vec3 L = normalize(lightPos.xyz);
    vec3 albedo = texture2D(tex, oUv).rgb;

    float wrap = 0.32;
    float ndl = clamp((dot(n, L) + wrap) / (1.0 + wrap), 0.0, 1.0);
    float hemi = n.y * 0.5 + 0.5;
    vec3 ambient = mix(vec3(0.16, 0.14, 0.11), vec3(0.46, 0.58, 0.74), hemi);
    float fres = pow(1.0 - max(dot(n, V), 0.0), 5.0) * 0.16;

    vec3 col = albedo * (ambient + lightDiffuse.rgb * ndl);
    col += vec3(0.50, 0.62, 0.78) * fres;
    gl_FragColor = vec4(col, 1.0);
}
