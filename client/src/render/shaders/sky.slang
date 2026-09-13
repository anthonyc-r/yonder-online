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
float3 skyColor(float3 direction) {
    float elevation = max(0, direction.y), haze = pow(1 - elevation, 4);
    float3 color = lerp(frame.skyFog.rgb * .65, frame.skyFog.rgb * 1.18, haze);
    float3 solarAxis = normalize(frame.sunSky.xyz), lunarAxis = normalize(frame.moonSky.xyz);
    float sun = max(dot(direction, solarAxis), 0), moon = max(dot(direction, lunarAxis), 0);
    float highSun = smoothstep(.02, .5, solarAxis.y);
    float3 sunTint = lerp(float3(1.2, .26, .055), float3(1.2, 1.08, .86), highSun);
    float twilight = smoothstep(-.20, -.02, solarAxis.y) * (1 - smoothstep(.03, .5, solarAxis.y));
    // A broad red horizon persists after the disc sets, strongest toward the sun.
    float horizon = pow(1 - elevation, 3);
    float3 sunsetGlow =
        float3(.65, .12, .035) * twilight * horizon * (.15 + .85 * pow(sun, 3)) * (1 - frame.sunColorRain.w * .75);
    color += sunsetGlow;
    color += sunTint * frame.sunSky.w * (pow(sun, 96) * .15 + smoothstep(.9995, .9998, sun));
    float disc = smoothstep(.9995, .9998, moon);
    if (frame.moonSky.w > 0 && disc > 0) {
        float3 right = normalize(cross(float3(0, 1, 0), lunarAxis)), up = cross(lunarAxis, right);
        float2 face = float2(dot(direction, right), dot(direction, up)) / .025;
        float z = sqrt(max(0, 1 - dot(face, face)));
        float phaseAngle = frame.celestial.x * 6.28318531;
        float lit = face.x * sin(phaseAngle) - z * cos(phaseAngle);
        disc *= smoothstep(-.035, .035, lit);
        color += float3(.72, .80, 1) * frame.moonSky.w * disc;
    }
    float2 cloudUv = direction.xz / max(.12, elevation) * 1.5 + float2(frame.sunTime.w * .004, 0);
    float clouds = noise(cloudUv) * .6 + noise(cloudUv * 2.1) * .28 + noise(cloudUv * 4.3) * .12;
    float coverage = smoothstep(.58 - frame.sunColorRain.w * .2, .8, clouds) * smoothstep(.03, .25, elevation);
    color = lerp(color, frame.skyFog.rgb * lerp(1.25, .55, frame.sunColorRain.w) + sunsetGlow * .7, coverage);
    float night = frame.celestial.w * frame.celestial.z;
    float2 stars = float2(atan2(direction.z, direction.x), asin(clamp(direction.y, -1, 1))) * 350;
    float star = step(.998, hash(floor(stars))) * pow(max(0, 1 - length(frac(stars) - .5) * 2), 8);
    color += float3(star * night * (1 - coverage));
    return color;
}
