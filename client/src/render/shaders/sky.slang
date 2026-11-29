import shader_math;
import frame;
float hash(float2 p) { return frac(sin(dot(p, float2(127.1, 311.7))) * 43758.5453); }
float noise(float2 p) {
    float2 cell = floor(p), f = frac(p);
    f = f * f * (3 - 2 * f);
    return lerp(lerp(hash(cell), hash(cell + float2(1, 0)), f.x),
                lerp(hash(cell + float2(0, 1)), hash(cell + float2(1)), f.x), f.y);
}
float periodicGroundNoise(float2 p, float period) {
    float2 cell = floor(p), f = frac(p);
    f = f * f * (3 - 2 * f);
    return lerp(lerp(hash(floorMod(cell, period)), hash(floorMod(cell + float2(1, 0), period)), f.x),
                lerp(hash(floorMod(cell + float2(0, 1), period)), hash(floorMod(cell + float2(1), period)), f.x), f.y);
}
float terrainNoise(float2 p) { return periodicGroundNoise(p, 32); }
float3 groundField(float2 p, float period) {
    // Value and analytic gradient share the same four hashes. The broad ground
    // tint and its lighting relief therefore cost one noise sample together.
    float2 cell = floor(p), f = frac(p), blend = f * f * (3 - 2 * f);
    float a = hash(floorMod(cell, period)), b = hash(floorMod(cell + float2(1, 0), period));
    float c = hash(floorMod(cell + float2(0, 1), period)), d = hash(floorMod(cell + float2(1), period));
    float2 gradient = 6 * f * (1 - f) * float2(lerp(b - a, d - c, blend.y), lerp(c - a, d - b, blend.x));
    return float3(lerp(lerp(a, b, blend.x), lerp(c, d, blend.x), blend.y), gradient);
}
float3 cloudField(float2 p, float time) {
    // Differential drift rolls the folds through broad billows. Every layer
    // advances continuously, including while local weather changes.
    float broad = noise(p + time * float2(.009, -.0035));
    float fold = noise(p * 2.03 + time * float2(.014, -.004) + 13.7);
    float detail = noise(p * 4.11 + time * float2(.021, -.008) - 7.3);
    return float3(broad * .56 + fold * .29 + detail * .15, broad, fold);
}
float3 lunarSurface(float2 face, float footprint) {
    // A fixed near-side map: broad dark maria survive at ordinary sky sizes,
    // while crater rims and relief fade away before becoming subpixel sparks.
    const float4 seas[6] = {float4(-.39, .10, .34, .57), float4(-.16, .39, .31, .28),
                            float4(.29, .31, .22, .24), float4(.40, .02, .25, .23),
                            float4(.74, .16, .12, .16), float4(-.12, -.35, .24, .18)};
    float detail = 1 - smoothstep(.025, .16, footprint);
    float grain = (noise(face * 12 + 8.3) - .5) * detail;
    float sea = 0;
    [ForceUnroll]
    for (int i = 0; i < 6; ++i) {
        float edge = length((face - seas[i].xy) / seas[i].zw) + grain * .22;
        float blur = .16 + footprint / min(seas[i].z, seas[i].w);
        sea = max(sea, 1 - smoothstep(1 - blur, 1 + blur, edge));
    }
    float3 surface = float3(lerp(.88, .52, sea) + grain * .09, 0, 0);
    const float3 craters[5] = {float3(-.18, -.63, .072), float3(-.30, -.06, .070),
                               float3(-.55, -.05, .043), float3(-.12, .64, .055),
                               float3(-.50, .28, .042)};
    [ForceUnroll]
    for (int i = 0; i < 5; ++i) {
        float2 p = (face - craters[i].xy) / craters[i].z;
        float radius = length(p), pixel = footprint / craters[i].z;
        float resolved = 1 - smoothstep(.45, 1.2, pixel);
        float rimWidth = max(.12, pixel * .5);
        float rim = 1 - smoothstep(rimWidth, rimWidth * 2, abs(radius - .92));
        float bowl = max(0, 1 - dot(p, p));
        surface.x += (.11 * rim - .035 * bowl) * resolved;
        surface.yz += p * bowl * .22 * resolved;
    }
    return surface;
}
float3 skyColor(float3 direction, float discVisibility = 1) {
    float elevation = saturate(direction.y), haze = pow(1 - elevation, 4);
    float3 color = lerp(frame.skyFog.rgb * .65, frame.skyFog.rgb * 1.18, haze);
    float3 solarAxis = normalize(frame.sunSky.xyz), lunarAxis = normalize(frame.moonSky.xyz);
    float sun = saturate(dot(direction, solarAxis)), moon = saturate(dot(direction, lunarAxis));
    discVisibility = saturate(discVisibility);
    float highSun = smoothstep(.02, .5, solarAxis.y);
    float3 sunTint = lerp(float3(1.2, .26, .055), float3(1.2, 1.08, .86), highSun);
    float twilight = smoothstep(-.20, -.02, solarAxis.y) * (1 - smoothstep(.03, .5, solarAxis.y));
    // A broad red horizon persists after the disc sets, strongest toward the sun.
    float horizon = pow(1 - elevation, 3);
    float3 sunsetGlow =
        float3(.65, .12, .035) * twilight * horizon * (.15 + .85 * pow(sun, 3)) * (1 - frame.sunColorRain.w * .75);
    color += sunsetGlow;
    // Reflected rays may suppress direct celestial discs where terrain blocks
    // their light, while retaining the diffuse sky and broad atmospheric glow.
    color += sunTint * frame.sunSky.w * (pow(sun, 96) * .15 + smoothstep(.9995, .9998, sun) * discVisibility);
    // Ray derivatives are evaluated before the lunar branch, including for
    // reflected water rays. The disc and spherical face use the same radius.
    const float lunarRadius = .025;
    float lunarFootprint = max(length(ddx(direction)), length(ddy(direction))) / lunarRadius;
    float lunarEdge = clamp(lunarFootprint * .65, .002, .5);
    float discRadius = sqrt(max(0, 1 - moon * moon)) / lunarRadius;
    float disc = (1 - smoothstep(1 - lunarEdge, 1 + lunarEdge, discRadius)) /
                 max(1, lunarFootprint * lunarFootprint);
    if (frame.moonSky.w > 0 && disc > 0) {
        float3 reference = abs(lunarAxis.y) > .999 ? float3(0, 0, 1) : float3(0, 1, 0);
        float3 right = normalize(cross(reference, lunarAxis)), up = cross(lunarAxis, right);
        float2 face = float2(dot(direction, right), dot(direction, up)) / lunarRadius;
        face /= max(1, length(face));
        float z = sqrt(max(0, 1 - dot(face, face)));
        float phaseAngle = frame.celestial.x * 6.28318531;
        float phaseSin = sin(phaseAngle), phaseCos = cos(phaseAngle);
        float2 sunward = float2(dot(solarAxis, right), dot(solarAxis, up));
        float sunwardLength = dot(sunward, sunward);
        sunward = sunwardLength > 1e-6 ? sunward * rsqrt(max(1e-6, sunwardLength))
                                     : float2(phaseSin < 0 ? -1 : 1, 0);
        // Keep the calendar's illuminated fraction, but turn the crescent
        // toward the actual sun rather than fixing the terminator vertically.
        float lit = dot(face, sunward) * abs(phaseSin) - z * phaseCos;
        float terminatorWidth = clamp(lunarFootprint * (.5 + abs(phaseCos) / max(.12, z)), .004, .3);
        float illuminated = .5 - .5 * phaseCos;
        float phaseMask = smoothstep(-terminatorWidth, terminatorWidth, lit) *
                          smoothstep(0, .002, illuminated);
        float3 surface = lunarSurface(face, lunarFootprint);
        // Lunar soil backscattering keeps a full moon broad and readable;
        // grazing light exposes crater relief close to the terminator.
        float incidence = max(0, lit);
        float lunarLight = sqrt(saturate(2 * incidence / max(.02, incidence + z)));
        lunarLight *= clamp(1 - dot(surface.yz, sunward) * abs(phaseSin), .65, 1.25);
        float earthshine = .018 * frame.celestial.w * (1 - illuminated) * (1 - illuminated) *
                           smoothstep(.002, .025, illuminated) * (1 - smoothstep(.35, .65, illuminated));
        float brightness = phaseMask * (.20 + .80 * lunarLight) + (1 - phaseMask) * earthshine;
        color += float3(.92, .94, 1) * surface.x * brightness * frame.moonSky.w * disc * discVisibility;
    }
    float storm = clamp(frame.sunColorRain.w, 0, 1);
    // Weather transmission also carries fog, including overcast without rain.
    float overcast = max(storm, (1 - frame.celestial.z) * .85);
    float2 skyUv = direction.xz / (elevation + .22) * 2.4;
    // Each layer has a continuous drift. Changing weather blends their coverage
    // rather than multiplying elapsed time by wind and making clouds jump.
    float3 clouds = cloudField(skyUv, frame.sunTime.w);
    float scud = noise(skyUv * 1.7 + frame.sunTime.w * float2(.026, -.010) + 23.4);
    float body = lerp(clouds.x, clouds.x * .72 + scud * .28, overcast);
    float coverage = smoothstep(lerp(.49, .20, overcast), lerp(.65, .52, overcast), body);
    // A thin, higher layer crosses the lower billows. This replaces the former
    // fourth billow octave, keeping the same five noise samples per sky ray.
    float2 highUv = float2(skyUv.x + skyUv.y * .6, skyUv.y - skyUv.x * .35) * float2(.65, 3.2);
    float wisps = smoothstep(.52, .73, noise(highUv + frame.sunTime.w * float2(.004, -.012) + 31.1));
    coverage = max(coverage, wisps * .28 * (1 - overcast));
    coverage = lerp(coverage, max(.96, coverage), storm * storm);
    // Fade cloud detail into the horizon haze, without a hard cloud-plane edge.
    coverage *= smoothstep(-.03, .16, direction.y);
    float thickness = smoothstep(.38, .75, body);
    float3 cloudLight = frame.skyFog.rgb * .55 + frame.ambient.rgb * .65 + frame.sunColorRain.rgb * .65;
    float3 cloudShade = frame.skyFog.rgb * .48 + frame.ambient.rgb * .25;
    float shade = clamp(thickness * .7 + overcast * .55 + (clouds.y - clouds.z) * .35, 0, 1);
    float3 cloudColor = lerp(cloudLight, cloudShade, shade);
    // Sunward rims catch light; dense storm undersides retain broad moving folds.
    cloudColor += sunTint * frame.sunSky.w * pow(sun, 12) * (1 - coverage) * .22;
    cloudColor *= lerp(1, .64 + scud * .36, storm);
    cloudColor += sunsetGlow * .65;
    // Moonlit edges move across the star field; moon phase and weather also
    // bound the glow so new-moon and storm nights stay appropriately dark.
    float moonPhase = .5 - .5 * cos(frame.celestial.x * 6.28318531);
    float moonGlow = frame.moonSky.w * moonPhase * frame.celestial.w * pow(moon, 10);
    cloudColor += float3(.13, .19, .29) * moonGlow * (1 - thickness * .7) * (1 - overcast * .75);
    color = lerp(color, cloudColor, coverage);
    float night = frame.celestial.w * frame.celestial.z;
    float2 stars = float2(atan2(direction.z, direction.x), asin(clamp(direction.y, -1, 1))) * 350;
    float star = step(.998, hash(floor(stars))) * pow(max(0, 1 - length(frac(stars) - .5) * 2), 8);
    color += float3(star * night * (1 - coverage) * (1 - disc * saturate(frame.moonSky.w * 8)));
    return color;
}
