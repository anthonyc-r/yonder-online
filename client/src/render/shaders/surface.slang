import mine_air;
import sky;
import terrain_rock;
import shader_math;
import frame;
import scene_types;
import stage_types;
import materials;
import terrain_pages;
import water;
import underwater;
import local_shadow;
import surface_effects;
import rock_noise;
import brdf;
import ground_detail;
import ground_variation;
import mine_entrance;
import grid_outline;
import temporal;
[[vk::binding(5, 0)]] Sampler2DArrayShadow shadowMap;
[[vk::binding(8, 0)]] Sampler2D depthPyramid;
[[vk::binding(9, 0)]] Sampler2D opaqueColor;
[[vk::binding(11, 0)]] Sampler2D mirror0;
[[vk::binding(12, 0)]] Sampler2D mirror1;
struct SurfaceShader<M : IMaterialPolicy> {
    float2 texCoord;
    float4 tint;
    float3 worldPosition;
    float3 worldNormal;
    uint flags;
    float4 materialFactors;
    uint terrainMaterial;
    float4 lodTransition;
    uint terrainPage;
    float localHeight;
    float4 rockBroad;
    float4 rockJoints;
    float4 fragmentPosition;
    bool frontFacing;
    float4 outColor, outSelection;
    float visibility(float3 n, float3 sun) {
        if ((flags & 8u) != 0u)
            return 1;
        float distance = length(worldPosition);
        int layer = distance < frame.shadowRanges.x ? 0 : distance < frame.shadowRanges.y ? 1 : 2;
        float4 clip = mul(frame.shadowVp[layer], float4(worldPosition, 1));
        float3 p = clip.xyz / clip.w;
        p.xy = p.xy * .5 + .5;
        if (any((p < float3(0))) || any((p > float3(1))))
            return 1;
        float bias = max(.00015, .001 * (1 - max(dot(n, sun), 0)));
        float sum = 0;
        // Separable 3x3 tent, reconstructed by four hardware bilinear comparisons.
        float2 texel = p.xy / frame.shadowRanges.w - .5, f = frac(texel), base = floor(texel) + .5;
        float2 w0 = 3 - 2 * f, w1 = 1 + 2 * f, o0 = (2 - f) / w0 - 1, o1 = f / w1 + 1;
        sum += w0.x * w0.y *
               shadowMap.SampleCmpLevelZero(float3((base + float2(o0.x, o0.y)) * frame.shadowRanges.w, float(layer)),
                                            p.z - bias);
        sum += w1.x * w0.y *
               shadowMap.SampleCmpLevelZero(float3((base + float2(o1.x, o0.y)) * frame.shadowRanges.w, float(layer)),
                                            p.z - bias);
        sum += w0.x * w1.y *
               shadowMap.SampleCmpLevelZero(float3((base + float2(o0.x, o1.y)) * frame.shadowRanges.w, float(layer)),
                                            p.z - bias);
        sum += w1.x * w1.y *
               shadowMap.SampleCmpLevelZero(float3((base + float2(o1.x, o1.y)) * frame.shadowRanges.w, float(layer)),
                                            p.z - bias);
        return lerp(sum / 16, 1, smoothstep(frame.shadowRanges.z * .85, frame.shadowRanges.z, distance));
    }
    struct GroundBlend {
        uint4 layers;
        float4 weights;
    };
    GroundBlend groundCornerBlend(uint4 layers, float2 f, float breakup) {
        // Interpolate across the whole centre-to-centre cell. Narrow independent
        // X/Y ramps turn mixed corners into rectangular steps. Pin the warp at cell
        // edges so adjacent cells (including page borders) agree on their weights.
        f = smoothstep(float2(0), float2(1), f + breakup * 4 * f * (1 - f));
        GroundBlend blend;
        blend.layers = layers;
        blend.weights = float4((1 - f.x) * (1 - f.y), f.x * (1 - f.y), (1 - f.x) * f.y, f.x * f.y);
        // Combine a material's corner coverage BEFORE height competition. Otherwise
        // three matching corners compete separately and cannot round the odd corner.
        for (int i = 1; i < 4; ++i)
            for (int j = 0; j < i; ++j)
                if (blend.layers[i] == blend.layers[j]) {
                    blend.weights[j] += blend.weights[i];
                    blend.weights[i] = 0;
                    break;
                }
        return blend;
    }
    GroundBlend groundBlend(float2 uv, float2 dx, float2 dy, GroundVariation variation) {
        if ((flags & 33554432u) != 0u) {
            GroundBlend distant;
            // A small overview texture holds discrete material IDs. Sampling the
            // lattice, rather than interpolating mesh vertex IDs, keeps shorelines
            // stable as quadtree triangles change size and direction.
            float2 lattice = uv / (2 * float(max(terrainMaterial, 1u)));
            int2 extent = textureExtent(material.albedo, 0),
                 cell = clamp(int2(floor(lattice)), int2(0), max(extent - 2, 0));
            float2 f = clamp(lattice - float2(cell), 0, 1);
            distant.layers = uint4(round(float4(material.albedo.Load(int3(cell, 0)).r,
                                                material.albedo.Load(int3(min(cell + int2(1, 0), extent - 1), 0)).r,
                                                material.albedo.Load(int3(min(cell + int2(0, 1), extent - 1), 0)).r,
                                                material.albedo.Load(int3(min(cell + 1, extent - 1), 0)).r) *
                                         255));
            float breakup = (terrainNoise((worldPosition.xz + frame.cameraOffset.xz) * .125) - .5) * .12;
            return groundCornerBlend(distant.layers, f, breakup);
        }
        float2 tile = uv * .5 - .5, f = frac(tile);
        int2 cell = int2(floor(tile));
        uint first = terrainPage * 6601u + 1089u + uint(cell.y + 1) * 34u + uint(cell.x + 1);
        GroundBlend blend;
        blend.layers = uint4(terrain[first], terrain[first + 1], terrain[first + 34], terrain[first + 35]) & 255u;
        blend.weights = float4(1, 0, 0, 0);
        if (all((blend.layers == uint4(blend.layers.x))))
            return blend;
        float2 worldUv = (worldPosition.xz + frame.cameraOffset.xz) * float2(.5, -.5);
        float breakup = (terrainNoise(worldUv * 4) - .5) * .15 + (terrainNoise(worldUv) - .5) * .12;
        blend = groundCornerBlend(blend.layers, f, breakup);
        float4 height = float4(-1);
        for (int i = 0; i < 4; ++i)
            if (blend.weights[i] > 0)
                height[i] = variedGroundSample(material.terrainDetail, blend.layers[i], uv, dx, dy, variation, true).a * .22 +
                            blend.weights[i];
        float top = max(max(height.x, height.y), max(height.z, height.w));
        blend.weights *= max(height - top + .28, 0);
        blend.weights /= max(dot(blend.weights, float4(1)), .00001);
        return blend;
    }
    float4 groundSample(Sampler2DArray map, GroundBlend blend, float2 uv, float2 dx, float2 dy,
                        GroundVariation variation, bool detail) {
        float4 value = float4(0);
        for (int i = 0; i < 4; ++i)
            if (blend.weights[i] > 0)
                value += variedGroundSample(map, blend.layers[i], uv, dx, dy, variation, detail) * blend.weights[i];
        return value;
    }
    [mutating] void finishSurface(float3 result, float alpha) {
        const float waterDepth = frame.ambient.w - (worldPosition.y + frame.atmosphere.y);
        if (submergedCamera() && (flags & 8u) == 0u) {
            // Attenuate only the underwater portion when looking out of water.
            float portion = waterDepth >= 0 ? 1 : clamp((frame.ambient.w-frame.atmosphere.y)/max(.001,worldPosition.y),0,1);
            outColor = float4(underwaterTransmission(result,length(worldPosition)*portion),alpha);
            outSelection.a = alpha;
            return;
        }
        float fogDistance = (flags & 32u) != 0u ? mineOutdoorDistance(worldPosition) : length(worldPosition);
        float fog = 1 - exp(-fogDistance * frame.skyFog.w);
        if ((flags & 8u) != 0u)
            fog = 0;
        outColor = float4(lerp(result, frame.skyFog.rgb, fog), alpha);
        outSelection.a = alpha;
    }

    // Shared by the dedicated water program and the general-material fallback.
    // Its dependencies contain no object material, normal-map or local-light path.
    [mutating] void shadeWater(float3 viewDir, float3 sun, float shadow) {
        if (mineWaterHole(worldPosition.xz)) discard;
        float2 water = worldPosition.xz + frame.cameraOffset.xz;
        // Analytic projected footprint stays continuous across grid triangles.
        float projectionScale =
            length(float3(column(frame.vp, 0)[1], column(frame.vp, 1)[1], column(frame.vp, 2)[1]));
        float pixelSpan = 2 * length(worldPosition) /
                          (float(textureExtent(opaqueColor, 0).y) * projectionScale);
        // A grazing water pixel is long toward the horizon but remains
        // narrow across the view. Filter each wave along both axes instead
        // of treating that long footprint as a square and erasing the sea.
        float2 along = viewDir.xz / max(.0001, length(viewDir.xz));
        if (dot(along, along) < .5) along = float2(0, 1);
        float2 footprintAcross = float2(-along.y, along.x) * pixelSpan;
        float waveFootprint = pixelSpan / max(.01, abs(viewDir.y));
        float2 footprintAlong = along * waveFootprint;
        float waterDistance = length(worldPosition), distant = smoothstep(32, 120, waterDistance);
        // Geometry flattens beyond the near grid, but metre-scale waves
        // remain visible from a cliff. Filter their normals by projected
        // size instead of erasing them at the mesh's displacement boundary.
        float3 wave = waterWaves(water, frame.sunTime.w, footprintAcross, footprintAlong);
        float normalDistance = smoothstep(24, 48, waterDistance);
        wave.yz *= lerp(localHeight, 1, normalDistance);
        float4 swell = float4(0);
        if (distant > .001) {
            swell = distantWaterSwell(water, frame.sunTime.w, footprintAcross, footprintAlong);
            // localHeight fades displaced geometry to zero at 64 m; it
            // must not erase the far surface's independently filtered normal.
            wave.yz += swell.yz * distant * (.55 + frame.surfaceWeather.w * .9);
        }
        float ripple = .5;
        float2 micro = float2(0);
        // Independent flow layers evolve instead of translating one pattern.
        // Analytic slopes share their noise samples with shoreline breakup.
        if (waveFootprint < 3) {
            float3 ripples = waterRipples(water, frame.sunTime.w, waveFootprint);
            ripple = ripples.x;
            micro = ripples.yz * (.65 + frame.surfaceWeather.w * .7);
        }
        float3 n = normalize(float3(-wave.y - micro.x, 1, -wave.z - micro.y));
        if (submergedCamera()) {
            // Snell's window opens toward the sky, with total internal
            // reflection outside it. The two-sided mesh supplies the ceiling.
            float up = clamp(viewDir.y * -1, 0, 1);
            float window = smoothstep(.62, .73, up);
            float3 skyRay = normalize(float3(-viewDir.x, max(.08,up), -viewDir.z));
            float3 ceiling = lerp(waterHaze() * .8, skyColor(skyRay), window);
            ceiling += frame.sunColorRain.rgb * pow(max(dot(skyRay,sun),0),180) * window * .4;
            outColor = float4(underwaterTransmission(ceiling,length(worldPosition)),1);
            outSelection.a = 1;
            return;
        }
        float grazing = 1 - saturate(dot(n, viewDir));
        float fresnel = .02 + .98 * grazing * grazing * grazing * grazing * grazing;
        float4 clip = mul(frame.vp, float4(worldPosition, 1));
        float2 screenUv = clip.xy / clip.w * .5 + .5;
        bool reflectedView = push.unused0 >= 10u;
        float behind = reflectedView ? 0 : depthPyramid.SampleLevel(screenUv, 0).r;
        float floorDistance = viewDepth(behind);
        float surfaceDistance = viewDepth(fragmentPosition.z);
        float thickness = reflectedView ? 8 : clamp(floorDistance - surfaceDistance, 0, 30);
        // Reject distortion across foreground silhouettes; the water cannot refract an object above it.
        float2 refractUv = clamp(screenUv + n.xz * .012 * min(thickness, 2), .001, .999);
        if (!reflectedView && depthPyramid.SampleLevel(refractUv, 0).r > fragmentPosition.z)
            refractUv = screenUv;
        // Mirror targets have no screen-space refraction history. Use the
        // water body colour there rather than sampling the main camera.
        float3 refracted = reflectedView ? float3(.018, .095, .09) : opaqueColor.SampleLevel(refractUv, 0).rgb;
        float3 transmission = exp(-float3(.38, .12, .075) * thickness);
        float3 body = float3(.018, .095, .09) * (frame.ambient.rgb + frame.sunColorRain.rgb * shadow * .6);
        float3 reflectedRay = reflect(-viewDir, n), reflection = skyColor(reflectedRay, shadow);
        // Short screen-space ray march reuses opaque color/depth; offscreen rays fall back to the sky.
        float previous = .12;
        float reflectionDetail = 1 - smoothstep(64, 128, waterDistance);
        if (!reflectedView && fresnel > .045 && reflectionDetail > .001)
            for (int step = 1; step <= 12; ++step) {
                float travel = .12 + float(step * step) * .22;
                float3 probe = worldPosition + n * .10 + reflectedRay * travel;
                float4 projected = mul(frame.vp, float4(probe, 1));
                float2 sampleUv = projected.xy / projected.w * .5 + .5;
                if (projected.w <= 0 || any((sampleUv < float2(.002))) || any((sampleUv > float2(.998))))
                    break;
                float sampleDepth = depthPyramid.SampleLevel(sampleUv, 0).r;
                float sceneDistance = viewDepth(sampleDepth);
                float gap = projected.w - sceneDistance;
                if (gap > 0 && gap < 1.2 + travel * .025) {
                    float lo = previous, hi = travel;
                    for (int refine = 0; refine < 3; ++refine) {
                        float mid = (lo + hi) * .5;
                        float4 q = mul(frame.vp, float4(worldPosition + n * .10 + reflectedRay * mid, 1));
                        float2 uv = clamp(q.xy / q.w * .5 + .5, .001, .999);
                        float d = depthPyramid.SampleLevel(uv, 0).r;
                        if (q.z / q.w < d)
                            hi = mid;
                        else
                            lo = mid;
                    }
                    float4 hit = mul(frame.vp, float4(worldPosition + n * .10 + reflectedRay * hi, 1));
                    sampleUv = clamp(hit.xy / hit.w * .5 + .5, .001, .999);
                    float edge = min(min(sampleUv.x, 1 - sampleUv.x), min(sampleUv.y, 1 - sampleUv.y));
                    reflection =
                        lerp(reflection, opaqueColor.SampleLevel(sampleUv, 0).rgb,
                             smoothstep(0, .08, edge) * reflectionDetail);
                    break;
                }
                previous = travel;
            }
        float sparkle = waterSunReflection(n, viewDir, sun, waveFootprint, frame.surfaceWeather.w);
        float shallowDepth = thickness * max(.12, abs(viewDir.y));
        float shore = (1 - smoothstep(.04, .85, shallowDepth)) * smoothstep(0, .02, shallowDepth);
        float lap =
            smoothstep(.40, .78, ripple * .65 + .35 * sin(shallowDepth * 12 - frame.sunTime.w * 1.3 + wave.x * 5)) *
            shore;
        float3 result = lerp(refracted * transmission + body * (1 - transmission), reflection, fresnel);
        result += frame.sunColorRain.rgb * sparkle * shadow;
        // Sparse broad crest streaks appear in strong wind. Reuse the two
        // swell phases rather than sampling another foam texture/noise field.
        float whitecap = smoothstep(.64, .90, swell.x) * smoothstep(.15, .70, swell.w) *
                         smoothstep(.38, .9, frame.surfaceWeather.w) * distant * .22;
        result = lerp(result, float3(.65, .70, .65) * (frame.ambient.rgb + frame.sunColorRain.rgb * shadow),
                      max(lap * .65, whitecap));
        // Subpixel/depth-soft shoreline: no opaque polygon edge against sloping land.
        float alpha = smoothstep(0, .045, shallowDepth);
        // Water writes depth before precipitation. An invisible shore sample
        // must not hide later particles or shorten the atmosphere ray.
        if (alpha <= 0) discard;
        finishSurface(result, alpha);
    }

    [mutating] void shadeOcean() {
        outSelection = float4((flags & 4u) != 0u ? 1 : 0, 0, 0, 1);
        float3 eye = push.unused0 >= 10u ? -2 * frame.mirrorPlane[push.unused0-10u].w * frame.mirrorPlane[push.unused0-10u].xyz : float3(0);
        float3 viewDir = normalize(eye - worldPosition), sun = normalize(frame.sunTime.xyz);
        float shadow = visibility(normalize(worldNormal), sun) * ((flags & 32u) != 0u ? mineDaylight(worldPosition) : 1);
        shadeWater(viewDir, sun, shadow);
    }

    [mutating] void shade() {
        if ((flags & 17825792u) != 0u) { // GrassBlades | GroundClutter
            if (tint.a <= groundDetailNoise(fragmentPosition.xy)) discard;
            tint.a = 1;
        }
        if ((flags & 1073741824u) != 0u) {
            float noise = frac(sin(dot(floor(fragmentPosition.xy), float2(12.9898, 78.233))) * 43758.5453);
            if (noise >= tint.a) discard;
            tint.a = 1;
        }
        if ((flags & 536870912u) != 0u) {
            float fade=1-smoothstep(24,32,length(worldPosition));
            float noise=frac(sin(dot(floor(fragmentPosition.xy),float2(12.9898,78.233)))*43758.5453);
            if(noise>=fade)discard;
        }
        outSelection = float4((flags & 4u) != 0u ? 1 : 0, 0, 0, 1);
        if ((flags & 16384u) != 0u) {
            // Outline the four parametric sides, not the visible selection silhouette:
            // foreground grass and rocks must never introduce interior contour lines.
            SurfaceOutput grid = gridOutline(texCoord);
            outColor = grid.outColor;
            outSelection = grid.outSelection;
            return;
        }
        if (M.surfaceClass() == 0u && (flags & 512u) != 0u) {
            outColor = float4(submergedCamera() ? waterHaze() : skyColor(normalize(worldPosition)), 1);
            return;
        }
        if ((flags & 64u) != 0u) {
            float rain = frame.sunColorRain.w;
            float snow=tint.a;
            float edge = 1 - smoothstep(.15, 1, abs(texCoord.x));
            float tail = lerp(smoothstep(0,.08,texCoord.y)*(1-smoothstep(.35,1,texCoord.y)),1-smoothstep(.15,.5,abs(texCoord.y-.5)),snow);
            float distance = length(worldPosition);
            float alpha =
                edge * tail * lerp(.20, .50, rain) * smoothstep(.35, 1.2, distance) * (1 - smoothstep(9, 15, distance));
            float4 clip = mul(frame.vp, float4(worldPosition, 1));
            float behind = depthPyramid.SampleLevel(clip.xy / clip.w * .5 + .5, 0).r;
            alpha *= clamp((viewDepth(behind) - viewDepth(fragmentPosition.z)) / .12, 0, 1);
            if (alpha < .003)
                discard;
            float3 light = frame.skyFog.rgb * .65 + (frame.ambient.rgb + frame.sunColorRain.rgb) * .55;
            for (int i = 0; i < 8; ++i) {
                float radius = frame.lightPosition[i].w;
                if (radius <= 0)
                    continue;
                float d = length(frame.lightPosition[i].xyz - worldPosition);
                light += frame.lightColor[i].rgb * pow(max(0, 1 - d / radius), 2) / (1 + d * d);
            }
            outColor = float4(light, alpha);
            outSelection.a = alpha;
            return;
        }
        if ((flags & 1024u) != 0u) {
            // Advected turbulent tongues and tiny rising hot particles, evaluated on GPU.
            float time = frame.sunTime.w + tint.a;
            float y = texCoord.y, x = texCoord.x - .5;
            float drift = (noise(float2(y * 5 - time * 3, time * .7)) - .5) * .32 * y;
            float width = .34 * pow(max(0, 1 - y), .8) * smoothstep(0, .12, y);
            float edge = abs(x + drift) / max(.001, width);
            float alpha = (1 - smoothstep(.45, 1, edge)) * (1 - smoothstep(.72, 1, y));
            float core = (1 - smoothstep(.05, .62, edge)) * (1 - smoothstep(.20, .65, y));
            float3 fire = lerp(float3(1, .18, .015), float3(1, .72, .20), 1 - edge);
            fire = lerp(fire, float3(1, .96, .72), core);
            fire = lerp(float3(.15, .25, .85), fire, smoothstep(0, .12, y));
            // Keep sparks loop-free: a runtime loop followed by flame discard
            // can time out on Radeon/MoltenVK. [unroll] is only a driver hint.
            [ForceUnroll]
            for (int i = 0; i < 3; ++i) {
                float seed = float(i) * 7.13 + tint.a, life = frac(time * (.65 + float(i) * .13) + seed);
                float2 center = float2(sin(seed + life * 5) * .23 * life, .28 + life * .7);
                float spark = 1 - smoothstep(.012, .035, length((float2(x, y) - center) * float2(1, .6)));
                float hot = spark * sin(life * 3.14159) * .4;
                fire = lerp(fire, float3(1, .65, .12), hot);
                alpha = max(alpha, hot);
            }
            float4 flameClip = mul(frame.vp, float4(worldPosition, 1));
            float behind = depthPyramid.SampleLevel(flameClip.xy / flameClip.w * .5 + .5, 0).r;
            alpha *= tint.r;
            alpha *= clamp((viewDepth(behind) - viewDepth(fragmentPosition.z)) / .025, 0, 1);
            if (alpha < .01)
                discard;
            outColor = float4(fire, alpha);
            outSelection.a = alpha;
            return;
        }
        if ((flags & 4194304u) != 0u) {
            float rain = frame.sunColorRain.w, life = localHeight;
            float seed = tint.a;
            if (seed > rain * rain || length(worldPosition.xz) > 10)
                discard;
            float2 p = texCoord * 2 - 1;
            float r = length(p);
            float ring = 1 - smoothstep(.05, .20, abs(r - .65));
            float crown = pow(max(0, cos(atan2(p.y, p.x) * 7 + seed * 20)), 8) *
                          (1 - smoothstep(.05, .20, abs(r - .9))) * (1 - life);
            float alpha = max(ring, crown) * (1 - life) * .28 * rain;
            // Loose stone drains between fragments. Keep impacts subtle on dry
            // land; submerged scree still uses the normal water-splash treatment.
            if ((terrainMaterial == 10u || terrainMaterial == 16u) &&
                worldPosition.y + frame.atmosphere.y > frame.ambient.w + .08)
                alpha *= .3;
            alpha *= 1 - smoothstep(6, 10, length(worldPosition.xz));
            if (alpha < .006)
                discard;
            float3 light = frame.skyFog.rgb + frame.ambient.rgb * .5;
            outColor = float4(light, alpha);
            outSelection.a = alpha;
            return;
        }
        if ((flags & 2097152u) != 0u) {
            float2 p = texCoord * 2 - 1;
            float life = localHeight;
            float alpha = max(0, 1 - dot(p, p));
            alpha = alpha * alpha * sin(life * 3.14159) * .15 * frame.surfaceWeather.w * (1 - frame.surfaceWeather.x);
            alpha *= 1 - smoothstep(6, 10, length(worldPosition.xz));
            float4 clip = mul(frame.vp, float4(worldPosition, 1));
            float behind = depthPyramid.SampleLevel(clip.xy / clip.w * .5 + .5, 0).r;
            alpha *= clamp((viewDepth(behind) - viewDepth(fragmentPosition.z)) / .08, 0, 1);
            if (alpha < .002)
                discard;
            float3 light = frame.ambient.rgb + frame.sunColorRain.rgb * visibility(float3(0, 1, 0), frame.sunTime.xyz);
            outColor = float4(float3(.48, .36, .22) * light, alpha);
            outSelection.a = alpha;
            return;
        }
        if ((flags & 1048576u) != 0u) {
            float3 view = normalize(-worldPosition);
            float h = localHeight;
            float2 world = worldPosition.xz + frame.cameraOffset.xz;
            float3 n = normalize(worldNormal);
            // A shallow central fold and longitudinal veins catch light without a
            // glossy plastic surface. Variation stays fixed in world space.
            float3 side = normalize(float3(n.z, 0, -n.x));
            n = normalize(n + side * (texCoord.x - .5) * .6);
            if (dot(n, view) < 0)
                n = -n;
            float3 sun = normalize(frame.sunTime.xyz);
            float shade = visibility(n, sun);
            float transmission = pow(max(dot(-sun, view), 0), 3) * .42;
            float variation = terrainNoise(world * .1875);
            float3 color = tint.rgb * lerp(.80, 1.12, variation);
            float vein = .94 + .06 * cos(texCoord.x * 37 + sin(texCoord.y * 11));
            float dryTip = smoothstep(.72, 1, texCoord.y) * smoothstep(.58, .78, variation);
            color = lerp(color, float3(.34, .29, .12), dryTip * .75);
            color *= vein * lerp(.42, 1, smoothstep(0, .7, h));
            color *= 1 - frame.surfaceWeather.x * .18;
            float3 lighting =
                frame.ambient.rgb + frame.sunColorRain.rgb * shade * (.22 + max(dot(n, sun), 0) * .65 + transmission);
            for (int i = 0; i < 8; ++i) {
                float3 delta = frame.lightPosition[i].xyz - worldPosition;
                float d = length(delta), radius = frame.lightPosition[i].w;
                if (radius <= 0 || d >= radius)
                    continue;
                float attenuation = pow(1 - d / radius, 2) / (1 + d * d * .65);
                float shadow = frame.lightColor[i].w > 0 ? localVisibility(worldPosition, n) : 1;
                lighting +=
                    frame.lightColor[i].rgb * attenuation * shadow * (.3 + .7 * max(dot(n, delta / max(d, .001)), 0));
            }
            outColor =
                float4(lerp(color * lighting, frame.skyFog.rgb, 1 - exp(-length(worldPosition) * frame.skyFog.w)), 1);
            return;
        }
        if ((flags & 32768u) != 0u) {
            // Complementary coverage keeps the incoming/outgoing LODs from leaving holes.
            float noise = frac(52.9829189 * frac(dot(floor(fragmentPosition.xy), float2(.06711056, .00583715)) +
                                                 lodTransition.w * .0001));
            float incoming = clamp(lodTransition.y * .02, .75, 4), outgoing = clamp(lodTransition.z * .02, .75, 4);
            if ((flags & 67108864u) != 0u) {
                incoming = 48;
                outgoing = 200;
            }
            if (lodTransition.y > 0 &&
                noise >= smoothstep(lodTransition.y - incoming, lodTransition.y + incoming, lodTransition.x))
                discard;
            if (noise < smoothstep(lodTransition.z - outgoing, lodTransition.z + outgoing, lodTransition.x))
                discard;
        }
        float2 uv = texCoord, dx = ddx(texCoord), dy = ddy(texCoord);
        float3 dp1 = ddx(worldPosition), dp2 = ddy(worldPosition);
        float4 objectBase = float4(0);
        if (M.surfaceClass() == 0u) {
            // Ordinary objects have no UV parallax. Reject alpha holes before
            // constructing the normal-map basis; reuse this exact sample below.
            objectBase = material.albedo.SampleGrad(uv, dx, dy);
            float pigment = (flags & (256u | 8192u)) == (256u | 8192u) ? material.ormMap.SampleGrad(uv, dx, dy).a : 1;
            objectBase *= float4(lerp(float3(1), tint.rgb, pigment), tint.a);
            if (objectBase.a < .35 && (flags & 18u) == 0u) discard;
        }
        float3 eye = push.unused0 >= 10u ? -2 * frame.mirrorPlane[push.unused0-10u].w * frame.mirrorPlane[push.unused0-10u].xyz : float3(0);
        float3 n = normalize(worldNormal), viewDir = normalize(eye-worldPosition), sun = normalize(frame.sunTime.xyz);
        bool mineSurface = (flags & 134217728u) != 0u;
        float entranceBlend = mineSurface && terrainMaterial != 0u ? clamp(localHeight, 0, 1) : 0;
        float barkWeight = 0, barkCavity = 1, barkShadow = 1;
        float mineReliefDepth = 0;
        float2 mineUvPerMetre = float2(0);
        float3x3 tangentFrame = identity3();
        bool validBasis = false;
        if ((flags & 2048u) != 0u) {
            float3 right = float3(n.z, 0, -n.x);
            float side = (texCoord.x * 2 - 1) * .85;
            n = normalize(right * side + n * sqrt(max(0, 1 - side * side)));
        }
        if (M.surfaceClass() != 2u && (flags & 4096u) != 0u) {
            float3 t = dp1 * dy.y - dp2 * dx.y, b = -dp1 * dy.x + dp2 * dx.x;
            float determinant = dx.x * dy.y - dx.y * dy.x;
            // The unnormalized basis shrinks with screen derivatives. An absolute
            // cutoff used to switch normal mapping OFF when approaching a surface.
            float magnitude = max(max(abs(t.x), max(abs(t.y), abs(t.z))), max(abs(b.x), max(abs(b.y), abs(b.z))));
            if (magnitude > 0 && determinant != 0) {
                float3 scaledT = t / magnitude, scaledB = b / magnitude;
                validBasis = dot(scaledT, scaledT) > 1e-12 && dot(scaledB, scaledB) > 1e-12;
                if (validBasis) {
                    float3 tangent = normalize(scaledT * sign(determinant));
                    tangent = normalize(tangent - n * dot(tangent, n));
                    float3 bitangent = normalize(cross(n, tangent));
                    bitangent *= sign(dot(bitangent, scaledB * sign(determinant)));
                    tangentFrame = fromColumns(tangent, bitangent, n);
                    if (M.surfaceClass() == 1u && materialFactors.w > 0 && (mineSurface || texCoord.x < .5)) {
                        float2 texels = float2(textureExtent(material.normalMap, 0));
                        float footprint = max(length(dx * texels), length(dy * texels));
                        barkWeight = (1 - smoothstep(5, 16, length(worldPosition))) *
                                     (1 - smoothstep(2, 6, footprint)) * smoothstep(.12, .35, dot(n, viewDir));
                        if (mineSurface)
                            barkWeight *= 1 - entranceBlend;
                        // Keep rays inside the bark half of the atlas and avoid UV seams.
                        if (!mineSurface)
                            barkWeight *= smoothstep(0, .015, min(texCoord.x, .5 - texCoord.x));
                        if (barkWeight > .001) {
                            float2 uvPerMetre = abs(determinant) / float2(length(t), length(b));
                            float3 viewTS = mul(transpose(tangentFrame), viewDir);
                            float2 ray = viewTS.xy / max(.12, viewTS.z) * uvPerMetre * materialFactors.w * barkWeight;
                            float2 border = .5 / texels;
                            float2 lo = float2(border.x, -1e6), hi = float2(.5 - border.x, 1e6);
                            if (mineSurface) {
                                lo = float2(-1e6);
                                hi = float2(1e6);
                            }
                            float layers = lerp(16, 8, clamp(viewTS.z, 0, 1)), stepDepth = 1 / layers;
                            float2 delta = ray * stepDepth;
                            float depth = 0, surface = 1 - material.normalMap.SampleGrad(uv, dx, dy).a;
                            float previousSurface = surface;
                            for (int i = 0; i < 16 && depth < surface; ++i) {
                                previousSurface = surface;
                                uv = clamp(uv - delta, lo, hi);
                                depth += stepDepth;
                                surface = 1 - material.normalMap.SampleGrad(uv, dx, dy).a;
                            }
                            float after = depth - surface, before = previousSurface - (depth - stepDepth);
                            float blend = clamp(after / max(1e-5, after + before), 0, 1);
                            uv = clamp(uv + delta * blend, lo, hi);
                            depth = max(0, depth - stepDepth * blend);
                            if (mineSurface) {
                                mineReliefDepth = depth;
                                mineUvPerMetre = uvPerMetre;
                            }
                            barkCavity = lerp(1, lerp(.72, 1, 1 - depth), barkWeight);
                            // Four short height tests shade cracks away from the sun.
                            float3 sunTS = mul(transpose(tangentFrame), sun);
                            if (sunTS.z > .1) {
                                float2 lightRay = sunTS.xy / sunTS.z * uvPerMetre * materialFactors.w * barkWeight;
                                for (int i = 1; i <= 4; ++i) {
                                    float rise = depth * float(i) / 4;
                                    float2 probe = clamp(uv + lightRay * rise, lo, hi);
                                    float blocker = 1 - material.normalMap.SampleGrad(probe, dx, dy).a;
                                    barkShadow = min(barkShadow, 1 - barkWeight * .65 *
                                                                         smoothstep(.025, .1, depth - rise - blocker));
                                }
                            }
                        }
                    }
                }
            }
        }
        float4 groundData = float4(.5, .5, .9, .5);
        float sandWeight = 0, soilWeight = 0, looseStoneWeight = 0, puddle = 0, rockCavity = 1;
        float4 base;
        if (M.surfaceClass() == 2u) {
            uint paving = 0u;
            if ((flags & (33554432u | 16777216u)) == 0u) {
                int2 tile = clamp(int2(floor(texCoord * .5)), int2(0), int2(31));
                uint word = terrain[terrainPage * 6601u + 1089u + uint(tile.y + 1) * 34u + uint(tile.x + 1)];
                paving = (word >> 24) & 31u;
            }
            if (paving != 0u) {
                // One authored repeat per tile on the actual terrain geometry.
                // No second depth surface, parallax, or natural-material blending.
                float3 pavedUv = float3(uv * .5, float(paving - 1u));
                base = material.terrainAlbedo.SampleGrad(pavedUv, dx * .5, dy * .5) * tint;
                groundData = material.terrainDetail.SampleGrad(pavedUv, dx * .5, dy * .5);
                float2 slopes = (groundData.xy * 2 - 1) * .42;
                float3 t = normalize(float3(1, -n.x / max(.1, n.y), 0)), b = normalize(cross(n, t));
                n = normalize(t * slopes.x + b * slopes.y + n * sqrt(max(.01, 1 - dot(slopes, slopes))));
            } else {
            // Natural terrain uses one world-anchored variation field for every
            // map and height probe. Object materials retain
            // their authored UVs. Compute this once, outside the parallax loop.
            GroundVariation variation = groundVariation(worldPosition.xz + frame.cameraOffset.xz);
            GroundBlend blend = groundBlend(uv, dx, dy, variation);
            if ((flags & 16777216u) != 0u) {
                uint layer = localHeight > 1.5 ? 4u : terrainMaterial;
                blend.layers = uint4(layer);
                blend.weights = float4(1, 0, 0, 0);
                if (terrainMaterial == 0u && localHeight < 1.5) {
                    // Moss follows upward-facing lobes; the flanks expose darker earth.
                    float moss = localHeight > .5 ? smoothstep(.35, .85, n.y) : 0;
                    blend.layers = uint4(0, 1, 0, 0);
                    blend.weights = float4(moss, 1 - moss, 0, 0);
                }
            }
            for (int i = 0; i < 4; ++i) {
                if (blend.layers[i] == 2u)
                    sandWeight += blend.weights[i];
                if (blend.layers[i] == 10u || blend.layers[i] == 16u)
                    looseStoneWeight += blend.weights[i];
                if (blend.layers[i] == 1u || blend.layers[i] == 3u || blend.layers[i] == 5u || blend.layers[i] == 6u ||
                    blend.layers[i] == 7u || blend.layers[i] == 9u || blend.layers[i] == 11u ||
                    blend.layers[i] == 15u || blend.layers[i] == 17u || blend.layers[i] == 18u)
                    soilWeight += blend.weights[i];
            }
            float3 rockPosition = worldPosition + frame.cameraOffset.xyz;
            float3 rockDx = ddx(worldPosition), rockDy = ddy(worldPosition);
            float3 geometricNormal = normalize(worldNormal);
            float rockWeight = 0;
            float3 rockLayers = float3(0);
            for (int i = 0; i < 4; ++i)
                if (blend.layers[i] == 4u || blend.layers[i] == 12u || blend.layers[i] == 13u)
                    rockLayers[blend.layers[i] == 4u ? 0 : blend.layers[i] == 12u ? 1 : 2] += blend.weights[i];
            rockWeight = dot(rockLayers, float3(1));
            // Exposed bedrock grows in on steep slopes, leaving gentle forest floors
            // and the separate nearby ground-clutter meshes on their existing path.
            float exposure = 1 - smoothstep(.35, .68, abs(geometricNormal.y));
            // Unclassified steep ground exposes ordinary bedrock. Keep the
            // outcrop proportions from the material blend through the triplanar
            // pass; choosing the current tile's ID creates hard square edges.
            rockLayers.x += (1 - rockWeight) * exposure;
            rockWeight = lerp(rockWeight, 1, exposure);
            rockLayers /= max(rockWeight, .00001);
            if ((flags & 16777216u) != 0u)
                rockWeight = 0;
            float groundDistance = length(worldPosition);
            float2 worldUv = (worldPosition.xz + frame.cameraOffset.xz) * .0625;
            base = tint;
            // Fully exposed rock replaces this material, so avoid the ground maps,
            // parallax and three colour-noise fields underneath it.
            if (rockWeight < .999) {
                float footprint = max(length(dx), length(dy)) * float(textureExtent(material.terrainDetail, 0).x);
                float reliefWeight = (1 - smoothstep(3, 8, length(worldPosition))) * (1 - smoothstep(2, 5, footprint)) *
                                     smoothstep(.08, .3, dot(n, viewDir));
                const float depths[22] = {.010,.014,.006,.013,.024,.013,.013,
                    .012,.010,.012,.025,.007,.024,.020,.007,.012,.030,.009,.012,.008,.006,.012};
                float metres = 0;
                for (int i = 0; i < 4; ++i)
                    metres += depths[blend.layers[i]] * blend.weights[i];
                // A bounded eight-step height ray; UVs are two metres per repeat. The
                // material footprint stays anchored to the original tile across the ray.
                if (reliefWeight > .001) {
                    float2 ray = float2(viewDir.x, -viewDir.z) / max(.15, viewDir.y) * metres * .5 * reliefWeight;
                    ray = clamp(ray, float2(-.06), float2(.06));
                    float2 delta = ray / 8;
                    float depth = 0, surface = 1 - groundSample(material.terrainDetail, blend, uv, dx, dy, variation, true).a;
                    float previous = surface;
                    for (int i = 0; i < 8 && depth < surface; ++i) {
                        previous = surface;
                        uv -= delta;
                        depth += .125;
                        surface = 1 - groundSample(material.terrainDetail, blend, uv, dx, dy, variation, true).a;
                    }
                    float after = depth - surface, before = previous - (depth - .125);
                    uv += delta * clamp(after / max(.00001, after + before), 0, 1);
                }
                base = groundSample(material.terrainAlbedo, blend, uv, dx, dy, variation, false) * tint;
                groundData = groundSample(material.terrainDetail, blend, uv, dx, dy, variation, true);
                float distantFade = smoothstep(48, 320, groundDistance);
                float2 slopes =
                    (groundData.xy * 2 - 1) * ((flags & 16777216u) != 0u ? .20 : .42) * lerp(1, .12, distantFade);
                float3 t = normalize(float3(1, -n.x / max(.1, n.y), 0)), b = normalize(cross(n, t));
                n = normalize(t * slopes.x + b * slopes.y + n * sqrt(max(.01, 1 - dot(slopes, slopes))));
                // Large, slow colour variation breaks repetition without noisy per-pixel grain work.
                float macro = terrainNoise(worldUv) * .65 + terrainNoise(worldUv * 2) * .35;
                // Sixty-four-metre patches survive texture minification. Their period
                // divides the 512 m origin rebase, so the shading never jumps on travel.
                float3 broadField = groundField(worldUv * .25, 8);
                float broad = broadField.x;
                base.rgb *= lerp(.82 + .30 * macro, .70 + .42 * broad + .16 * macro, distantFade);
                if ((flags & 33554432u)==0u) {
                    int2 tile=clamp(int2(floor(texCoord*.5)),int2(0),int2(31));
                    uint word=terrain[terrainPage*6601u+1089u+uint(tile.y+1)*34u+uint(tile.x+1)];
                    float dryness=float((word>>16)&255u)/255;
                    base.rgb*=lerp(float3(1),float3(1.18,.84,.55),dryness);
                }
                float grassWeight = 0, plantWeight = 0;
                for (int i = 0; i < 4; ++i) {
                    uint layer = blend.layers[i];
                    if (layer == 0u || layer == 7u || layer == 8u || layer == 18u || layer == 21u)
                        grassWeight += blend.weights[i];
                    if (layer == 0u || layer == 7u || layer == 8u || layer == 9u || layer == 18u || layer == 19u || layer == 21u)
                        plantWeight += blend.weights[i];
                }
                base.rgb *= lerp(float3(1), lerp(float3(.80, .94, 1.05), float3(1.10, 1.02, .76), broad),
                                 grassWeight * lerp(.35, .75, distantFade));
                // Broad shallow hummocks remain legible after the detail maps
                // reach their smallest mip. Use the tint's existing gradient;
                // this adds no texture lookup, geometry or collision changes.
                float meadow = plantWeight * (1 - rockWeight) * smoothstep(.55, .9, geometricNormal.y);
                float3 meadowNormal = n - float3(broadField.y, 0, broadField.z) * meadow * .12;
                if (meadow > .001 && frame.surfaceWeather.y > 0) {
                    // Wind brushes long patches of living ground. Integer phase
                    // frequencies survive every 512 m floating-origin rebase.
                    float2 field = worldPosition.xz + frame.cameraOffset.xz;
                    float phase = dot(field, float2(17, 7) * .0122718463) - frame.sunTime.w * .82;
                    float crossPhase = dot(field, float2(-9, 19) * .0122718463) - frame.sunTime.w * .53;
                    float filtered = 1 - smoothstep(.6, 2.4, max(fwidth(phase), fwidth(crossPhase)));
                    float wind = frame.surfaceWeather.w * meadow * filtered;
                    float gust = sin(phase + macro * 3) * sin(crossPhase);
                    base.rgb *= 1 + gust * wind * .055;
                    meadowNormal += float3(.022, 0, .009) * gust * wind;
                }
                n = normalize(meadowNormal);
            }
            if ((flags & 16777216u) == 0u && rockWeight > .001) {
                terrainRock(rockPosition, rockDx, rockDy, geometricNormal, rockWeight, base, groundData, n, rockCavity,
                            flags, rockBroad, rockJoints, tint, rockLayers);
                sandWeight *= 1 - exposure;
                soilWeight *= 1 - exposure;
            }
            if (frame.surfaceWeather.y > 0 && groundDistance < 16) {
                float4 mark = surfaceDisturbance(worldPosition.xz);
                float loose = sandWeight + soilWeight;
                base.rgb *= 1 - mark.x * loose * .16 - mark.w * loose * .12;
                n = normalize(n + float3(-mark.y, 0, -mark.z) * (.007 * soilWeight + .012 * sandWeight));
                float nearDetail = 1 - smoothstep(4, 10, length(worldPosition));
                // Dry sand saltation and migrating fine ripples; damp sand settles.
                float drySand =
                    sandWeight * (1 - frame.surfaceWeather.x) * nearDetail * (.25 + .75 * frame.surfaceWeather.w);
                float2 sandAxis = normalize(float2(.8, .3));
                float phase = dot(worldPosition.xz + frame.cameraOffset.xz, float2(5722, 2146) * .0122718463) -
                              frame.sunTime.w * .65;
                float ripple = sin(phase + terrainNoise(worldUv * 18) * 3);
                n = normalize(n + float3(sandAxis.x, 0, sandAxis.y) * ripple * drySand * .055);
                base.rgb *= 1 + ripple * drySand * .025;
            }
            }
        } else
            base = M.surfaceClass() == 0u ? objectBase : material.albedo.SampleGrad(uv, dx, dy) * tint;
        if ((flags & 65536u) != 0u) {
            // Cap UVs are centred on the tree pith, independent of the bark atlas.
            float2 wood = texCoord - float2(.035, -.045);
            float angle = atan2(wood.y, wood.x), radius = length(wood);
            float warped = radius * (1 + .035 * sin(angle * 5) + .02 * sin(angle * 9 + radius * 7));
            float age = warped * 28 + .32 * sin(warped * 19) + .12 * sin(angle * 3 + warped * 30);
            float band = abs(frac(age) - .5), footprint = max(fwidth(age), .001);
            float ring = (1 - smoothstep(.065, .065 + footprint, band)) * (1 - smoothstep(.4, 1, footprint));
            float rays = pow(.5 + .5 * sin(angle * 91 + radius * 10), 12) * .07;
            float3 woodColor = lerp(float3(.42, .235, .10), float3(.76, .54, .30), smoothstep(.08, .95, radius));
            base.rgb = woodColor * (1 - ring * .35 - rays) * (1 + .06 * noise(wood * 100));
        }
        bool barkSurface = (flags & 524288u) != 0u && (flags & 67584u) == 0u && texCoord.x < .5;
        float barkAge = frac(lodTransition.w * .6180339);
        if (barkSurface) {
            float2 weatherUv = float2(texCoord.x * 11, texCoord.y * 1.7) + barkAge * 19;
            float mottling = noise(weatherUv) * .65 + noise(weatherUv * 3) * .35;
            float3 tone = lerp(float3(.72, .79, .82), float3(1.13, .93, .69), barkAge);
            base.rgb *= tone * (.86 + .28 * mottling);
            float mossHeight = 1 - smoothstep(.25, 1.1 + barkAge * 1.8, localHeight);
            float shadedSide = .5 + .5 * dot(n, normalize(float3(-.4, 0, .9)));
            float moss = smoothstep(.43, .72, mottling + shadedSide * .18) * mossHeight *
                         smoothstep(.25, .75, frac(barkAge * 7.13)) * .55;
            base.rgb = lerp(base.rgb, float3(.09, .145, .035) * (.65 + mottling * .65), moss);
        }
        if (tint.a<0) {
            // Stable world-space fractures: thin ice is translucent and cracked;
            // thick ice becomes an opaque frost sheet. Alpha encodes thickness.
            base.a=abs(base.a);
            float2 iceUv=(worldPosition.xz+frame.cameraOffset.xz)*.65;
            float fracture=abs(frac(iceUv.x+sin(iceUv.y*3)*.13)-.5);
            fracture=min(fracture,abs(frac(iceUv.y*.77+sin(iceUv.x*2)*.12)-.5));
            float crack=1-smoothstep(.004,.017,fracture);
            float frost=terrainNoise(iceUv*19)*.10;
            base.rgb=lerp(base.rgb,float3(.18,.36,.46),crack*(1-base.a*.7))+frost;
        }
        if (base.a < .35 && (flags & 18u) == 0u)
            discard;
        if (validBasis) {
            float3 map = material.normalMap.SampleGrad(uv, dx, dy).xyz * 2 - 1;
            // Stone uses a deeper relief material than the mine's timber props.
            // An eight-times denser detail layer keeps chips visible when the
            // player stands against a freshly opened face. One extra filtered
            // fetch nearby, using the existing map and no extra texture memory.
            if (mineSurface && materialFactors.w > .03) {
                float nearStone = 1 - smoothstep(3, 9, length(worldPosition));
                if (nearStone > .001) {
                    float4 grain = material.normalMap.SampleGrad(uv * 8 + float2(.31, .67), dx * 8, dy * 8);
                    map.xy += (grain.xy * 2 - 1) * nearStone * .32;
                    base.rgb *= 1 + (grain.a - .5) * nearStone * .18;
                }
            }
            map.xy *= materialFactors.z * lerp(1, 1.2, barkWeight) * (barkSurface ? lerp(.85, 1.12, barkAge) : 1);
            n = normalize(mul(tangentFrame, map));
        }
        bool foliage = (flags & 133120u) != 0u || ((flags & 32768u) != 0u && texCoord.x >= .5);
        // Wildlife meshes include coincident front/back faces. With two-sided
        // rasterization both copies must light the visible side, otherwise the
        // last opposite normal can overwrite sunlit wings with a dark silhouette.
        if (!frontFacing && (foliage || (flags & 1073741824u) != 0u))
            n = -n;
        if (foliage) {
            float variation = frac(lodTransition.w * .6180339);
            base.rgb *= lerp(float3(.78, .94, .82), float3(1.12, 1.02, .76), variation);
        }
        float3 orm = (flags & 8192u) != 0u ? material.ormMap.SampleGrad(uv, dx, dy).rgb : float3(1, 1, 0);
        float plantTransmission = 1;
        if ((flags & 131072u) != 0u) {
            // Atlas panels distinguish thin leaves/petals from opaque caps and stems.
            int tissue = int(texCoord.x * 4);
            float2 leafUv = float2(frac(texCoord.x * 4), texCoord.y);
            plantTransmission = tissue < 2 ? lerp(.35, 1, smoothstep(.015, .09, abs(leafUv.x - .5))) : .06;
            orm.r *= lerp(.62, 1, smoothstep(0, .3, localHeight));
        }
        if (M.surfaceClass() == 2u) {
            orm = float3(lerp(.74, 1, groundData.a) * rockCavity, groundData.b, 0);
            // Damp soil darkens and smooths close to the water line, continuously across materials.
            float wet = (1 - smoothstep(.04, .45, worldPosition.y + frame.atmosphere.y - frame.ambient.w)) * .65;
            wet = max(wet, frame.surfaceWeather.x * (soilWeight + sandWeight * .7 + looseStoneWeight * .7));
            base.rgb *= 1 - wet * lerp(.40, .25, looseStoneWeight);
            // Wet scree darkens but retains the rough faces and gaps between
            // stones. Rain alone must not turn a permeable slope into a mirror.
            orm.g = lerp(orm.g, lerp(.29, max(.55, orm.g * .85), looseStoneWeight), wet);
            puddle = soilWeight * smoothstep(.55, .95, frame.surfaceWeather.x) *
                     (1 - smoothstep(.25, .52, groundData.a)) * smoothstep(.98, .998, normalize(worldNormal).y) *
                     (1 - smoothstep(30, 100, length(worldPosition))) * .35 *
                     smoothstep(.48, .72, terrainNoise((worldPosition.xz + frame.cameraOffset.xz) * .5)) *
                     (1 - looseStoneWeight) * (1 - looseStoneWeight);
            if (puddle > .01) {
                float2 rainUv = (worldPosition.xz + frame.cameraOffset.xz) * 3;
                float2 center = float2(hash(floorMod(floor(rainUv), 1536)), hash(floorMod(floor(rainUv) + 7, 1536)));
                float2 ring = frac(rainUv) - center;
                float radius = length(ring), age = frac(frame.sunTime.w * 1.4 + center.x);
                float ripple = sin(radius * 70 - age * 32) * exp(-abs(radius - age * .6) * 18) * (1 - age) *
                               frame.sunColorRain.w * .035 * sin(frac(rainUv.x) * 3.14159) *
                               sin(frac(rainUv.y) * 3.14159);
                float3 puddleNormal = normalize(float3(ring.x * ripple, 1, ring.y * ripple));
                n = normalize(lerp(n, puddleNormal, puddle));
                orm.g = lerp(orm.g, .10, puddle);
            }
        }
        float rough = clamp(orm.g * materialFactors.y, .08, 1), metal = orm.b * materialFactors.x;
        if (mineSurface) {
            // Large mineral mottling survives minification. Damp stone has a lower
            // roughness, so moving torchlight catches it without making all rock glossy.
            // World-anchored periodic variation joins across cells and survives the
            // renderer's 512 m origin rebases, including vertical shafts.
            float3 rockPosition = worldPosition + frame.cameraOffset.xyz;
            float2 rockUv = float2(rockPosition.x + rockPosition.z, rockPosition.y) * .25;
            float macro = periodicGroundNoise(rockUv, 32) * .65 + periodicGroundNoise(rockUv * 4, 32) * .35;
            float damp = materialFactors.w > .02 ? smoothstep(.52, .78, macro) * .72 : 0;
            base.rgb *= (.85 + .26 * macro) * (1 - damp * .26);
            rough = lerp(rough, .26, damp);
        }
        if (entranceBlend > .001) {
            blendMineEntrance(terrainMaterial - 1u, entranceBlend, worldPosition, dp1, dp2,
                              normalize(worldNormal), tint.rgb, base, n, rough, orm.r);
            barkCavity = lerp(barkCavity, 1, entranceBlend);
            barkShadow = lerp(barkShadow, 1, entranceBlend);
        }
        if (mineSurface || M.surfaceClass() == 2u) {
            // Unresolved rock/ground normals need the same specular filtering as
            // mine walls; otherwise tiny moving facets produce bright sparkles.
            float3 nx = ddx(n), ny = ddy(n);
            rough = clamp(sqrt(rough * rough + min(.18, .35 * (dot(nx, nx) + dot(ny, ny)))), mineSurface ? .22 : .08, 1);
        }
        if (barkSurface)
            rough = clamp(rough * lerp(.9, 1.12, barkAge), .65, 1);
        // Bump textures only change lighting. Letting their filtered normals
        // change the depth bias makes self-shadows flicker while the camera moves.
        float3 shadowNormal = mineSurface || M.surfaceClass() == 2u ? normalize(worldNormal) : n;
        float shadow = visibility(shadowNormal, sun) * barkShadow * ((flags & 32u) != 0u ? mineDaylight(worldPosition) : 1);
        float3 lighting = ((flags & 32u) != 0u ? frame.ambient.rgb * mineDaylight(worldPosition) * .35 : frame.ambient.rgb) * orm.r * barkCavity +
                          max(dot(n, sun), 0) * frame.sunColorRain.rgb * shadow;
        if (foliage) {
            // Thin leaves transmit warm sunlight and retain cool, shaded undersides.
            float transmission = pow(max(dot(-sun, viewDir), 0), 4) * .55 + max(dot(-n, sun), 0) * .22;
            lighting += frame.sunColorRain.rgb * shadow * transmission * plantTransmission;
        }
        float3 result = base.rgb * lighting;
        if (mineSurface) {
            result += evaluateSpecular<GGX<3>>(n, viewDir, sun, rough, float3(.04)) * frame.sunColorRain.rgb * shadow;
        } else if (M.surfaceClass() == 2u || (flags & 131072u) != 0u) {
            result += evaluateSpecular<GGX<2>>(n, viewDir, sun, rough, float3(.035)) * frame.sunColorRain.rgb * shadow;
        } else {
            result += evaluateSpecular<BlinnPhong>(n, viewDir, sun, rough, lerp(float3(.04), base.rgb, metal)) *
                      frame.sunColorRain.rgb * shadow;
        }
        for (int i = 0; i < 8; i++)
            if (frame.lightPosition[i].w > 0) {
                float3 delta = frame.lightPosition[i].xyz - worldPosition;
                float d = length(delta), atten = max(0, 1 - d / frame.lightPosition[i].w);
                if (atten > 0) {
                    float3 lightDir = delta / max(d, .0001);
                    float shadow = frame.lightColor[i].w > 0 && (flags & 8u) == 0u
                                       ? localVisibility(worldPosition, shadowNormal)
                                       : 1;
                    if (mineSurface && i == 0 && barkWeight > .001) {
                        // Four close-range height probes let the primary torch shade
                        // inside fractures too; geometry supplies the larger shadows.
                        float3 lightTS = mul(transpose(tangentFrame), lightDir);
                        if (lightTS.z > .1) {
                            float2 ray = lightTS.xy / lightTS.z * mineUvPerMetre * materialFactors.w * barkWeight;
                            for (int probe = 1; probe <= 4; ++probe) {
                                float rise = mineReliefDepth * float(probe) * .25;
                                float blocker = 1 - material.normalMap.SampleGrad(uv + ray * rise, dx, dy).a;
                                shadow = min(shadow, 1 - barkWeight * .7 *
                                                             smoothstep(.025, .1, mineReliefDepth - rise - blocker));
                            }
                        }
                    }
                    float diffuse = max(0, dot(n, lightDir));
                    if (foliage)
                        diffuse += max(0, dot(-n, lightDir)) * .3 * plantTransmission;
                    // Finite emitter radius softens the near field; smooth cutoff bounds light work.
                    float falloff = atten * atten / (1 + d * d * .65);
                    result += base.rgb * frame.lightColor[i].rgb * falloff * diffuse * shadow;
                    if (mineSurface)
                        result += evaluateSpecular<GGX<3>>(n, viewDir, lightDir, rough, float3(.04)) *
                                  frame.lightColor[i].rgb * falloff * shadow;
                }
            }
        if (puddle > .01) {
            float3 reflected = reflect(-viewDir, n);
            float3 sky = frame.skyFog.rgb * lerp(.55, 1, max(0, reflected.y));
            sky += frame.sunColorRain.rgb * pow(max(dot(reflected, sun), 0), 128) * shadow;
            float grazing = 1 - saturate(dot(n, viewDir));
            float fresnel = .025 + .975 * grazing * grazing * grazing * grazing * grazing;
            result = lerp(result, sky, puddle * fresnel);
        }
        if ((flags & 1u) != 0u)
            result = base.rgb;
        if (M.surfaceClass() == 3u && (flags & 2u) != 0u) {
            shadeWater(viewDir, sun, shadow);
            return;
        }
        const float waterDepth = frame.ambient.w - (worldPosition.y + frame.atmosphere.y);
        if ((flags & (2u | 8u | 32u)) == 0u && waterDepth > .08 && !inMineAir(worldPosition)) {
            // Sunlight loses its warm wavelengths on the trip down from the surface.
            result *= exp(-float3(.055,.028,.014)*waterDepth);
            float caustic = causticLight(worldPosition.xz+frame.cameraOffset.xz,frame.sunTime.w);
            result += base.rgb * frame.sunColorRain.rgb * caustic * max(0,n.y) * exp(-waterDepth*.09) * shadow * .48;
        }
        finishSurface(result, base.a);
    }
};
SurfaceOutput shadeMaterial<M : IMaterialPolicy, let waterOnly : bool = false>(WorldVaryings input, bool frontFacing) {
    if(push.unused0>=10u) {
        if(dot(frame.mirrorPlane[push.unused0-10u],float4(input.worldPosition,1))<.005) discard;
        frontFacing=!frontFacing; // Reflection reverses handedness; pipelines are two-sided.
    }
    if(input.mirror>0u && push.unused0==0u) {
        if(!frontFacing) return temporalSurface(input,float4(.12,.12,.13,1),float4(0));
        uint index=input.mirror-1u;
        float4 clip=mul(frame.mirrorVp[index],float4(input.worldPosition,1));
        float2 uv=clip.xy/clip.w*.5+.5;
        float4 reflected=index==0u ? mirror0.Sample(uv) : mirror1.Sample(uv);
        return temporalSurface(input,float4(reflected.rgb*.94,1),float4((input.flags&4u)!=0u?1:0,0,0,1));
    }
    SurfaceShader<M> s = {};
    s.texCoord = input.texCoord;
    s.tint = input.tint;
    s.worldPosition = input.worldPosition;
    s.worldNormal = input.worldNormal;
    s.flags = input.flags;
    s.materialFactors = input.materialFactors;
    s.terrainMaterial = input.terrainMaterial;
    s.lodTransition = input.lodTransition;
    s.terrainPage = input.terrainPage;
    s.localHeight = input.localHeight;
    s.rockBroad = input.rockBroad;
    s.rockJoints = input.rockJoints;
    s.fragmentPosition = input.clipPosition;
    s.frontFacing = frontFacing;
    if (waterOnly) s.shadeOcean();
    else s.shade();
    return temporalSurface(input, s.outColor, s.outSelection);
}
[shader("fragment")]
SurfaceOutput worldFragment(WorldVaryings input, bool frontFacing : SV_IsFrontFace) {
    return shadeMaterial<ObjectMaterial>(input, frontFacing);
}

[shader("fragment")]
SurfaceOutput barkFragment(WorldVaryings input, bool frontFacing : SV_IsFrontFace) {
    return shadeMaterial<ReliefMaterial>(input, frontFacing);
}

[shader("fragment")]
SurfaceOutput terrainFragment(WorldVaryings input, bool frontFacing : SV_IsFrontFace) {
    return shadeMaterial<TerrainMaterial>(input, frontFacing);
}

[shader("fragment")]
SurfaceOutput waterFragment(WorldVaryings input, bool frontFacing : SV_IsFrontFace) {
    return shadeMaterial<TransparentMaterial>(input, frontFacing);
}

// The renderer checks every packed instance against waterShaderFlags. Keeping
// unrelated materials/effects out of this program avoids nonfinite fragments on
// Radeon/MoltenVK without changing the water's lighting or refraction math.
[shader("fragment")]
SurfaceOutput oceanWaterFragment(WorldVaryings input, bool frontFacing : SV_IsFrontFace) {
    input.flags = (input.flags & 0x00040036u) | 2u;
    return shadeMaterial<TransparentMaterial, true>(input, frontFacing);
}

// Same materials and lighting, with impossible particle/terrain branches removed.
[shader("fragment")]
SurfaceOutput sceneryFragment(WorldVaryings input, bool frontFacing : SV_IsFrontFace) {
    input.flags &= 0x040fb82du;
    return shadeMaterial<ObjectMaterial>(input, frontFacing);
}
[shader("fragment")]
SurfaceOutput sceneryBarkFragment(WorldVaryings input, bool frontFacing : SV_IsFrontFace) {
    input.flags &= 0x040fb82du;
    return shadeMaterial<ReliefMaterial>(input, frontFacing);
}

// The renderer checks every instance against solidTerrainShaderFlags. Keep the
// original material math, but compile out particles, foliage, bark and object effects.
[earlydepthstencil]
[shader("fragment")]
SurfaceOutput solidTerrainFragment(WorldVaryings input, bool frontFacing : SV_IsFrontFace) {
    input.flags &= 0x928400a5u;
    return shadeMaterial<TerrainMaterial>(input, frontFacing);
}
