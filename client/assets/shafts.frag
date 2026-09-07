#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 sunPos;
    uniform vec4 cameraPosition;
    uniform vec4 sunDir;
    uniform vec4 sunColour;
    uniform vec4 fogColour;
    uniform vec4 mistParams;
    uniform mat4 invViewProj;
)

SAMPLER2D(scene, 0);
SAMPLER2D(depthMap, 1);

float henyeyGreenstein(float cosTheta, float g)
{
    float g2 = g * g;
    float d = 1.0 + g2 - 2.0 * g * cosTheta;
    return (1.0 - g2) / max(pow(max(d, 1e-4), 1.5), 1e-4);
}

vec3 worldFromDepth(vec2 uv, float z)
{
    vec4 clip = vec4(uv.x * 2.0 - 1.0, uv.y * 2.0 - 1.0, z, 1.0);
#if !defined(OGRE_HLSL)
    clip.z = z * 2.0 - 1.0;
#endif
    vec4 wpos = mul(invViewProj, clip);
    return wpos.xyz / max(wpos.w, 1e-5);
}

MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD0)
MAIN_DECLARATION
{
    float z = texture2D(depthMap, oUv).r;
    float amount = clamp(sunPos.z, 0.0, 1.0);
    vec2 sun = sunPos.xy;
    float mist = clamp(mistParams.x, 0.08, 1.6);
    float heightFalloff = max(mistParams.y, 0.02);

#if defined(OGRE_REVERSED_Z)
    bool sky = z < 1e-4;
#else
    bool sky = z > 0.999;
#endif

    vec3 cam = cameraPosition.xyz;
    vec3 L = normalize(sunDir.xyz);
    vec3 lightCol = max(sunColour.rgb, vec3(0.0, 0.0, 0.0));
    vec3 endPos = worldFromDepth(oUv, z);
    if (sky)
    {
        vec3 farPos = worldFromDepth(oUv, 0.001);
#if !defined(OGRE_REVERSED_Z)
        farPos = worldFromDepth(oUv, 0.999);
#endif
        vec3 dir = farPos - cam;
        float dl = length(dir);
        endPos = cam + dir / max(dl, 1e-4) * 380.0;
    }
    vec3 ray = endPos - cam;
    float dist = length(ray);
    dist = min(dist, 380.0);
    vec3 dir = ray / max(length(ray), 1e-4);

    const int kSteps = 20;
    float stepLen = dist / float(kSteps);
    vec3 pos = cam + dir * stepLen * 0.35;
    vec3 scatter = vec3(0.0, 0.0, 0.0);
    float transmit = 1.0;
    float phase = mix(0.55, 1.85, henyeyGreenstein(dot(dir, L), 0.62));
    for (int i = 0; i < kSteps; ++i)
    {
        float h = max(pos.y, 0.0);
        float dens = mist * 0.022 * exp(-h * heightFalloff);
        dens *= 1.0 + 0.85 * smoothstep(8.0, 0.0, h);
        vec3 inScat = lightCol * phase + fogColour.rgb * 0.55;
        scatter += inScat * dens * stepLen * transmit;
        transmit *= exp(-dens * stepLen * 1.25);
        pos += dir * stepLen;
    }

    vec3 shafts = vec3(0.0, 0.0, 0.0);
    if (amount > 0.01 && sun.x > -0.08 && sun.x < 1.08 && sun.y > -0.08 && sun.y < 1.08)
    {
        vec2 delta = (sun - oUv) * (1.0 / 12.0);
        vec2 uv = oUv;
        float illum = 1.0;
        vec3 acc = vec3(0.0, 0.0, 0.0);
        for (int i = 0; i < 12; ++i)
        {
            vec3 s = texture2D(scene, uv).rgb;
            float lum = dot(s, vec3(0.2126, 0.7152, 0.0722));
            acc += s * max(lum - 0.68, 0.0) * illum;
            uv += delta;
            illum *= 0.88;
        }
        shafts = acc * amount * 0.18;
    }

    gl_FragColor = vec4(scatter + shafts, 1.0);
}
