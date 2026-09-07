#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 pixelSize;
    uniform float time;
)

SAMPLER2D(scene, 0);
SAMPLER2D(ssaoMap, 1);
SAMPLER2D(bloomMap, 2);
SAMPLER2D(shaftMap, 3);

vec3 acesTonemap(vec3 x)
{
    float a = 2.51;
    float b = 0.03;
    float c = 2.43;
    float d = 0.59;
    float e = 0.14;
    return clamp((x * (a * x + b)) / (x * (c * x + d) + e), 0.0, 1.0);
}

float grainHash(vec2 p)
{
    return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

MAIN_PARAMETERS
IN(vec2 oUv, TEXCOORD0)
MAIN_DECLARATION
{
    vec2 fromC = oUv - vec2(0.5, 0.5);
    vec2 chroma = fromC * vec2(0.0022, 0.0018);
    vec3 hdr;
    hdr.r = texture2D(scene, oUv + chroma).r;
    hdr.g = texture2D(scene, oUv).g;
    hdr.b = texture2D(scene, oUv - chroma).b;

    float ao = texture2D(ssaoMap, oUv).r;
    hdr *= mix(1.0, ao, 0.55);
    hdr += texture2D(bloomMap, oUv).rgb * 0.92;
    hdr += texture2D(shaftMap, oUv).rgb;
    vec3 ldr = acesTonemap(hdr * 0.88);

    vec2 texel = pixelSize.xy;
    float luma = dot(ldr, vec3(0.299, 0.587, 0.114));
    float lU = dot(texture2D(scene, oUv + vec2(0.0, -texel.y)).rgb, vec3(0.299, 0.587, 0.114));
    float lD = dot(texture2D(scene, oUv + vec2(0.0,  texel.y)).rgb, vec3(0.299, 0.587, 0.114));
    float lL = dot(texture2D(scene, oUv + vec2(-texel.x, 0.0)).rgb, vec3(0.299, 0.587, 0.114));
    float lR = dot(texture2D(scene, oUv + vec2( texel.x, 0.0)).rgb, vec3(0.299, 0.587, 0.114));
    float lMin = min(luma, min(min(lU, lD), min(lL, lR)));
    float lMax = max(luma, max(max(lU, lD), max(lL, lR)));
    vec2 dir = vec2((lU + lD) - (lL + lR), (lL + lR) - (lU + lD));
    float dirReduce = max((lU + lD + lL + lR) * 0.03125, 0.0078125);
    float rcp = 1.0 / (min(abs(dir.x), abs(dir.y)) + dirReduce);
    dir = clamp(dir * rcp, vec2(-8.0, -8.0), vec2(8.0, 8.0)) * texel;
    vec3 rgbA = 0.5 * (acesTonemap(texture2D(scene, oUv + dir * -0.16667).rgb * 0.88) +
                       acesTonemap(texture2D(scene, oUv + dir *  0.16667).rgb * 0.88));
    float blend = smoothstep(0.0833, 0.125, lMax - lMin);
    ldr = mix(ldr, rgbA, blend * 0.65);

    float vig = 1.0 - dot(fromC, fromC) * 0.72;
    vig = mix(0.78, 1.0, vig);
    ldr *= vig;

    float g = grainHash(oUv * vec2(pixelSize.z, pixelSize.w) + fract(time) * 113.0);
    g += grainHash(oUv * vec2(pixelSize.z, pixelSize.w) * 1.73 - fract(time * 1.7) * 67.0) * 0.5;
    g = (g / 1.5 - 0.5);
    float grainAmt = mix(0.045, 0.016, clamp(luma, 0.0, 1.0));
    ldr += g * grainAmt;
    ldr = clamp(ldr, 0.0, 1.0);

    gl_FragColor = vec4(ldr, 1.0);
}
