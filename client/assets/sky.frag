#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 sunDir;
    uniform vec4 moonDir;
    uniform vec4 weather;
    uniform vec4 windDir;
    uniform vec4 fogColour;
    uniform vec4 celestial; // cos/sin sidereal angle, continuous effect time, moonlight
)

SAMPLER2D(nightMap, 0);

#if defined(OGRE_HLSL)
#define skyAtan(y, x) atan2(y, x)
#else
#define skyAtan(y, x) atan(y, x)
#endif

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
    float moonGlow = celestial.w;

    float day = smoothstep(-0.08, 0.18, sun.y);
    float dusk = clamp(1.0 - abs(sun.y) * 4.0, 0.0, 1.0) * (1.0 - overcast * 0.5);

    vec3 dayZenith = vec3(0.18, 0.42, 0.82);
    vec3 duskZenith = vec3(0.10, 0.12, 0.28);
    vec3 nightZenith = mix(vec3(0.0015, 0.002, 0.006), vec3(0.018, 0.024, 0.055), moonGlow);

    vec3 zenith = mix(mix(nightZenith, duskZenith, dusk), dayZenith, day);
    // Match the colour distant surfaces converge to, including in reflections.
    vec3 horizon = fogColour.rgb;
    zenith = mix(zenith, vec3(0.28, 0.32, 0.36), overcast * day * 0.85);
    zenith = mix(zenith, nightZenith * 0.45, overcast * (1.0 - day) * 0.9);

    float h = clamp(dir.y, 0.0, 1.0);
    float hMix = pow(h, 0.55);
    vec3 col = mix(horizon, zenith, hMix);

    float sunDot = max(dot(dir, sun), 0.0);
    float moonDot = max(dot(dir, moon), 0.0);
    col += vec3(1.00, 0.72, 0.38) * pow(sunDot, 8.0) * day * 0.22 * (1.0 - overcast);
    col += vec3(1.00, 0.45, 0.12) * pow(sunDot, 4.0) * dusk * 0.35;
    float sunDisc = smoothstep(0.9994, 0.99985, sunDot);
    col += vec3(1.0, 0.96, 0.82) * sunDisc * day * (1.0 - overcast * 0.7);

    // Fixed celestial sphere, rotating around a tilted pole once per game day.
    // The baked procedural atlas replaces the old unfiltered 3D hash blocks:
    // one trilinear lookup for stars, asterisms and the galactic dust band.
    float night = 1.0 - smoothstep(-0.22, 0.04, sun.y);
    float starVis = night * (1.0 - overcast) * smoothstep(0.01, 0.22, dir.y);
    if (night > 0.001 && dir.y > 0.0)
    {
        vec3 polar = vec3(dir.x, 0.7880108 * dir.y + 0.6156615 * dir.z,
                         -0.6156615 * dir.y + 0.7880108 * dir.z);
        vec3 sidereal = vec3(polar.x * celestial.x - polar.z * celestial.y, polar.y,
                            polar.x * celestial.y + polar.z * celestial.x);
        vec2 uv = vec2(skyAtan(sidereal.z, sidereal.x) * 0.15915494 + 0.5,
                       0.5 - asin(clamp(sidereal.y, -1.0, 1.0)) * 0.31830989);
        // Use angular footprint rather than wrapped longitude derivatives,
        // which otherwise select the coarsest mip at the atlas seam/poles.
        float footprint = max(length(dFdx(sidereal)), length(dFdy(sidereal))) * 325.9493;
        vec4 field = texture2DLod(nightMap, uv, max(0.0, log2(max(footprint, 0.0001))));
        // Independent slow shimmer and quicker scintillation, with brief peaks.
        // Enough modulation to read at normal play distance, without blinking
        // stars off or making the diffuse Milky Way pulse with them.
        float seed = dot(sidereal, vec3(173.0, 291.0, 137.0));
        float shimmer = sin(seed + celestial.z * (1.6 + 0.4 * sidereal.y));
        float sparkle = sin(dot(sidereal, vec3(233.0, -113.0, 307.0)) - celestial.z * 4.3);
        float scintillation = shimmer * 0.65 + sparkle * 0.35;
        float twinkle = 1.0 + scintillation * mix(0.68, 0.40, h);
        twinkle += smoothstep(0.65, 0.98, scintillation) * 0.45;
        float lunarWash = 1.0 - moonGlow * (0.55 + 0.35 * pow(moonDot, 8.0));
        col += field.rgb * twinkle * starVis * lunarWash * 1.8;
        // Silver-blue outer haze, warmer dense star clouds; all structure is
        // baked in alpha, so richer dust adds no texture reads or noise loops.
        vec3 galacticColour = mix(vec3(0.080, 0.098, 0.135), vec3(0.155, 0.145, 0.135),
                                  smoothstep(0.18, 0.72, field.a));
        col += galacticColour * field.a * starVis * (1.0 - moonGlow * 0.94);

        // At most one short meteor in a 47-second slot. The expensive path is
        // inactive almost all the time; this is part of the reflected sky too.
        float slot = floor(celestial.z / 47.0);
        float age = celestial.z - slot * 47.0 - 13.0;
        if (age > 0.0 && age < 1.15)
        {
            float az = hash(vec3(slot, 4.0, 9.0)) * 6.2831853;
            vec3 origin = normalize(vec3(cos(az), 0.55 + hash(vec3(slot, 8.0, 2.0)), sin(az)));
            vec3 tangent = normalize(cross(origin, vec3(0.2, 1.0, 0.3)));
            vec3 head = normalize(origin + tangent * (age - 0.5) * 0.48);
            vec3 tail = normalize(origin + tangent * (age - 0.5 - 0.20) * 0.48);
            vec3 segment = head - tail;
            float along = clamp(dot(dir - tail, segment) / dot(segment, segment), 0.0, 1.0);
            float distanceToTrail = length(dir - normalize(tail + segment * along));
            float trail = exp(-distanceToTrail * distanceToTrail / 0.0000012);
            float envelope = smoothstep(0.0, 0.08, age) * (1.0 - smoothstep(0.65, 1.15, age));
            col += vec3(0.65, 0.79, 1.0) * trail * along * envelope * starVis * lunarWash;
        }
    }

    float moonVis = moonUp * (1.0 - day * 0.85) * (1.0 - overcast * 0.88);
    // Orbital normal keeps the face/terminator stable while crossing the zenith.
    vec3 mEast = normalize(cross(vec3(0.0, -0.2148618, 0.9766445), moon));
    vec3 mNorth = cross(moon, mEast);
    vec2 muv = vec2(dot(dir, mEast), dot(dir, mNorth)) / 0.014;
    float mz2 = 1.0 - dot(muv, muv);
    // Reject the antipodal disc; the old tangent projection drew two moons.
    if (mz2 > 0.0 && moonDot > 0.0)
    {
        float moonFace = smoothstep(0.0, 0.12, mz2);
        float pa = phase * 6.2831853;
        vec3 surface = vec3(muv, sqrt(mz2));
        float lit = dot(surface, vec3(sin(pa), 0.0, -cos(pa)));
        float maria = smoothstep(0.25, 0.66, fbm(surface * 7.0 + vec3(3.0, 8.0, 2.0)));
        float detail = 0.70 + 0.30 * noise(surface * 65.0);
        float shade = smoothstep(-0.025, 0.045, lit) * (0.48 + 0.52 * max(lit, 0.0));
        vec3 lunar = vec3(0.78, 0.80, 0.84) * (1.0 - maria * 0.48) * detail * shade;
        // A dark lunar silhouette masks stars; new moon has no glowing disc.
        col = mix(col, col * day + lunar * moonVis, moonFace);
    }
    col += vec3(0.28, 0.34, 0.48) * pow(moonDot, 128.0) * moonGlow * 0.08 * (1.0 - day);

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
    vec3 nightCloud = horizon * 0.45 + vec3(0.018, 0.024, 0.040) * moonGlow;
    vec3 twilightCloud = mix(nightCloud, vec3(0.32, 0.14, 0.07), dusk);
    cloudLit = mix(twilightCloud, cloudLit, day);
    col = mix(col, cloudLit, clamp(deck, 0.0, 1.0));

    float stratus = exp(-max(dir.y, 0.0) * 5.8);
    float hazeBand = (0.08 + fog * 0.70 + rain * 0.40) * stratus;
    col = mix(col, fogColour.rgb, clamp(hazeBand, 0.0, 0.88));

    if (dir.y < 0.0)
        col = mix(horizon * 0.35, col, clamp(dir.y + 1.0, 0.0, 1.0));

    // Same haze the terrain uses, but optical depth depends on elevation:
    // looking at the horizon always goes through more air; thick weather
    // also fills the zenith so you do not keep a clear blue cap.
    float elev = clamp(dir.y, 0.0, 1.0);
    float air = 1.0 - pow(elev, 0.28);
    float fill = clamp(pow(fog, 0.80) + pow(rain, 1.05) * 0.62 + wind * 0.18, 0.0, 1.0);
    float horizonAmt = mix(air * 0.18, 1.0, fill);
    float zenithAmt = pow(fill, 1.12);
    float skyFog = mix(horizonAmt, zenithAmt, pow(elev, 0.55));
    col = mix(col, fogColour.rgb, clamp(skyFog, 0.0, 1.0));

    gl_FragColor = vec4(col, 1.0);
}
