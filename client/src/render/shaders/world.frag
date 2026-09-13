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
layout(location = 10) in vec4 rockBroad;
layout(location = 11) in vec4 rockJoints;
layout(set = 0, binding = 6, std430) readonly buffer TerrainPages { uint terrain[]; };
#include "frame.glsl"
#include "water.glsl"
#include "local-shadow.glsl"
#include "surface-effects.glsl"
layout(set = 1, binding = 0) uniform sampler2D albedo;
layout(set = 1, binding = 1) uniform sampler2D normalMap;
layout(set = 1, binding = 2) uniform sampler2D ormMap;
layout(set = 1, binding = 3) uniform sampler2DArray terrainAlbedo;
layout(set = 1, binding = 4) uniform sampler2DArray terrainDetail;
#include "terrain-rock.glsl"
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
float periodicGroundNoise(vec2 p, float period) {
    vec2 cell = floor(p), f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(hash(mod(cell, period)), hash(mod(cell + vec2(1, 0), period)), f.x),
               mix(hash(mod(cell + vec2(0, 1), period)), hash(mod(cell + vec2(1), period)), f.x), f.y);
}
float terrainNoise(vec2 p) { return periodicGroundNoise(p, 32); }
struct GroundBlend { uvec4 layers; vec4 weights; };
GroundBlend groundCornerBlend(uvec4 layers, vec2 f, float breakup) {
    // Interpolate across the whole centre-to-centre cell. Narrow independent
    // X/Y ramps turn mixed corners into rectangular steps. Pin the warp at cell
    // edges so adjacent cells (including page borders) agree on their weights.
    f = smoothstep(vec2(0), vec2(1), f + breakup * 4 * f * (1 - f));
    GroundBlend blend;
    blend.layers = layers;
    blend.weights = vec4((1-f.x)*(1-f.y), f.x*(1-f.y), (1-f.x)*f.y, f.x*f.y);
    // Combine a material's corner coverage BEFORE height competition. Otherwise
    // three matching corners compete separately and cannot round the odd corner.
    for (int i = 1; i < 4; ++i) for (int j = 0; j < i; ++j)
        if (blend.layers[i] == blend.layers[j]) {
            blend.weights[j] += blend.weights[i]; blend.weights[i] = 0; break;
        }
    return blend;
}
GroundBlend groundBlend(vec2 uv, vec2 dx, vec2 dy) {
    if ((flags & 33554432u) != 0u) {
        GroundBlend distant;
        // A small overview texture holds discrete material IDs. Sampling the
        // lattice, rather than interpolating mesh vertex IDs, keeps shorelines
        // stable as quadtree triangles change size and direction.
        vec2 lattice = uv / (2 * float(max(terrainMaterial, 1u)));
        ivec2 extent = textureSize(albedo, 0), cell = clamp(ivec2(floor(lattice)), ivec2(0), max(extent - 2, 0));
        vec2 f = clamp(lattice - vec2(cell), 0, 1);
        distant.layers = uvec4(round(vec4(texelFetch(albedo, cell, 0).r,
            texelFetch(albedo, min(cell + ivec2(1, 0), extent - 1), 0).r,
            texelFetch(albedo, min(cell + ivec2(0, 1), extent - 1), 0).r,
            texelFetch(albedo, min(cell + 1, extent - 1), 0).r) * 255));
        float breakup = (terrainNoise((worldPosition.xz + frame.cameraOffset.xz) * .125) - .5) * .12;
        return groundCornerBlend(distant.layers, f, breakup);
    }
    vec2 tile = uv * .5 - .5, f = fract(tile);
    ivec2 cell = ivec2(floor(tile));
    uint first = terrainPage * 6601u + 1089u + uint(cell.y + 1) * 34u + uint(cell.x + 1);
    GroundBlend blend;
    blend.layers = uvec4(terrain[first], terrain[first + 1], terrain[first + 34], terrain[first + 35]) & 255u;
    blend.weights = vec4(1, 0, 0, 0);
    if (all(equal(blend.layers, uvec4(blend.layers.x)))) return blend;
    vec2 worldUv = (worldPosition.xz + frame.cameraOffset.xz) * vec2(.5, -.5);
    float breakup = (terrainNoise(worldUv * 4) - .5) * .15 + (terrainNoise(worldUv) - .5) * .12;
    blend = groundCornerBlend(blend.layers, f, breakup);
    vec4 height = vec4(-1);
    for (int i = 0; i < 4; ++i)
        if (blend.weights[i] > 0)
            height[i] = textureGrad(terrainDetail, vec3(uv, float(blend.layers[i])), dx, dy).a * .22 + blend.weights[i];
    float top = max(max(height.x, height.y), max(height.z, height.w));
    blend.weights *= max(height - top + .28, 0);
    blend.weights /= max(dot(blend.weights, vec4(1)), .00001);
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
// GGX / Smith / Schlick, shared by mine sunlight and finite-radius local lights.
// See https://google.github.io/filament/Filament.md.html#materialsystem
vec3 mineSpecular(vec3 n, vec3 v, vec3 l, float rough, vec3 f0) {
    vec3 h = normalize(v + l);
    float nl = max(dot(n, l), 0), nv = max(dot(n, v), .001), nh = max(dot(n, h), 0);
    float a2 = pow(rough, 4), denominator = nh * nh * (a2 - 1) + 1;
    float distribution = a2 / max(.00001, 3.14159 * denominator * denominator);
    float k = (rough + 1) * (rough + 1) * .125;
    float geometry = nv / (nv * (1 - k) + k) * nl / max(.001, nl * (1 - k) + k);
    vec3 fresnel = f0 + (1 - f0) * pow(1 - max(dot(v, h), 0), 5);
    return min(vec3(3), distribution * geometry * fresnel / max(.001, 4 * nv * nl)) * nl;
}
void main() {
    outSelection = vec4((flags & 4u) != 0u ? 1 : 0, 0, 0, 1);
    if ((flags & 16384u) != 0u) {
        // Outline the four parametric sides, not the visible selection silhouette:
        // foreground grass and rocks must never introduce interior contour lines.
        vec2 pixelsToSide = min(texCoord, vec2(1) - texCoord) / max(fwidth(texCoord), vec2(1e-6));
        float coverage = 1.0 - smoothstep(1.0, 2.0, min(pixelsToSide.x, pixelsToSide.y));
        if (coverage <= 0.0) discard;
        outColor = vec4(.015, .8, .55, coverage);
        outSelection = vec4(0);
        return;
    }
    if (surfaceClass == 0u && (flags & 512u) != 0u) {
        outColor = vec4(skyColor(normalize(worldPosition)), 1);
        return;
    }
    if ((flags & 64u) != 0u) {
        float rain = frame.sunColorRain.w;
        float edge = 1 - smoothstep(.15, 1, abs(texCoord.x));
        float tail = smoothstep(0, .08, texCoord.y) * (1 - smoothstep(.35, 1, texCoord.y));
        float distance = length(worldPosition);
        float alpha = edge * tail * mix(.20, .50, rain) * smoothstep(.35, 1.2, distance) *
                      (1 - smoothstep(9, 15, distance));
        vec4 clip = frame.vp * vec4(worldPosition, 1);
        float behind = textureLod(depthPyramid, clip.xy / clip.w * .5 + .5, 0).r;
        alpha *= clamp((viewDepth(behind) - viewDepth(gl_FragCoord.z)) / .12, 0, 1);
        if (alpha < .003) discard;
        vec3 light = frame.skyFog.rgb * .65 + (frame.ambient.rgb + frame.sunColorRain.rgb) * .55;
        for (int i = 0; i < 8; ++i) {
            float radius = frame.lightPosition[i].w;
            if (radius <= 0) continue;
            float d = length(frame.lightPosition[i].xyz - worldPosition);
            light += frame.lightColor[i].rgb * pow(max(0, 1 - d / radius), 2) / (1 + d * d);
        }
        outColor = vec4(light, alpha);
        outSelection.a = alpha;
        return;
    }
    if ((flags & 1024u) != 0u) {
        // Advected turbulent tongues and tiny rising hot particles, evaluated on GPU.
        float time = frame.sunTime.w + tint.a;
        float y = texCoord.y, x = texCoord.x - .5;
        float drift = (noise(vec2(y * 5 - time * 3, time * .7)) - .5) * .32 * y;
        float width = .34 * pow(max(0, 1 - y), .8) * smoothstep(0, .12, y);
        float edge = abs(x + drift) / max(.001, width);
        float alpha = (1 - smoothstep(.45, 1, edge)) * (1 - smoothstep(.72, 1, y));
        float core = (1 - smoothstep(.05, .62, edge)) * (1 - smoothstep(.20, .65, y));
        vec3 fire = mix(vec3(1, .18, .015), vec3(1, .72, .20), 1 - edge);
        fire = mix(fire, vec3(1, .96, .72), core);
        fire = mix(vec3(.15, .25, .85), fire, smoothstep(0, .12, y));
        for (int i = 0; i < 3; ++i) {
            float seed = float(i) * 7.13 + tint.a, life = fract(time * (.65 + float(i) * .13) + seed);
            vec2 center = vec2(sin(seed + life * 5) * .23 * life, .28 + life * .7);
            float spark = 1 - smoothstep(.012, .035, length((vec2(x,y) - center) * vec2(1, .6)));
            float hot = spark * sin(life * 3.14159) * .4;
            fire = mix(fire, vec3(1, .65, .12), hot);
            alpha = max(alpha, hot);
        }
        vec4 flameClip = frame.vp * vec4(worldPosition, 1);
        float behind = textureLod(depthPyramid, flameClip.xy / flameClip.w * .5 + .5, 0).r;
        alpha *= clamp((viewDepth(behind) - viewDepth(gl_FragCoord.z)) / .025, 0, 1);
        if (alpha < .01) discard;
        outColor = vec4(fire, alpha);
        outSelection.a = alpha;
        return;
    }
    if ((flags & 4194304u) != 0u) {
        float rain = frame.sunColorRain.w, life = localHeight;
        float seed = tint.a;
        if (seed > rain * rain || length(worldPosition.xz) > 10) discard;
        vec2 p = texCoord * 2 - 1;
        float r = length(p);
        float ring = 1 - smoothstep(.05, .20, abs(r - .65));
        float crown = pow(max(0, cos(atan(p.y, p.x) * 7 + seed * 20)), 8) *
                      (1 - smoothstep(.05, .20, abs(r - .9))) * (1 - life);
        float alpha = max(ring, crown) * (1 - life) * .28 * rain;
        alpha *= 1 - smoothstep(6, 10, length(worldPosition.xz));
        if (alpha < .006) discard;
        vec3 light = frame.skyFog.rgb + frame.ambient.rgb * .5;
        outColor = vec4(light, alpha);
        outSelection.a = alpha;
        return;
    }
    if ((flags & 2097152u) != 0u) {
        vec2 p = texCoord * 2 - 1;
        float life = localHeight;
        float alpha = max(0, 1 - dot(p, p));
        alpha = alpha * alpha * sin(life * 3.14159) * .15 * frame.surfaceWeather.w * (1 - frame.surfaceWeather.x);
        alpha *= 1 - smoothstep(6, 10, length(worldPosition.xz));
        vec4 clip = frame.vp * vec4(worldPosition, 1);
        float behind = textureLod(depthPyramid, clip.xy / clip.w * .5 + .5, 0).r;
        alpha *= clamp((viewDepth(behind) - viewDepth(gl_FragCoord.z)) / .08, 0, 1);
        if (alpha < .002) discard;
        vec3 light = frame.ambient.rgb + frame.sunColorRain.rgb * visibility(vec3(0, 1, 0), frame.sunTime.xyz);
        outColor = vec4(vec3(.48, .36, .22) * light, alpha);
        outSelection.a = alpha;
        return;
    }
    if ((flags & 1048576u) != 0u) {
        float distance = length(worldPosition.xz);
        if (distance > 10) discard;
        vec3 view = normalize(-worldPosition);
        float h = localHeight;
        vec2 world = worldPosition.xz + frame.cameraOffset.xz;
        vec3 n = normalize(worldNormal);
        // A shallow central fold and longitudinal veins catch light without a
        // glossy plastic surface. Variation stays fixed in world space.
        vec3 side = normalize(vec3(n.z, 0, -n.x));
        n = normalize(n + side * (texCoord.x - .5) * .6);
        if (dot(n, view) < 0) n = -n;
        vec3 sun = normalize(frame.sunTime.xyz);
        float shade = visibility(n, sun);
        float transmission = pow(max(dot(-sun, view), 0), 3) * .42;
        float variation = terrainNoise(world * .1875);
        vec3 color = tint.rgb * mix(.80, 1.12, variation);
        float vein = .94 + .06 * cos(texCoord.x * 37 + sin(texCoord.y * 11));
        float dryTip = smoothstep(.72, 1, texCoord.y) * smoothstep(.58, .78, variation);
        color = mix(color, vec3(.34, .29, .12), dryTip * .75);
        color *= vein * mix(.42, 1, smoothstep(0, .7, h));
        color *= 1 - frame.surfaceWeather.x * .18;
        vec3 lighting = frame.ambient.rgb + frame.sunColorRain.rgb * shade * (.22 + max(dot(n, sun), 0) * .65 + transmission);
        for (int i = 0; i < 8; ++i) {
            vec3 delta = frame.lightPosition[i].xyz - worldPosition;
            float d = length(delta), radius = frame.lightPosition[i].w;
            if (radius <= 0 || d >= radius) continue;
            float attenuation = pow(1 - d / radius, 2) / (1 + d * d * .65);
            float shadow = frame.lightColor[i].w > 0 ? localVisibility(worldPosition, n) : 1;
            lighting += frame.lightColor[i].rgb * attenuation * shadow * (.3 + .7 * max(dot(n, delta / max(d, .001)), 0));
        }
        outColor = vec4(mix(color * lighting, frame.skyFog.rgb, 1 - exp(-length(worldPosition) * frame.skyFog.w)), 1);
        return;
    }
    vec2 uv = texCoord, dx = dFdx(texCoord), dy = dFdy(texCoord);
    vec3 n = normalize(worldNormal), viewDir = normalize(-worldPosition), sun = normalize(frame.sunTime.xyz);
    bool mineSurface = (flags & 134217728u) != 0u;
    float barkWeight = 0, barkCavity = 1, barkShadow = 1;
    float mineReliefDepth = 0;
    vec2 mineUvPerMetre = vec2(0);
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
                if (surfaceClass == 1u && materialFactors.w > 0 && (mineSurface || texCoord.x < .5)) {
                    vec2 texels = vec2(textureSize(normalMap, 0));
                    float footprint = max(length(dx * texels), length(dy * texels));
                    barkWeight = (1 - smoothstep(5, 16, length(worldPosition))) *
                                 (1 - smoothstep(2, 6, footprint)) * smoothstep(.12, .35, dot(n, viewDir));
                    // Keep rays inside the bark half of the atlas and avoid UV seams.
                    if (!mineSurface) barkWeight *= smoothstep(0, .015, min(texCoord.x, .5 - texCoord.x));
                    if (barkWeight > .001) {
                        vec2 uvPerMetre = abs(determinant) / vec2(length(t), length(b));
                        vec3 viewTS = transpose(tangentFrame) * viewDir;
                        vec2 ray = viewTS.xy / max(.12, viewTS.z) * uvPerMetre * materialFactors.w * barkWeight;
                        vec2 border = .5 / texels;
                        vec2 lo = vec2(border.x, -1e6), hi = vec2(.5 - border.x, 1e6);
                        if (mineSurface) { lo = vec2(-1e6); hi = vec2(1e6); }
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
                        if (mineSurface) { mineReliefDepth = depth; mineUvPerMetre = uvPerMetre; }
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
    float sandWeight = 0, soilWeight = 0, puddle = 0, rockCavity = 1;
    vec4 base;
    if (surfaceClass == 2u) {
        GroundBlend blend = groundBlend(uv, dx, dy);
        if ((flags & 16777216u) != 0u) {
            uint layer = localHeight > 1.5 ? 4u : terrainMaterial;
            blend.layers = uvec4(layer);
            blend.weights = vec4(1, 0, 0, 0);
            if (terrainMaterial == 0u && localHeight < 1.5) {
                // Moss follows upward-facing lobes; the flanks expose darker earth.
                float moss = localHeight > .5 ? smoothstep(.35, .85, n.y) : 0;
                blend.layers = uvec4(0, 1, 0, 0);
                blend.weights = vec4(moss, 1 - moss, 0, 0);
            }
        }
        for (int i = 0; i < 4; ++i) {
            if (blend.layers[i] == 2u) sandWeight += blend.weights[i];
            if (blend.layers[i] == 1u || blend.layers[i] == 3u || blend.layers[i] == 5u) soilWeight += blend.weights[i];
        }
        vec3 rockPosition = worldPosition + frame.cameraOffset.xyz;
        vec3 rockDx = dFdx(worldPosition), rockDy = dFdy(worldPosition);
        vec3 geometricNormal = normalize(worldNormal);
        float rockWeight = 0;
        for (int i = 0; i < 4; ++i) if (blend.layers[i] == 4u) rockWeight += blend.weights[i];
        // Exposed bedrock grows in on steep slopes, leaving gentle forest floors
        // and the separate nearby ground-clutter meshes on their existing path.
        float exposure = 1 - smoothstep(.35, .68, abs(geometricNormal.y));
        rockWeight = mix(rockWeight, 1, exposure);
        if ((flags & 16777216u) != 0u) rockWeight = 0;
        float groundDistance = length(worldPosition);
        vec2 worldUv = (worldPosition.xz + frame.cameraOffset.xz) * .0625;
        base = tint;
        // Fully exposed rock replaces this material, so avoid the ground maps,
        // parallax and three colour-noise fields underneath it.
        if (rockWeight < .999) {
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
            float distantFade = smoothstep(48, 320, groundDistance);
            vec2 slopes = (groundData.xy * 2 - 1) * ((flags & 16777216u) != 0u ? .20 : .42) *
                          mix(1, .12, distantFade);
            vec3 t = normalize(vec3(1, -n.x / max(.1, n.y), 0)), b = normalize(cross(n, t));
            n = normalize(t * slopes.x + b * slopes.y + n * sqrt(max(.01, 1 - dot(slopes, slopes))));
            // Large, slow colour variation breaks repetition without noisy per-pixel grain work.
            float macro = terrainNoise(worldUv) * .65 + terrainNoise(worldUv * 2) * .35;
            // Sixty-four-metre patches survive texture minification. Their period
            // divides the 512 m origin rebase, so the shading never jumps on travel.
            float broad = periodicGroundNoise(worldUv * .25, 8);
            base.rgb *= mix(.82 + .30 * macro, .70 + .42 * broad + .16 * macro, distantFade);
            float grassWeight = 0;
            for (int i = 0; i < 4; ++i) if (blend.layers[i] == 0u) grassWeight += blend.weights[i];
            base.rgb *= mix(vec3(1), mix(vec3(.83, .95, 1.04), vec3(1.08, 1, .80), broad),
                            grassWeight * distantFade * .65);
        }
        if ((flags & 16777216u) == 0u && rockWeight > .001) {
            terrainRock(rockPosition, rockDx, rockDy, geometricNormal, rockWeight, base, groundData, n, rockCavity);
            sandWeight *= 1 - exposure;
            soilWeight *= 1 - exposure;
        }
        if (frame.surfaceWeather.y > 0 && groundDistance < 16) {
            vec4 mark = surfaceDisturbance(worldPosition.xz);
            float loose = sandWeight + soilWeight;
            base.rgb *= 1 - mark.x * loose * .16 - mark.w * loose * .12;
            n = normalize(n + vec3(-mark.y, 0, -mark.z) * (.007 * soilWeight + .012 * sandWeight));
            float nearDetail = 1 - smoothstep(4, 10, length(worldPosition));
            // Dry sand saltation and migrating fine ripples; damp sand settles.
            float drySand = sandWeight * (1 - frame.surfaceWeather.x) * nearDetail * (.25 + .75 * frame.surfaceWeather.w);
            vec2 sandAxis = normalize(vec2(.8, .3));
            float phase = dot(worldPosition.xz + frame.cameraOffset.xz, vec2(5722, 2146) * .0122718463) - frame.sunTime.w * .65;
            float ripple = sin(phase + terrainNoise(worldUv * 18) * 3);
            n = normalize(n + vec3(sandAxis.x, 0, sandAxis.y) * ripple * drySand * .055);
            base.rgb *= 1 + ripple * drySand * .025;
        }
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
        orm = vec3(mix(.74, 1, groundData.a) * rockCavity, groundData.b, 0);
        // Damp soil darkens and smooths close to the water line, continuously across materials.
        float wet = (1 - smoothstep(.04, .45, worldPosition.y + frame.atmosphere.y - frame.ambient.w)) * .65;
        wet = max(wet, frame.surfaceWeather.x * (soilWeight + sandWeight * .7));
        base.rgb *= 1 - wet * .40;
        orm.g = mix(orm.g, .29, wet);
        puddle = soilWeight * smoothstep(.55, .95, frame.surfaceWeather.x) *
                 (1 - smoothstep(.25, .52, groundData.a)) * smoothstep(.90, .99, normalize(worldNormal).y) *
                 (1 - smoothstep(30, 100, length(worldPosition)));
        if (puddle > .01) {
            vec2 rainUv = (worldPosition.xz + frame.cameraOffset.xz) * 3;
            vec2 center = vec2(hash(mod(floor(rainUv), 1536)), hash(mod(floor(rainUv) + 7, 1536)));
            vec2 ring = fract(rainUv) - center;
            float radius = length(ring), age = fract(frame.sunTime.w * 1.4 + center.x);
            float ripple = sin(radius * 70 - age * 32) * exp(-abs(radius - age * .6) * 18) *
                           (1 - age) * frame.sunColorRain.w * .035 * sin(fract(rainUv.x) * 3.14159) * sin(fract(rainUv.y) * 3.14159);
            vec3 puddleNormal = normalize(vec3(ring.x * ripple, 1, ring.y * ripple));
            n = normalize(mix(n, puddleNormal, puddle));
            orm.g = mix(orm.g, .10, puddle);
        }
    }
    float rough = clamp(orm.g * materialFactors.y, .08, 1), metal = orm.b * materialFactors.x;
    if (mineSurface) {
        // Large mineral mottling survives minification. Damp stone has a lower
        // roughness, so moving torchlight catches it without making all rock glossy.
        // World-anchored periodic variation joins across cells and survives the
        // renderer's 512 m origin rebases, including vertical shafts.
        vec3 rockPosition = worldPosition + frame.cameraOffset.xyz;
        vec2 rockUv = vec2(rockPosition.x + rockPosition.z, rockPosition.y) * .25;
        float macro = periodicGroundNoise(rockUv, 32) * .65 + periodicGroundNoise(rockUv * 4, 32) * .35;
        float damp = materialFactors.w > .02 ? smoothstep(.52, .78, macro) * .72 : 0;
        base.rgb *= (.85 + .26 * macro) * (1 - damp * .26);
        rough = mix(rough, .26, damp);
        // Geometric specular AA bounds shimmering from fine normals at distance.
        vec3 nx = dFdx(n), ny = dFdy(n);
        rough = clamp(sqrt(rough * rough + min(.18, .35 * (dot(nx, nx) + dot(ny, ny)))), .22, 1);
    }
    if (barkSurface) rough = clamp(rough * mix(.9, 1.12, barkAge), .65, 1);
    vec3 halfDir = normalize(viewDir + sun);
    vec3 shadowNormal = mineSurface ? normalize(worldNormal) : n;
    float shadow = (flags & 32u) != 0u ? 0 : visibility(shadowNormal, sun) * barkShadow;
    vec3 lighting = ((flags & 32u) != 0u ? vec3(.003) : frame.ambient.rgb) * orm.r * barkCavity +
                    max(dot(n, sun), 0) * frame.sunColorRain.rgb * shadow;
    if (foliage) {
        // Thin leaves transmit warm sunlight and retain cool, shaded undersides.
        float transmission = pow(max(dot(-sun, viewDir), 0), 4) * .55 + max(dot(-n, sun), 0) * .22;
        lighting += frame.sunColorRain.rgb * shadow * transmission * plantTransmission;
    }
    vec3 result = base.rgb * lighting;
    if (mineSurface) {
        result += mineSpecular(n, viewDir, sun, rough, vec3(.04)) * frame.sunColorRain.rgb * shadow;
    } else if (surfaceClass == 2u || (flags & 131072u) != 0u) {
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
            if (atten > 0) {
                vec3 lightDir = delta / max(d, .0001);
                float shadow = frame.lightColor[i].w > 0 && (flags & 8u) == 0u ? localVisibility(worldPosition, shadowNormal) : 1;
                if (mineSurface && i == 0 && barkWeight > .001) {
                    // Four close-range height probes let the primary torch shade
                    // inside fractures too; geometry supplies the larger shadows.
                    vec3 lightTS = transpose(tangentFrame) * lightDir;
                    if (lightTS.z > .1) {
                        vec2 ray = lightTS.xy / lightTS.z * mineUvPerMetre * materialFactors.w * barkWeight;
                        for (int probe = 1; probe <= 4; ++probe) {
                            float rise = mineReliefDepth * float(probe) * .25;
                            float blocker = 1 - textureGrad(normalMap, uv + ray * rise, dx, dy).a;
                            shadow = min(shadow, 1 - barkWeight * .7 *
                                smoothstep(.025, .1, mineReliefDepth - rise - blocker));
                        }
                    }
                }
                float diffuse = max(0, dot(n, lightDir));
                if (foliage) diffuse += max(0, dot(-n, lightDir)) * .3 * plantTransmission;
                // Finite emitter radius softens the near field; smooth cutoff bounds light work.
                float falloff = atten * atten / (1 + d * d * .65);
                result += base.rgb * frame.lightColor[i].rgb * falloff * diffuse * shadow;
                if (mineSurface)
                    result += mineSpecular(n, viewDir, lightDir, rough, vec3(.04)) *
                              frame.lightColor[i].rgb * falloff * shadow;
            }
        }
    if (puddle > .01) {
        vec3 reflected = reflect(-viewDir, n);
        vec3 sky = frame.skyFog.rgb * mix(.55, 1, max(0, reflected.y));
        sky += frame.sunColorRain.rgb * pow(max(dot(reflected, sun), 0), 128) * shadow;
        float fresnel = .025 + .975 * pow(1 - max(dot(n, viewDir), 0), 5);
        result = mix(result, sky, puddle * fresnel);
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
        if ((flags & 67108864u) != 0u) { incoming = 48; outgoing = 200; }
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
