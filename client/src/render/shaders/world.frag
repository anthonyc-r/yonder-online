#version 450
#extension GL_GOOGLE_include_directive : require
#ifdef TERRAIN_EARLY_DEPTH
layout(early_fragment_tests) in;
#endif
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
layout(location = 9) in float localHeight;
layout(set = 0, binding = 6, std430) readonly buffer TerrainPages { uint terrain[]; };
#include "frame.glsl"
#include "water.glsl"
layout(set = 1, binding = 0) uniform sampler2D albedo;
layout(set = 1, binding = 1) uniform sampler2D normalMap;
layout(set = 1, binding = 2) uniform sampler2D ormMap;
layout(set = 1, binding = 3) uniform sampler2DArray terrainAlbedo;
layout(set = 1, binding = 4) uniform sampler2DArray terrainDetail;
layout(set = 0, binding = 5) uniform sampler2DArrayShadow shadowMap;
layout(set = 0, binding = 8) uniform sampler2D depthPyramid;
layout(set = 0, binding = 9) uniform sampler2D opaqueColor;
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
struct GroundBlend { uvec4 layers; vec4 weights; };
GroundBlend groundBlend(vec2 uv, vec2 dx, vec2 dy) {
    vec2 tile = uv * .5 - .5, f = fract(tile);
    ivec2 cell = ivec2(floor(tile));
    uint first = terrainPage * 2245u + 1089u + uint(cell.y + 1) * 34u + uint(cell.x + 1);
    GroundBlend blend;
    blend.layers = uvec4(terrain[first], terrain[first + 1], terrain[first + 34], terrain[first + 35]) & 255u;
    blend.weights = vec4(1, 0, 0, 0);
    if (all(equal(blend.layers, uvec4(blend.layers.x)))) return blend;
    vec2 worldUv = (worldPosition.xz + frame.cameraOffset.xz) * vec2(.5, -.5);
    float breakup = (terrainNoise(worldUv * 4) - .5) * .15 + (terrainNoise(worldUv) - .5) * .12;
    vec2 fblend = smoothstep(vec2(.30), vec2(.70), f + breakup);
    blend.weights = vec4((1 - fblend.x) * (1 - fblend.y), fblend.x * (1 - fblend.y),
                        (1 - fblend.x) * fblend.y, fblend.x * fblend.y);
    vec4 height;
    for (int i = 0; i < 4; ++i)
        height[i] = textureGrad(terrainDetail, vec3(uv, float(blend.layers[i])), dx, dy).a * .22 + blend.weights[i];
    float top = max(max(height.x, height.y), max(height.z, height.w));
    blend.weights *= max(height - top + .28, 0);
    blend.weights /= max(dot(blend.weights, vec4(1)), .00001);
    // Merge repeated layers: soil/grass transitions usually need two samples, not four.
    for (int i = 1; i < 4; ++i)
        for (int j = 0; j < i; ++j)
            if (blend.layers[i] == blend.layers[j]) {
                blend.weights[j] += blend.weights[i];
                blend.weights[i] = 0;
                break;
            }
    return blend;
}
vec4 groundSample(sampler2DArray map, GroundBlend blend, vec2 uv, vec2 dx, vec2 dy) {
    vec4 value = vec4(0);
    for (int i = 0; i < 4; ++i)
        if (blend.weights[i] > 0)
            value += textureGrad(map, vec3(uv, float(blend.layers[i])), dx, dy) * blend.weights[i];
    return value;
}
vec3 skyColor(vec3 direction) {
    float elevation = max(0, direction.y), haze = pow(1 - elevation, 4);
    vec3 color = mix(frame.skyFog.rgb * .65, frame.skyFog.rgb * 1.18, haze);
    vec3 solarAxis = normalize(frame.sunSky.xyz), lunarAxis = normalize(frame.moonSky.xyz);
    float sun = max(dot(direction, solarAxis), 0), moon = max(dot(direction, lunarAxis), 0);
    float highSun = smoothstep(.02, .5, solarAxis.y);
    vec3 sunTint = mix(vec3(1.2, .26, .055), vec3(1.2, 1.08, .86), highSun);
    float twilight = smoothstep(-.20, -.02, solarAxis.y) * (1 - smoothstep(.03, .5, solarAxis.y));
    // A broad red horizon persists after the disc sets, strongest toward the sun.
    float horizon = pow(1 - elevation, 3);
    vec3 sunsetGlow = vec3(.65, .12, .035) * twilight * horizon * (.15 + .85 * pow(sun, 3)) *
                      (1 - frame.sunColorRain.w * .75);
    color += sunsetGlow;
    color += sunTint * frame.sunSky.w * (pow(sun, 96) * .15 + smoothstep(.9995, .9998, sun));
    float disc = smoothstep(.9995, .9998, moon);
    if (frame.moonSky.w > 0 && disc > 0) {
        vec3 right = normalize(cross(vec3(0, 1, 0), lunarAxis)), up = cross(lunarAxis, right);
        vec2 face = vec2(dot(direction, right), dot(direction, up)) / .025;
        float z = sqrt(max(0, 1 - dot(face, face)));
        float phaseAngle = frame.celestial.x * 6.28318531;
        float lit = face.x * sin(phaseAngle) - z * cos(phaseAngle);
        disc *= smoothstep(-.035, .035, lit);
        color += vec3(.72, .80, 1) * frame.moonSky.w * disc;
    }
    vec2 cloudUv = direction.xz / max(.12, elevation) * 1.5 + vec2(frame.sunTime.w * .004, 0);
    float clouds = noise(cloudUv) * .6 + noise(cloudUv * 2.1) * .28 + noise(cloudUv * 4.3) * .12;
    float coverage = smoothstep(.58 - frame.sunColorRain.w * .2, .8, clouds) * smoothstep(.03, .25, elevation);
    color = mix(color, frame.skyFog.rgb * mix(1.25, .55, frame.sunColorRain.w) + sunsetGlow * .7, coverage);
    float night = frame.celestial.w * frame.celestial.z;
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
        outColor = vec4(frame.skyFog.rgb * .5 + (frame.ambient.rgb + frame.sunColorRain.rgb) * .35,
                        .18 * frame.sunColorRain.w);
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
                vec3 tangent = normalize(scaledT * sign(determinant));
                tangent = normalize(tangent - n * dot(tangent, n));
                vec3 bitangent = normalize(cross(n, tangent));
                bitangent *= sign(dot(bitangent, scaledB * sign(determinant)));
                tangentFrame = mat3(tangent, bitangent, n);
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
    vec4 groundData = vec4(.5, .5, .9, .5);
    vec4 base;
    if (surfaceClass == 2u) {
        GroundBlend blend = groundBlend(uv, dx, dy);
        float footprint = max(length(dx), length(dy)) * float(textureSize(terrainDetail, 0).x);
        float reliefWeight = (1 - smoothstep(3, 8, length(worldPosition))) *
                             (1 - smoothstep(2, 5, footprint)) * smoothstep(.08, .3, dot(n, viewDir));
        const float depths[6] = float[6](.010, .014, .006, .013, .024, .013);
        float metres = 0;
        for (int i = 0; i < 4; ++i) metres += depths[blend.layers[i]] * blend.weights[i];
        // A bounded eight-step height ray; UVs are two metres per repeat. The
        // material footprint stays anchored to the original tile across the ray.
        if (reliefWeight > .001) {
            vec2 ray = vec2(viewDir.x, -viewDir.z) / max(.15, viewDir.y) * metres * .5 * reliefWeight;
            ray = clamp(ray, vec2(-.06), vec2(.06));
            vec2 delta = ray / 8;
            float depth = 0, surface = 1 - groundSample(terrainDetail, blend, uv, dx, dy).a;
            float previous = surface;
            for (int i = 0; i < 8 && depth < surface; ++i) {
                previous = surface;
                uv -= delta;
                depth += .125;
                surface = 1 - groundSample(terrainDetail, blend, uv, dx, dy).a;
            }
            float after = depth - surface, before = previous - (depth - .125);
            uv += delta * clamp(after / max(.00001, after + before), 0, 1);
        }
        base = groundSample(terrainAlbedo, blend, uv, dx, dy) * tint;
        groundData = groundSample(terrainDetail, blend, uv, dx, dy);
        vec2 slopes = (groundData.xy * 2 - 1) * .42;
        vec3 t = normalize(vec3(1, -n.x / max(.1, n.y), 0)), b = normalize(cross(n, t));
        n = normalize(t * slopes.x + b * slopes.y + n * sqrt(max(.01, 1 - dot(slopes, slopes))));
        // Large, slow colour variation breaks repetition without noisy per-pixel grain work.
        vec2 worldUv = (worldPosition.xz + frame.cameraOffset.xz) * .08;
        float macro = terrainNoise(worldUv) * .65 + terrainNoise(worldUv * 2) * .35;
        base.rgb *= .82 + .30 * macro;
    } else base = textureGrad(albedo, uv, dx, dy) * tint;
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
    bool barkSurface = (flags & 524288u) != 0u && (flags & 67584u) == 0u && texCoord.x < .5;
    float barkAge = fract(lodTransition.w * .6180339);
    if (barkSurface) {
        vec2 weatherUv = vec2(texCoord.x * 11, texCoord.y * 1.7) + barkAge * 19;
        float mottling = noise(weatherUv) * .65 + noise(weatherUv * 3) * .35;
        vec3 tone = mix(vec3(.72, .79, .82), vec3(1.13, .93, .69), barkAge);
        base.rgb *= tone * (.86 + .28 * mottling);
        float mossHeight = 1 - smoothstep(.25, 1.1 + barkAge * 1.8, localHeight);
        float shadedSide = .5 + .5 * dot(n, normalize(vec3(-.4, 0, .9)));
        float moss = smoothstep(.43, .72, mottling + shadedSide * .18) * mossHeight *
                     smoothstep(.25, .75, fract(barkAge * 7.13)) * .55;
        base.rgb = mix(base.rgb, vec3(.09, .145, .035) * (.65 + mottling * .65), moss);
    }
    if (base.a < .35 && (flags & 18u) == 0u)
        discard;
    if (validBasis) {
        vec3 map = textureGrad(normalMap, uv, dx, dy).xyz * 2 - 1;
        map.xy *= materialFactors.z * mix(1, 1.2, barkWeight) * (barkSurface ? mix(.85, 1.12, barkAge) : 1);
        n = normalize(tangentFrame * map);
    }
    bool foliage = (flags & 133120u) != 0u || ((flags & 32768u) != 0u && texCoord.x >= .5);
    if (foliage) {
        if (!gl_FrontFacing) n = -n;
        float variation = fract(lodTransition.w * .6180339);
        base.rgb *= mix(vec3(.78, .94, .82), vec3(1.12, 1.02, .76), variation);
    }
    vec3 orm = (flags & 8192u) != 0u ? textureGrad(ormMap, uv, dx, dy).rgb : vec3(1, 1, 0);
    float plantTransmission = 1;
    if ((flags & 131072u) != 0u) {
        // Atlas panels distinguish thin leaves/petals from opaque caps and stems.
        int tissue = int(texCoord.x * 4);
        vec2 leafUv = vec2(fract(texCoord.x * 4), texCoord.y);
        plantTransmission = tissue < 2 ? mix(.35, 1, smoothstep(.015, .09, abs(leafUv.x - .5))) : .06;
        orm.r *= mix(.62, 1, smoothstep(0, .3, localHeight));
    }
    if (surfaceClass == 2u) {
        orm = vec3(mix(.74, 1, groundData.a), groundData.b, 0);
        // Damp soil darkens and smooths close to the water line, continuously across materials.
        float wet = (1 - smoothstep(.04, .45, worldPosition.y + frame.atmosphere.y - frame.ambient.w)) * .65;
        base.rgb *= 1 - wet * .32;
        orm.g = mix(orm.g, .34, wet);
    }
    float rough = clamp(orm.g * materialFactors.y, .08, 1), metal = orm.b * materialFactors.x;
    if (barkSurface) rough = clamp(rough * mix(.9, 1.12, barkAge), .65, 1);
    vec3 halfDir = normalize(viewDir + sun);
    float shadow = (flags & 32u) != 0u ? 0 : visibility(n, sun) * barkShadow;
    vec3 lighting = ((flags & 32u) != 0u ? vec3(.003) : frame.ambient.rgb) * orm.r * barkCavity +
                    max(dot(n, sun), 0) * frame.sunColorRain.rgb * shadow;
    if (foliage) {
        // Thin leaves transmit warm sunlight and retain cool, shaded undersides.
        float transmission = pow(max(dot(-sun, viewDir), 0), 4) * .55 + max(dot(-n, sun), 0) * .22;
        lighting += frame.sunColorRain.rgb * shadow * transmission * plantTransmission;
    }
    vec3 result = base.rgb * lighting;
    if (surfaceClass == 2u || (flags & 131072u) != 0u) {
        float nl = max(dot(n, sun), 0), nv = max(dot(n, viewDir), .001), nh = max(dot(n, halfDir), 0);
        float a2 = pow(rough, 4), denominator = nh * nh * (a2 - 1) + 1;
        float distribution = a2 / max(.00001, 3.14159 * denominator * denominator);
        float k = (rough + 1) * (rough + 1) * .125;
        float geometry = nv / (nv * (1 - k) + k) * nl / max(.001, nl * (1 - k) + k);
        float fresnel = .035 + .965 * pow(1 - max(dot(viewDir, halfDir), 0), 5);
        result += min(2, distribution * geometry * fresnel / max(.001, 4 * nv * nl)) * nl * frame.sunColorRain.rgb * shadow;
    } else {
        result += mix(vec3(.04), base.rgb, metal) * pow(max(dot(n, halfDir), 0), mix(96, 3, rough)) * (1 - rough * .7) *
                  frame.sunColorRain.rgb * shadow;
    }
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
        vec3 wave = waterWaves(water, frame.sunTime.w);
        // Analytic projected footprint stays continuous across grid triangles.
        float projectionScale = length(vec3(frame.vp[0][1], frame.vp[1][1], frame.vp[2][1]));
        float waveFootprint = 2 * length(worldPosition) /
            (float(textureSize(opaqueColor, 0).y) * projectionScale * max(.05, abs(viewDir.y)));
        wave.yz *= localHeight / (1 + waveFootprint * waveFootprint * .3);
        vec2 flow = water * 2 + vec2(-.13, .08) * frame.sunTime.w;
        float ripple = terrainNoise(flow) + .4 * terrainNoise(flow * 4 - frame.sunTime.w * .15);
        vec2 micro = vec2(terrainNoise(flow + vec2(.12, 0)), terrainNoise(flow + vec2(0, .12))) - terrainNoise(flow);
        float detail = 1 - smoothstep(.2, .5, waveFootprint * 2);
        n = normalize(vec3(-wave.y - micro.x * detail * .38, 1, -wave.z - micro.y * detail * .38));
        float fresnel = .02 + .98 * pow(1 - max(dot(n, viewDir), 0), 5);
        vec4 clip = frame.vp * vec4(worldPosition, 1);
        vec2 screenUv = clip.xy / clip.w * .5 + .5;
        float behind = textureLod(depthPyramid, screenUv, 0).r;
        float floorDistance = viewDepth(behind);
        float surfaceDistance = viewDepth(gl_FragCoord.z);
        float thickness = clamp(floorDistance - surfaceDistance, 0, 30);
        // Reject distortion across foreground silhouettes; the water cannot refract an object above it.
        vec2 refractUv = clamp(screenUv + n.xz * .012 * min(thickness, 2), .001, .999);
        if (textureLod(depthPyramid, refractUv, 0).r > gl_FragCoord.z) refractUv = screenUv;
        vec3 refracted = textureLod(opaqueColor, refractUv, 0).rgb;
        vec3 transmission = exp(-vec3(.38, .12, .075) * thickness);
        vec3 body = vec3(.018, .095, .09) * (frame.ambient.rgb + frame.sunColorRain.rgb * shadow * .6);
        vec3 reflectedRay = reflect(-viewDir, n), reflection = skyColor(reflectedRay);
        // Short screen-space ray march reuses opaque color/depth; offscreen rays fall back to the sky.
        float previous = .12;
        if (fresnel > .045) for (int step = 1; step <= 12; ++step) {
            float travel = .12 + float(step * step) * .22;
            vec3 probe = worldPosition + n * .10 + reflectedRay * travel;
            vec4 projected = frame.vp * vec4(probe, 1);
            vec2 sampleUv = projected.xy / projected.w * .5 + .5;
            if (projected.w <= 0 || any(lessThan(sampleUv, vec2(.002))) || any(greaterThan(sampleUv, vec2(.998)))) break;
            float sampleDepth = textureLod(depthPyramid, sampleUv, 0).r;
            float sceneDistance = viewDepth(sampleDepth);
            float gap = projected.w - sceneDistance;
            if (gap > 0 && gap < 1.2 + travel * .025) {
                float lo = previous, hi = travel;
                for (int refine = 0; refine < 3; ++refine) {
                    float mid = (lo + hi) * .5;
                    vec4 q = frame.vp * vec4(worldPosition + n * .10 + reflectedRay * mid, 1);
                    vec2 uv = clamp(q.xy / q.w * .5 + .5, .001, .999);
                    float d = textureLod(depthPyramid, uv, 0).r;
                    if (q.z / q.w < d) hi = mid; else lo = mid;
                }
                vec4 hit = frame.vp * vec4(worldPosition + n * .10 + reflectedRay * hi, 1);
                sampleUv = clamp(hit.xy / hit.w * .5 + .5, .001, .999);
                float edge = min(min(sampleUv.x, 1 - sampleUv.x), min(sampleUv.y, 1 - sampleUv.y));
                reflection = mix(reflection, textureLod(opaqueColor, sampleUv, 0).rgb, smoothstep(0, .08, edge));
                break;
            }
            previous = travel;
        }
        float sparkle = pow(max(dot(n, normalize(viewDir + sun)), 0), 180) * 2;
        float shallowDepth = thickness * max(.12, abs(viewDir.y));
        float shore = (1 - smoothstep(.035, .38, shallowDepth)) * smoothstep(0, .012, shallowDepth);
        float lap = smoothstep(.54, .85, ripple * .65 + .35 * sin(shallowDepth * 27 - frame.sunTime.w * 2.4 + wave.x * 8)) * shore;
        result = mix(refracted * transmission + body * (1 - transmission), reflection, fresnel);
        result += frame.sunColorRain.rgb * sparkle * shadow;
        result = mix(result, vec3(.65, .70, .65) * (frame.ambient.rgb + frame.sunColorRain.rgb * shadow), lap * .65);
        // Subpixel/depth-soft shoreline: no opaque polygon edge against sloping land.
        base.a = smoothstep(0, .045, shallowDepth);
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
