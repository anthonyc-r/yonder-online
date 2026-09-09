#include <OgreUnifiedShader.h>

#if defined(OGRE_HLSL)
#define fwidth(x) (abs(dFdx(x)) + abs(dFdy(x)))
#endif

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
    uniform float time;
    uniform float shadowStrength;
    uniform float reflectAmount;
)

SAMPLER2D(shadowMap, 0);
SAMPLER2D(reflectMap, 1);

#include "shadow.inc"
#include "lighting.inc"

void addWave(inout vec3 n, vec2 xz, vec2 d, float freq, float slope, float speed, float t)
{
    float phase = dot(xz, d) * freq + t * speed;
    float w = fwidth(phase);
    slope *= exp(-w * w * 1.8);
    n.x -= d.x * slope * cos(phase);
    n.z -= d.y * slope * cos(phase);
}

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(float oDepth, TEXCOORD1)
IN(vec4 oShadowPos, TEXCOORD2)
IN(vec4 oReflectPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec2 xz = oWorldPos.xz;
    float dist = length(cameraPosition.xyz - oWorldPos);
    float far = smoothstep(55.0, 260.0, dist);
    bool facingFront = cameraPosition.y >= oWorldPos.y;

    vec3 n = vec3(0.0, 1.0, 0.0);
    addWave(n, xz, vec2(0.96, 0.28), 0.22, 0.040, 1.15, time);
    addWave(n, xz, vec2(-0.64, 0.77), 0.31, 0.037, 0.92, time);
    addWave(n, xz, vec2(0.22, -0.98), 0.58, 0.032, 1.45, time);
    addWave(n, xz, vec2(-0.55, -0.84), 1.05, 0.028, 1.80, time);
    n = normalize(mix(n, vec3(0.0, 1.0, 0.0), far * 0.82));
    if (!facingFront)
        n = -n;

    vec3 V = cameraPosition.xyz - oWorldPos;
    vec3 Vn = normalize(V);
    float ndv = max(dot(n, Vn), 0.0);
    float fres = 0.02 + 0.98 * pow(1.0 - ndv, 5.0);

    float depth = max(oDepth, 0.0);
    float shallow = exp(-depth * 0.22);
    vec3 deepCol = vec3(0.02, 0.09, 0.16);
    vec3 midCol = vec3(0.04, 0.28, 0.38);
    vec3 shoreCol = vec3(0.18, 0.52, 0.48);
    vec3 albedo = mix(deepCol, mix(midCol, shoreCol, shallow), clamp(shallow * 1.4, 0.0, 1.0));

    float shadow = sampleFocusedShadow(oShadowPos);
    vec3 col = yonderLight(albedo, n, V, lightPos.xyz, lightDiffuse.rgb, ambient.rgb,
                           skyUp.rgb, skyDown.rgb, 0.12, shadow);

    vec3 skyT = fogColour.rgb * mix(vec3(0.50, 0.58, 0.68), vec3(1.06, 1.10, 1.16),
                                    pow(clamp(n.y * 0.5 + 0.5, 0.0, 1.0), 0.45));
    skyT += lightDiffuse.rgb * 0.16;

    vec3 refl = skyT;
    if (reflectAmount > 0.01 && oReflectPos.w > 1e-5)
    {
        // The mirrored camera covers the visible water plane. Keep its
        // reflection to the viewport boundary: fading to sky here creates
        // bright bands that follow the camera. The sampler clamps edge texels.
        vec2 ruv = oReflectPos.xy / oReflectPos.w;
        vec3 sampled = texture2D(reflectMap, ruv).rgb;
        refl = mix(skyT, sampled, reflectAmount);
    }
    col = mix(col, refl, fres * 0.78);

    float foamPhase = dot(xz, vec2(0.22, -0.98)) * 0.93 + time * 2.3;
    float foam = (1.0 - smoothstep(0.12, 1.35, depth));
    foam *= 0.55 + 0.45 * sin(foamPhase) * exp(-pow(fwidth(foamPhase) * 1.35, 2.0));
    foam *= 1.0 - far;
    vec3 foamCol = vec3(0.82, 0.90, 0.93) *
        clamp(ambient.rgb * 2.2 + lightDiffuse.rgb, 0.0, 1.0);
    col = mix(col, foamCol, foam * 0.55);

    // Absorb the lakebed contribution along the refracted underwater ray.
    // A fixed deep-water alpha leaves bright terrain visible at any depth.
    // Refraction bounds the path at grazing angles, keeping shores transparent.
    const float airToWater = 1.0 / 1.333;
    float waterCos = sqrt(max(1.0 - airToWater * airToWater * (1.0 - ndv * ndv), 0.0));
    float waterPath = depth / max(waterCos, 0.1);
    float transmission = 0.62 * exp(-waterPath * 0.65);
    float alpha = 1.0 - transmission * (1.0 - fres);
    alpha = max(alpha, foam * 0.4);
    if (!facingFront)
        alpha = mix(0.78, 0.96, 1.0 - ndv);

    col += yonderLocalLight(albedo, n, V, oWorldPos, 0.18, 0.0, 0.0);
    float fogF = yonderFogAmount(fogParams, dist, oWorldPos, cameraPosition.xyz);
    col = mix(col, fogColour.rgb, fogF);
    alpha = mix(alpha, 1.0, fogF * 0.72);

    // Fade into the bank instead of outlining each clipped triangle.
    alpha *= smoothstep(0.0, 0.18, depth);
    gl_FragColor = vec4(col, alpha);
}
