#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 sunDir;
    uniform vec4 moonDir;
    uniform vec4 weather;
    uniform vec4 windDir;
    uniform vec4 fogColour;
)

float hash(vec3 p)
{
    return fract(sin(dot(p, vec3(127.1, 311.7, 74.7))) * 43758.5453);
}

float noise(vec3 p)
{
    vec3 i = floor(p);
    vec3 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float n000 = hash(i);
    float n100 = hash(i + vec3(1.0, 0.0, 0.0));
    float n010 = hash(i + vec3(0.0, 1.0, 0.0));
    float n110 = hash(i + vec3(1.0, 1.0, 0.0));
    float n001 = hash(i + vec3(0.0, 0.0, 1.0));
    float n101 = hash(i + vec3(1.0, 0.0, 1.0));
    float n011 = hash(i + vec3(0.0, 1.0, 1.0));
    float n111 = hash(i + vec3(1.0, 1.0, 1.0));
    float nx00 = mix(n000, n100, f.x);
    float nx10 = mix(n010, n110, f.x);
    float nx01 = mix(n001, n101, f.x);
    float nx11 = mix(n011, n111, f.x);
    return mix(mix(nx00, nx10, f.y), mix(nx01, nx11, f.y), f.z);
}

float fbm(vec3 p)
{
    float a = 0.5 * noise(p);
    a += 0.25 * noise(p * 2.13);
    a += 0.125 * noise(p * 4.07);
    return a;
}

MAIN_PARAMETERS
IN(vec3 oDir, TEXCOORD0)
MAIN_DECLARATION
{
    vec3 dir = normalize(oDir);
    vec3 sun = normalize(sunDir.xyz);
    vec3 moon = normalize(moonDir.xyz);
    float phase = moonDir.w;
    float rain = clamp(weather.x, 0.0, 1.0);
    float fog = clamp(weather.y, 0.0, 1.0);
    float wind = clamp(weather.z, 0.0, 1.0);
    float tCloud = weather.w;
    float overcast = clamp(rain * 0.85 + fog * 0.55 + wind * 0.12, 0.0, 1.0);
    float illum = 0.5 - 0.5 * cos(phase * 6.2831853);
    float moonUp = smoothstep(-0.05, 0.12, moon.y);
    float moonGlow = moonUp * illum * (1.0 - overcast);

    float sunH = clamp(sun.y * 0.5 + 0.5, 0.0, 1.0);
    float day = smoothstep(-0.08, 0.18, sun.y);
    float dusk = clamp(1.0 - abs(sun.y) * 4.0, 0.0, 1.0) * (1.0 - overcast * 0.5);

    vec3 dayZenith = vec3(0.18, 0.42, 0.82);
    vec3 dayHorizon = vec3(0.70, 0.80, 0.90);
    vec3 duskZenith = vec3(0.10, 0.12, 0.28);
    vec3 duskHorizon = vec3(0.92, 0.42, 0.16);
    vec3 nightZenith = mix(vec3(0.0015, 0.002, 0.006), vec3(0.018, 0.024, 0.055), moonGlow);
    vec3 nightHorizon = mix(vec3(0.004, 0.005, 0.012), vec3(0.04, 0.05, 0.09), moonGlow);

    vec3 zenith = mix(mix(nightZenith, duskZenith, dusk), dayZenith, day);
    vec3 horizon = mix(mix(nightHorizon, duskHorizon, dusk), dayHorizon, day);
    zenith = mix(zenith, vec3(0.28, 0.32, 0.36), overcast * day * 0.85);
    horizon = mix(horizon, vec3(0.38, 0.40, 0.42), overcast * day * 0.75);
    zenith = mix(zenith, vec3(0.03, 0.03, 0.035), overcast * (1.0 - day) * 0.9);
    horizon = mix(horizon, vec3(0.05, 0.05, 0.06), overcast * (1.0 - day) * 0.85);

    float h = clamp(dir.y * 0.5 + 0.5, 0.0, 1.0);
    float hMix = pow(h, 0.55);
    vec3 col = mix(horizon, zenith, hMix);

    float sunDot = max(dot(dir, sun), 0.0);
    float moonDot = max(dot(dir, moon), 0.0);
    col += vec3(1.00, 0.72, 0.38) * pow(sunDot, 8.0) * day * 0.22 * (1.0 - overcast);
    col += vec3(1.00, 0.45, 0.12) * pow(sunDot, 4.0) * dusk * 0.35;
    float sunDisc = smoothstep(0.9994, 0.99985, sunDot);
    col += vec3(1.0, 0.96, 0.82) * sunDisc * day * (1.0 - overcast * 0.7);

    float moonVis = moonUp * (1.0 - day * 0.85) * (1.0 - overcast * 0.88);
    vec3 upRef = abs(moon.y) > 0.92 ? vec3(1.0, 0.0, 0.0) : vec3(0.0, 1.0, 0.0);
    vec3 mEast = normalize(cross(upRef, moon));
    vec3 mNorth = cross(moon, mEast);
    vec2 muv = vec2(dot(dir, mEast), dot(dir, mNorth)) / 0.026;
    float mz2 = 1.0 - dot(muv, muv);
    float moonFace = smoothstep(0.0, 0.18, mz2);
    float pa = phase * 6.2831853;
    float lit = 0.0;
    if (mz2 > 0.0)
        lit = max(dot(vec3(muv, sqrt(mz2)), vec3(sin(pa), 0.0, -cos(pa))), 0.0);
    float shade = mix(0.035, 1.0, smoothstep(0.0, 0.12, lit));
    col += vec3(0.78, 0.82, 0.92) * moonFace * shade * moonVis;
    col += vec3(0.28, 0.34, 0.48) * pow(moonDot, 28.0) * moonVis * illum * 0.22;

    float star = step(0.992, hash(floor(dir * 180.0)));
    star *= (1.0 - day) * (1.0 - overcast) * smoothstep(0.02, 0.18, dir.y);
    star *= mix(1.0, 0.25, moonGlow);
    col += vec3(0.85, 0.90, 1.0) * star * mix(0.85, 0.35, moonGlow);

    vec2 plane = dir.xz / max(dir.y + 0.14, 0.06);
    vec2 drift = vec2(windDir.x, windDir.y) * tCloud;
    float n0 = fbm(vec3(plane * 0.42 + drift * 0.028, 0.35));
    float n1 = fbm(vec3(plane * 1.05 + drift * 0.051 + vec2(19.0, 7.0), 1.1));
    float n2 = fbm(vec3(plane * 2.35 - drift * 0.02 + vec2(3.0, 11.0), 2.4));
    float cld = n0 * 0.52 + n1 * 0.33 + n2 * 0.15;
    float cover = mix(0.34, 0.18, overcast);
    float deck = smoothstep(cover, cover + 0.28, cld) * smoothstep(-0.04, 0.16, dir.y);
    deck *= mix(0.42, 1.0, overcast);
    float silver = pow(sunDot, 6.0) * (1.0 - overcast * 0.4);
    vec3 cloudLit = mix(vec3(0.62, 0.66, 0.72), vec3(1.02, 1.00, 0.96), 0.35 + 0.65 * silver);
    cloudLit = mix(cloudLit, vec3(0.28, 0.30, 0.34), overcast * 0.75);
    cloudLit = mix(cloudLit, vec3(0.72, 0.38, 0.22), dusk * 0.45);
    cloudLit = mix(cloudLit, vec3(0.04, 0.045, 0.06), (1.0 - day) * (0.5 + 0.5 * overcast));
    col = mix(col, cloudLit, clamp(deck, 0.0, 1.0));

    float stratus = exp(-max(dir.y, 0.0) * 5.8);
    float hazeBand = (0.28 + fog * 0.70 + rain * 0.40) * stratus;
    col = mix(col, fogColour.rgb, clamp(hazeBand, 0.0, 0.88));

    if (dir.y < 0.0)
        col = mix(horizon * 0.35, col, clamp(dir.y + 1.0, 0.0, 1.0));

    // Same haze the terrain uses, but optical depth depends on elevation:
    // looking at the horizon always goes through more air; thick weather
    // also fills the zenith so you do not keep a clear blue cap.
    float elev = clamp(dir.y, 0.0, 1.0);
    float air = 1.0 - pow(elev, 0.28);
    float fill = clamp(pow(fog, 0.80) + pow(rain, 1.05) * 0.62 + wind * 0.18, 0.0, 1.0);
    float horizonAmt = mix(air * 0.52, 1.0, fill);
    float zenithAmt = pow(fill, 1.12);
    float skyFog = mix(horizonAmt, zenithAmt, pow(elev, 0.55));
    col = mix(col, fogColour.rgb, clamp(skyFog, 0.0, 1.0));

    gl_FragColor = vec4(col, 1.0);
}
