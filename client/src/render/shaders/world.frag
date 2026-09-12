#version 450
#extension GL_GOOGLE_include_directive : require
// Pipeline specialization removes unused material paths before GPU compilation.
layout(constant_id = 0) const uint surfaceClass = 0u;
layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec2 texCoord;
layout(location = 3) in vec4 tint;
layout(location = 4) flat in uint flags;
layout(location = 5) flat in vec4 materialFactors;
layout(location = 6) flat in uint terrainMaterial;
layout(location = 7) flat in vec4 lodTransition;
layout(location = 8) flat in uint terrainPage;
layout(set = 0, binding = 6, std430) readonly buffer TerrainPages { uint terrain[]; };
#include "frame.glsl"
layout(set = 1, binding = 0) uniform sampler2D albedo;
layout(set = 1, binding = 1) uniform sampler2D normalMap;
layout(set = 1, binding = 2) uniform sampler2D ormMap;
layout(set = 1, binding = 3) uniform sampler2DArray terrainAlbedo;
layout(set = 0, binding = 5) uniform sampler2DArrayShadow shadowMap;
layout(set = 0, binding = 8) uniform sampler2D depthPyramid;
layout(location = 0) out vec4 outColor;
layout(location = 1) out vec4 outSelection;
float visibility(vec3 n, vec3 sun) {
    if ((flags & 8u) != 0u)
        return 1;
    float distance = length(worldPosition);
    int layer = distance < frame.shadowRanges.x ? 0 : distance < frame.shadowRanges.y ? 1 : 2;
    vec4 clip = frame.shadowVp[layer] * vec4(worldPosition, 1);
    vec3 p = clip.xyz / clip.w;
    p.xy = p.xy * .5 + .5;
    if (any(lessThan(p, vec3(0))) || any(greaterThan(p, vec3(1))))
        return 1;
    float bias = max(.00015, .001 * (1 - max(dot(n, sun), 0)));
    float sum = 0;
    // Separable 3x3 tent, reconstructed by four hardware bilinear comparisons.
    vec2 texel = p.xy / frame.shadowRanges.w - .5, f = fract(texel), base = floor(texel) + .5;
    vec2 w0 = 3 - 2 * f, w1 = 1 + 2 * f, o0 = (2 - f) / w0 - 1, o1 = f / w1 + 1;
    sum += w0.x * w0.y *
           texture(shadowMap, vec4((base + vec2(o0.x, o0.y)) * frame.shadowRanges.w, float(layer), p.z - bias));
    sum += w1.x * w0.y *
           texture(shadowMap, vec4((base + vec2(o1.x, o0.y)) * frame.shadowRanges.w, float(layer), p.z - bias));
    sum += w0.x * w1.y *
           texture(shadowMap, vec4((base + vec2(o0.x, o1.y)) * frame.shadowRanges.w, float(layer), p.z - bias));
    sum += w1.x * w1.y *
           texture(shadowMap, vec4((base + vec2(o1.x, o1.y)) * frame.shadowRanges.w, float(layer), p.z - bias));
    return mix(sum / 16, 1, smoothstep(frame.shadowRanges.z * .85, frame.shadowRanges.z, distance));
}
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
    vec2 cell = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(cell), hash(cell + vec2(1, 0)), f.x), mix(hash(cell + vec2(0, 1)), hash(cell + vec2(1)), f.x),
               f.y);
}
float terrainNoise(vec2 p) {
    vec2 cell = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(mod(cell, 32)), hash(mod(cell + vec2(1, 0), 32)), f.x),
               mix(hash(mod(cell + vec2(0, 1), 32)), hash(mod(cell + vec2(1), 32)), f.x), f.y);
}
vec4 terrainSurface(vec2 uv, vec2 dx, vec2 dy) {
    vec2 tile = uv * .5 - .5, f = fract(tile);
    ivec2 cell = ivec2(floor(tile));
    uint first = terrainPage * 2245u + 1089u + uint(cell.y + 1) * 34u + uint(cell.x + 1);
    uvec4 layers = uvec4(terrain[first], terrain[first + 1], terrain[first + 34], terrain[first + 35]) & 255u;
    if (all(equal(layers, uvec4(layers.x))))
        return textureGrad(terrainAlbedo, vec3(uv, float(layers.x)), dx, dy);
    // Shared world coordinates keep the irregular transition continuous at page boundaries.
    vec2 worldUv = (worldPosition.xz + frame.cameraOffset.xz) * vec2(.5, -.5);
    float breakup = (terrainNoise(worldUv * 4) - .5) * .15 + (terrainNoise(worldUv) - .5) * .12;
    vec2 blend = smoothstep(vec2(.30), vec2(.70), f + breakup);
    vec4 weights = vec4((1 - blend.x) * (1 - blend.y), blend.x * (1 - blend.y),
                        (1 - blend.x) * blend.y, blend.x * blend.y);
    vec4 samples[4];
    for (int i = 0; i < 4; ++i)
        samples[i] = textureGrad(terrainAlbedo, vec3(uv, float(layers[i])), dx, dy);
    // Texture luminance is a small height proxy: grain protrudes through the blend.
    vec4 height;
    for (int i = 0; i < 4; ++i)
        height[i] = dot(samples[i].rgb, vec3(.25, .5, .25)) * .22 + weights[i];
    float top = max(max(height.x, height.y), max(height.z, height.w));
    weights *= max(height - top + .28, 0);
    weights /= max(dot(weights, vec4(1)), .00001);
    return samples[0] * weights.x + samples[1] * weights.y + samples[2] * weights.z + samples[3] * weights.w;
}
vec3 skyColor(vec3 direction) {
    float elevation = max(0, direction.y), haze = pow(1 - elevation, 4);
    vec3 color = mix(frame.skyFog.rgb * .65, frame.skyFog.rgb * 1.18, haze);
    float sun = max(dot(direction, normalize(frame.sunTime.xyz)), 0);
    color += frame.sunColorRain.rgb * (pow(sun, 96) * .15 + smoothstep(.9995, .9998, sun));
    vec2 cloudUv = direction.xz / max(.12, elevation) * 1.5 + vec2(frame.sunTime.w * .004, 0);
    float clouds = noise(cloudUv) * .6 + noise(cloudUv * 2.1) * .28 + noise(cloudUv * 4.3) * .12;
    float coverage = smoothstep(.58 - frame.sunColorRain.w * .2, .8, clouds) * smoothstep(.03, .25, elevation);
    color = mix(color, frame.skyFog.rgb * mix(1.25, .55, frame.sunColorRain.w), coverage);
    float night = 1 - smoothstep(.08, .25, max(frame.sunColorRain.r, frame.sunColorRain.g));
    vec2 stars = vec2(atan(direction.z, direction.x), asin(clamp(direction.y, -1, 1))) * 350;
    float star = step(.998, hash(floor(stars))) * pow(max(0, 1 - length(fract(stars) - .5) * 2), 8);
    color += vec3(star * night * (1 - coverage));
    return color;
}
void main() {
    outSelection = vec4((flags & 4u) != 0u ? 1 : 0, 0, 0, 1);
    if ((flags & 16384u) != 0u) {
        outColor = vec4(0);
        return;
    }
    if (surfaceClass == 0u && (flags & 512u) != 0u) {
        outColor = vec4(skyColor(normalize(worldPosition)), 1);
        return;
    }
    if ((flags & 64u) != 0u) {
        outColor = vec4(mix(frame.skyFog.rgb, vec3(.65, .75, .85), .5), .18 * frame.sunColorRain.w);
        outSelection.a = outColor.a;
        return;
    }
    if ((flags & 1024u) != 0u) {
        float width = max(.001, (1 - texCoord.y) * .42);
        float curl = sin(texCoord.y * 10 - frame.sunTime.w * 9) * .08 * texCoord.y;
        float alpha = 1 - smoothstep(width * .3, width, abs(texCoord.x - .5 + curl));
        alpha *= 1 - smoothstep(.7, 1, texCoord.y);
        if (alpha < .02)
            discard;
        outColor = vec4(mix(vec3(1, .7, .12), vec3(.9, .12, .015), texCoord.y), alpha * .85);
        outSelection.a = outColor.a;
        return;
    }
    vec2 uv = texCoord, dx = dFdx(texCoord), dy = dFdy(texCoord);
    vec3 n = normalize(worldNormal), viewDir = normalize(-worldPosition), sun = normalize(frame.sunTime.xyz);
    float barkWeight = 0, barkCavity = 1, barkShadow = 1;
    mat3 tangentFrame = mat3(1);
    bool validBasis = false;
    if ((flags & 2048u) != 0u) {
        vec3 right = vec3(n.z, 0, -n.x);
        float side = (texCoord.x * 2 - 1) * .85;
        n = normalize(right * side + n * sqrt(max(0, 1 - side * side)));
    }
    if (surfaceClass != 2u && (flags & 4096u) != 0u) {
        vec3 dp1 = dFdx(worldPosition), dp2 = dFdy(worldPosition);
        vec3 t = dp1 * dy.y - dp2 * dx.y, b = -dp1 * dy.x + dp2 * dx.x;
        float determinant = dx.x * dy.y - dx.y * dy.x;
        // The unnormalized basis shrinks with screen derivatives. An absolute
        // cutoff used to switch normal mapping OFF when approaching a surface.
        float magnitude = max(max(abs(t.x), max(abs(t.y), abs(t.z))),
                              max(abs(b.x), max(abs(b.y), abs(b.z))));
        if (magnitude > 0 && determinant != 0) {
            vec3 scaledT = t / magnitude, scaledB = b / magnitude;
            validBasis = dot(scaledT, scaledT) > 1e-12 && dot(scaledB, scaledB) > 1e-12;
            if (validBasis) {
                tangentFrame = mat3(normalize(scaledT) * sign(determinant),
                                    normalize(scaledB) * sign(determinant), n);
                if (surfaceClass == 1u && materialFactors.w > 0 && texCoord.x < .5) {
                    vec2 texels = vec2(textureSize(normalMap, 0));
                    float footprint = max(length(dx * texels), length(dy * texels));
                    barkWeight = (1 - smoothstep(5, 16, length(worldPosition))) *
                                 (1 - smoothstep(2, 6, footprint)) * smoothstep(.12, .35, dot(n, viewDir));
                    // Keep rays inside the bark half of the atlas and avoid UV seams.
                    barkWeight *= smoothstep(0, .015, min(texCoord.x, .5 - texCoord.x));
                    if (barkWeight > .001) {
                        vec2 uvPerMetre = abs(determinant) / vec2(length(t), length(b));
                        vec3 viewTS = transpose(tangentFrame) * viewDir;
                        vec2 ray = viewTS.xy / max(.12, viewTS.z) * uvPerMetre * materialFactors.w * barkWeight;
                        vec2 border = .5 / texels;
                        vec2 lo = vec2(border.x, -1e6), hi = vec2(.5 - border.x, 1e6);
                        float layers = mix(16, 8, clamp(viewTS.z, 0, 1)), stepDepth = 1 / layers;
                        vec2 delta = ray * stepDepth;
                        float depth = 0, surface = 1 - textureGrad(normalMap, uv, dx, dy).a;
                        float previousSurface = surface;
                        for (int i = 0; i < 16 && depth < surface; ++i) {
                            previousSurface = surface;
                            uv = clamp(uv - delta, lo, hi);
                            depth += stepDepth;
                            surface = 1 - textureGrad(normalMap, uv, dx, dy).a;
                        }
                        float after = depth - surface, before = previousSurface - (depth - stepDepth);
                        float blend = clamp(after / max(1e-5, after + before), 0, 1);
                        uv = clamp(uv + delta * blend, lo, hi);
                        depth = max(0, depth - stepDepth * blend);
                        barkCavity = mix(1, mix(.72, 1, 1 - depth), barkWeight);
                        // Four short height tests shade cracks away from the sun.
                        vec3 sunTS = transpose(tangentFrame) * sun;
                        if (sunTS.z > .1) {
                            vec2 lightRay = sunTS.xy / sunTS.z * uvPerMetre * materialFactors.w * barkWeight;
                            for (int i = 1; i <= 4; ++i) {
                                float rise = depth * float(i) / 4;
                                vec2 probe = clamp(uv + lightRay * rise, lo, hi);
                                float blocker = 1 - textureGrad(normalMap, probe, dx, dy).a;
                                barkShadow = min(barkShadow, 1 - barkWeight * .65 *
                                                 smoothstep(.025, .1, depth - rise - blocker));
                            }
                        }
                    }
                }
            }
        }
    }
    vec4 base = (surfaceClass == 2u ? terrainSurface(uv, dx, dy)
                                      : textureGrad(albedo, uv, dx, dy)) * tint;
    if ((flags & 65536u) != 0u) {
        // Cap UVs are centred on the tree pith, independent of the bark atlas.
        vec2 wood = texCoord - vec2(.035, -.045);
        float angle = atan(wood.y, wood.x), radius = length(wood);
        float warped = radius * (1 + .035 * sin(angle * 5) + .02 * sin(angle * 9 + radius * 7));
        float age = warped * 28 + .32 * sin(warped * 19) + .12 * sin(angle * 3 + warped * 30);
        float band = abs(fract(age) - .5), footprint = max(fwidth(age), .001);
        float ring = (1 - smoothstep(.065, .065 + footprint, band)) * (1 - smoothstep(.4, 1, footprint));
        float rays = pow(.5 + .5 * sin(angle * 91 + radius * 10), 12) * .07;
        vec3 woodColor = mix(vec3(.42, .235, .10), vec3(.76, .54, .30), smoothstep(.08, .95, radius));
        base.rgb = woodColor * (1 - ring * .35 - rays) * (1 + .06 * noise(wood * 100));
    }
    if (base.a < .35 && (flags & 18u) == 0u)
        discard;
    if (validBasis) {
        vec3 map = textureGrad(normalMap, uv, dx, dy).xyz * 2 - 1;
        map.xy *= materialFactors.z * mix(1, 1.35, barkWeight);
        n = normalize(tangentFrame * map);
    }
    bool foliage = (flags & 133120u) != 0u || ((flags & 32768u) != 0u && texCoord.x >= .5);
    if (foliage) {
        if (!gl_FrontFacing) n = -n;
        float variation = fract(lodTransition.w * .6180339);
        base.rgb *= mix(vec3(.78, .94, .82), vec3(1.12, 1.02, .76), variation);
        if ((flags & 131072u) != 0u) {
            float edge = abs(texCoord.x - .5) * 2;
            float vein = 1 - smoothstep(.015, .05, abs(texCoord.x - .5));
            float branches = abs(fract(texCoord.y * 13 - edge * 2.5) - .5);
            float fine = 1 - smoothstep(.025, .025 + max(fwidth(branches), .025), branches);
            float detail = 1 - smoothstep(5, 18, length(worldPosition));
            base.rgb *= mix(1, .78 + .18 * (1 - edge) + .10 * vein + .06 * fine, detail);
            n = normalize(n + vec3(dFdx(vein), 0, dFdy(vein)) * .035 * detail);
        }
    }
    if (surfaceClass == 2u) {
        float distanceFade = 1 - smoothstep(8, 28, length(worldPosition));
        vec2 groundUv = (worldPosition.xz + frame.cameraOffset.xz) * vec2(.5, -.5);
        vec2 soil = groundUv * 64;
        distanceFade *= 1 - smoothstep(.7, 2, max(length(dFdx(soil)), length(dFdy(soil))));
        float grain = terrainNoise(soil);
        vec2 slope = vec2(terrainNoise(soil + vec2(.15, 0)), terrainNoise(soil + vec2(0, .15))) - grain;
        float coarse = terrainNoise(groundUv * .25);
        base.rgb *= .86 + .24 * coarse + (grain - .5) * .19 * distanceFade;
        float strength = .65;
        n = normalize(n + vec3(-slope.x, 0, slope.y) * strength * distanceFade);
    }
    vec3 orm = (flags & 8192u) != 0u ? textureGrad(ormMap, uv, dx, dy).rgb : vec3(1, 1, 0);
    float rough = clamp(orm.g * materialFactors.y, .08, 1), metal = orm.b * materialFactors.x;
    vec3 halfDir = normalize(viewDir + sun);
    float shadow = (flags & 32u) != 0u ? 0 : visibility(n, sun) * barkShadow;
    vec3 lighting = ((flags & 32u) != 0u ? vec3(.003) : frame.ambient.rgb) * orm.r * barkCavity +
                    max(dot(n, sun), 0) * frame.sunColorRain.rgb * shadow;
    if (foliage) {
        // Thin leaves transmit warm sunlight and retain cool, shaded undersides.
        float transmission = pow(max(dot(-sun, viewDir), 0), 4) * .55 + max(dot(-n, sun), 0) * .22;
        lighting += frame.sunColorRain.rgb * shadow * transmission;
    }
    vec3 result = base.rgb * lighting;
    result += mix(vec3(.04), base.rgb, metal) * pow(max(dot(n, halfDir), 0), mix(96, 3, rough)) * (1 - rough * .7) *
              frame.sunColorRain.rgb * shadow;
    for (int i = 0; i < 8; i++)
        if (frame.lightPosition[i].w > 0) {
            vec3 delta = frame.lightPosition[i].xyz - worldPosition;
            float d = length(delta), atten = max(0, 1 - d / frame.lightPosition[i].w);
            result += base.rgb * frame.lightColor[i].rgb * atten * atten * max(.1, dot(n, normalize(delta)));
        }
    if ((flags & 1u) != 0u)
        result = base.rgb;
    if (surfaceClass == 3u && (flags & 2u) != 0u) {
        vec2 water = worldPosition.xz + frame.cameraOffset.xz;
        // Integer frequencies over the 512 m origin grid keep phase continuous when rebasing.
        vec2 k0 = vec2(60, 35) * .0122718463, k1 = vec2(-42, 79) * .0122718463;
        vec2 k2 = vec2(173, 117) * .0122718463;
        float w0 = dot(water, k0) + frame.sunTime.w * 1.1;
        float w1 = dot(water, k1) - frame.sunTime.w * 1.35;
        float w2 = dot(water, k2) + frame.sunTime.w * 2.2;
        vec2 slope = .055 * cos(w0) * k0 * exp(-fwidth(w0) * fwidth(w0)) +
                     .035 * cos(w1) * k1 * exp(-fwidth(w1) * fwidth(w1)) +
                     .009 * cos(w2) * k2 * exp(-fwidth(w2) * fwidth(w2));
        n = normalize(vec3(-slope.x, 1, -slope.y));
        float fresnel = .02 + .98 * pow(1 - max(dot(n, viewDir), 0), 5);
        vec4 clip = frame.vp * vec4(worldPosition, 1);
        vec2 screenUv = clip.xy / clip.w * .5 + .5;
        float behind = textureLod(depthPyramid, screenUv, 0).r;
        float near = frame.atmosphere.z, far = frame.atmosphere.w;
        float floorDistance = near * far / max(.0001, far - behind * (far - near));
        float surfaceDistance = near * far / max(.0001, far - gl_FragCoord.z * (far - near));
        float thickness = clamp(floorDistance - surfaceDistance, 0, 20);
        float absorption = 1 - exp(-thickness * .28);
        vec3 reflection = skyColor(reflect(-viewDir, n));
        vec3 body = mix(vec3(.09, .21, .19), vec3(.018, .075, .085), absorption);
        float sparkle = pow(max(dot(n, normalize(viewDir + sun)), 0), 240) * 2.5;
        float shore = (1 - smoothstep(.1, .8, thickness)) * smoothstep(0, .06, thickness);
        float lap = pow(.5 + .5 * sin(thickness * 17 - frame.sunTime.w * 2.1 + sin(w0)), 6) * shore;
        result = mix(body * (frame.ambient.rgb + frame.sunColorRain.rgb * shadow * .65), reflection, fresnel);
        result += frame.sunColorRain.rgb * sparkle * shadow + vec3(.55, .61, .55) * lap * .45;
        base.a = clamp(.12 + absorption * .75 + fresnel * .75 + lap * .25, .12, .98);
    }
    if ((flags & 32768u) != 0u) {
        // Complementary coverage keeps the incoming/outgoing LODs from leaving holes.
        float noise = fract(52.9829189 * fract(dot(floor(gl_FragCoord.xy), vec2(.06711056, .00583715)) + lodTransition.w * .0001));
        float incoming = clamp(lodTransition.y * .02, .75, 4), outgoing = clamp(lodTransition.z * .02, .75, 4);
        if (lodTransition.y > 0 && noise >= smoothstep(lodTransition.y - incoming, lodTransition.y + incoming, lodTransition.x))
            discard;
        if (noise < smoothstep(lodTransition.z - outgoing, lodTransition.z + outgoing, lodTransition.x))
            discard;
    }
    float fog = 1 - exp(-length(worldPosition) * frame.skyFog.w);
    if ((flags & 40u) != 0u)
        fog = 0;
    outColor = vec4(mix(result, frame.skyFog.rgb, fog), base.a);
    outSelection.a = base.a;
}
