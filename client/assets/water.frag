#include <OgreUnifiedShader.h>

#if defined(OGRE_HLSL)
#define fwidth(x) (abs(dFdx(x)) + abs(dFdy(x)))
#endif

OGRE_UNIFORMS(
    uniform vec4 cameraPosition;
    uniform vec4 lightPos;
    uniform vec4 lightDiffuse;
    uniform vec4 ambient;
    uniform vec4 fogColour;
    uniform vec4 fogParams;
    uniform float time;
    uniform float shadowStrength;
)

SAMPLER2D(shadowMap, 0);

#include "shadow.inc"

void addWave(inout vec3 n, vec2 xz, vec2 d, float freq, float slope, float speed, float t)
{
    float phase = dot(xz, d) * freq + t * speed;
    // Drop the wave once it oscillates more than about a pixel, so the horizon
    // does not moiré. exp(-w^2) is a cheap gaussian sinc stand-in.
    float w = fwidth(phase);
    slope *= exp(-w * w * 1.8);
    n.x -= d.x * slope * cos(phase);
    n.z -= d.y * slope * cos(phase);
}

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(float oDepth, TEXCOORD1)
IN(vec4 oShadowPos, TEXCOORD2)
MAIN_DECLARATION
{
    vec2 xz = oWorldPos.xz;
    float dist = length(cameraPosition.xyz - oWorldPos);
    float far = smoothstep(55.0, 260.0, dist);
    // Horizontal water plane: camera above/below is the facing test. Do not add
    // SV_IsFrontFace before MAIN_DECLARATION — D3D11 then emits it before
    // SV_Position and rejects the signature (X4576).
    bool facingFront = cameraPosition.y >= oWorldPos.y;

    vec3 n = vec3(0.0, 1.0, 0.0);
    addWave(n, xz, vec2(0.96, 0.28), 0.22, 0.040, 1.15, time);
    addWave(n, xz, vec2(-0.64, 0.77), 0.31, 0.037, 0.92, time);
    addWave(n, xz, vec2(0.22, -0.98), 0.58, 0.032, 1.45, time);
    addWave(n, xz, vec2(-0.55, -0.84), 1.05, 0.028, 1.80, time);
    n = normalize(mix(n, vec3(0.0, 1.0, 0.0), far * 0.82));
    if (!facingFront)
        n = -n;

    vec3 V = normalize(cameraPosition.xyz - oWorldPos);
    float ndv = max(dot(n, V), 0.0);
    float fres = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);

    vec3 L = normalize(lightPos.xyz);
    vec3 H = normalize(L + V);
    float ndl = max(dot(n, L), 0.0);
    float ndh = max(dot(n, H), 0.0);
    float specPow = mix(90.0, 16.0, far);
    float spec = pow(ndh, specPow) * mix(1.0, 0.12, far);
    spec *= exp(-pow(fwidth(ndh) * 10.0, 2.0));
    float glitter = pow(ndh, 10.0) * (1.0 - far);

    float depth = max(oDepth, 0.0);
    float shallow = exp(-depth * 0.22);
    vec3 deepCol = vec3(0.02, 0.09, 0.16);
    vec3 midCol = vec3(0.04, 0.28, 0.38);
    vec3 shoreCol = vec3(0.18, 0.52, 0.48);
    vec3 albedo = mix(deepCol, mix(midCol, shoreCol, shallow), clamp(shallow * 1.4, 0.0, 1.0));

    vec3 R = reflect(-V, n);
    float skyT = pow(clamp(R.y * 0.5 + 0.5, 0.0, 1.0), 0.45);
    // Reflect the current horizon, not a fixed daytime sky — otherwise water
    // keeps a noon-blue sheet after the sun has gone.
    vec3 skyCol = fogColour.rgb * mix(vec3(0.50, 0.58, 0.68), vec3(1.06, 1.10, 1.16), skyT);
    skyCol += lightDiffuse.rgb * (0.16 * skyT);

    float shadow = sampleFocusedShadow(oShadowPos);
    vec3 col = albedo * (ambient.rgb * 0.55 + lightDiffuse.rgb * ndl * 0.35 * shadow);
    col = mix(col, skyCol, fres * 0.72);
    col += lightDiffuse.rgb * (spec * 1.15 + glitter * 0.10) * shadow;

    float foamPhase = dot(xz, vec2(0.22, -0.98)) * 0.93 + time * 2.3;
    float foam = smoothstep(1.35, 0.12, depth);
    foam *= 0.55 + 0.45 * sin(foamPhase) * exp(-pow(fwidth(foamPhase) * 1.35, 2.0));
    foam *= 1.0 - far;
    vec3 foamCol = vec3(0.82, 0.90, 0.93) *
        clamp(ambient.rgb * 2.2 + lightDiffuse.rgb, 0.0, 1.0);
    col = mix(col, foamCol, foam * 0.55);

    float alpha = mix(0.88, 0.38, shallow);
    alpha = mix(alpha, 0.96, fres);
    alpha = max(alpha, foam * 0.4);
    if (!facingFront)
        alpha = mix(0.78, 0.96, 1.0 - ndv);

    float fogF = 1.0 - exp(-dist * dist * fogParams.x * fogParams.x);
    col = mix(col, fogColour.rgb, clamp(fogF, 0.0, 1.0));
    alpha = mix(alpha, 1.0, clamp(fogF, 0.0, 1.0) * 0.65);

    gl_FragColor = vec4(col, alpha);
}
