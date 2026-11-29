import terrain_pages;
import shader_math;
import frame;
import scene_types;
import stage_types;
import water;
import surface_effects;
import terrain_relief;
import ground_detail;
[[vk::binding(1, 0)]] StructuredBuffer<Instance> instances;
[[vk::binding(2, 0)]] StructuredBuffer<uint> visible;
[[vk::binding(3, 0)]] StructuredBuffer<float4x4> bones;
[[vk::binding(8, 0)]] Sampler2D depthPyramid;
float shoreWaveAmplitude(float3 position) {
    float4 clip = mul(frame.vp, float4(position, 1));
    float2 screen = clip.xy / clip.w * .5 + .5;
    if (clip.w > 0 && all((screen >= float2(0))) && all((screen <= float2(1)))) {
        float floorDistance = viewDepth(depthPyramid.SampleLevel(screen, 0).r);
        // Water and its splash rings follow the same shallow-water attenuation.
        return lerp(.20, 1, smoothstep(0, .7, floorDistance - clip.w));
    }
    return 1;
}
interface IVertexPass { static bool shadowOnly(); static bool sceneryOnly(); };
struct MainView : IVertexPass {
    static bool shadowOnly() { return false; }
    static bool sceneryOnly() { return false; }
};
struct ShadowView : IVertexPass {
    static bool shadowOnly() { return true; }
    static bool sceneryOnly() { return false; }
};
struct SceneryView : IVertexPass {
    static bool shadowOnly() { return false; }
    static bool sceneryOnly() { return true; }
};
struct SceneryShadow : IVertexPass {
    static bool shadowOnly() { return true; }
    static bool sceneryOnly() { return true; }
};
WorldVaryings transformVertex<P : IVertexPass>(VertexInput input, uint instanceID) {
    WorldVaryings output = {};
    Instance item = instances[visible[instanceID]];
    // Renderer checks every member of a batch before selecting this specialization.
    // Keep this mask synchronized with sceneryShaderFlags in RenderTypes.h.
    if (P.sceneryOnly()) item.data.z &= 0x040fb82du;
    float3 localPosition = input.position, localNormal = input.normal;
    float waterAmplitude = 1, dustLife = 0;
    float detailCoverage = 1, flameCoverage = 1;
    bool dust = (item.data.z & 2097152u) != 0u;
    bool splash = (item.data.z & 4194304u) != 0u;
    bool waterSplash = false;
    bool relief = (item.data.z & 8388608u) != 0u;
    bool clutter = (item.data.z & 16777216u) != 0u;
    float particleSeed =
        frac(input.position.y + sin(dot(column(item.model, 3).xz, float2(.3558835, .2331651))) * 43.13);
    if (splash)
        dustLife = frac(particleSeed + frame.sunTime.w * 2.3);
    if (dust) {
        dustLife = frac(particleSeed + frame.sunTime.w * .32);
        localPosition.x = frac(input.position.x * .25 + dustLife * .7) * 4;
        localPosition.z = -frac(-input.position.z * .25 + dustLife * .12) * 4;
    }
    output.terrainMaterial = (item.data.z & 33554432u) != 0u ? input.joints.x : 0u;
    if (!P.shadowOnly()) {
        output.terrainPage = item.data.y;
    }
    if ((item.data.z & 128u) != 0u) {
        bool grass = (item.data.z & 1048576u) != 0u;
        bool tileEffect = (item.data.z & 32505856u) != 0u;
        uint page = item.data.y * 6601u, x = tileEffect ? uint(item.color.x) : input.joints.x,
             y = tileEffect ? uint(item.color.y) : input.joints.y;
        uint mask = terrain[page + 1089u + (y + 1u) * 34u + x + 1u];
        output.terrainMaterial = mask & 255u;
        if ((mask & 256u) != 0u || (clutter && (mask & 512u) != 0u) ||
            (grass && ((mask & 255u) != 0u || (mask & 512u) != 0u)) || (dust && (mask & 255u) != 2u)) {
            output.clipPosition = float4(2, 2, 2, 1);
            return output;
        }
        uint corner = page + y * 33u + x;
        float h00 = asfloat(terrain[corner]), h10 = asfloat(terrain[corner + 1u]), h01 = asfloat(terrain[corner + 33u]),
              h11 = asfloat(terrain[corner + 34u]);
        if (!grass && !dust && !splash && !relief && !clutter && frame.cameraOffset.w > 0) {
            float2 center =
                column(item.model, 3).xz + float2(float(x) * 4 + 2, -float(y) * 4 - 2) - frame.cameraOffset.xz;
            float radius = rockReliefTile(mask, float4(h00, h10, h01, h11)) ? 68 : 12;
            if (length(center) < radius) {
                output.clipPosition = float4(2, 2, 2, 1);
                return output;
            }
        }
        float u = localPosition.x * .25 - (tileEffect ? 0 : float(x)),
              v = -localPosition.z * .25 - (tileEffect ? 0 : float(y));
        localPosition.y = lerp(lerp(h00, h10, u), lerp(h01, h11, u), v);
        // Shore rejection must agree for every vertex of a blade or clump.
        // Clipping individual submerged vertices to a fixed screen corner
        // stretches surviving triangles across the water.
        if (grass || clutter) {
            float2 rootUv = float2(input.joints.zw) / 65535;
            float2 worldRoot = column(item.model, 3).xz + rootUv * float2(4, -4);
            float2 root = worldRoot - frame.cameraOffset.xz;
            // Every vertex in a blade/clump uses the same fade. Keep its full
            // shape and reject out-of-range primitives before rasterization.
            detailCoverage = clutter ? groundClutterCoverage(worldRoot, length(root)) :
                                       1 - smoothstep(5, 10, length(root));
            float rootHeight = lerp(lerp(h00, h10, rootUv.x), lerp(h01, h11, rootUv.x), rootUv.y);
            if (rootHeight <= frame.ambient.w + .08 || detailCoverage <= 0) {
                output.clipPosition = float4(2, 2, 2, 1);
                return output;
            }
        }
        localNormal = normalize(float3(-lerp(h10 - h00, h11 - h01, v) * .25, 1, lerp(h01 - h00, h11 - h10, u) * .25));
        if (!tileEffect)
            localNormal = terrainSmoothNormal(page, int2(x, y), float2(u, v), localNormal);
        if (tileEffect) {
            float2 world = column(item.model, 3).xz + localPosition.xz;
            float3 shape = terrainReliefAt(page, int2(x, y), float2(u, v), world, localPosition.y, localNormal);
            localPosition.y += shape.x;
            localNormal = normalize(localNormal + float3(-shape.y, 0, -shape.z));
        }
        if (clutter) {
            localPosition.y += (input.position.y + .035) * item.color.z - .035;
            localNormal = normalize(float3(input.normal.x, input.normal.y / max(.001, item.color.z), input.normal.z) +
                                    float3(localNormal.x, 0, localNormal.z));
        }
        if (grass || dust || splash) {
            if (dust && localPosition.y <= frame.ambient.w + .08) {
                output.clipPosition = float4(2, 2, 2, 1);
                return output;
            }
            if (splash) {
                waterSplash = localPosition.y <= frame.ambient.w;
                localPosition.y = max(localPosition.y, frame.ambient.w) + .012;
            } else
                localPosition.y += grass ? input.position.y * .42 : .025 + dustLife * .23;
            if (grass)
                localNormal = input.normal;
        }
    }
    if ((item.data.z & 64u) != 0u) {
        float rain = frame.sunColorRain.w;
        float density = frac(sin(dot(input.position.xz, float2(127.1, 311.7))) * 43758.5453);
        if (density > lerp(.035 * rain, rain * rain, .85)) {
            output.clipPosition = float4(2, 2, 2, 1);
            return output;
        }
        float snow=item.color.w;
        float speed = lerp(lerp(13,23,rain),lerp(.8,3.2,rain),snow) * (.8 + input.position.x * .4);
        float gust = sin(frame.sunTime.w * .8) * .3 + sin(frame.sunTime.w * 1.7) * .12;
        float windStrength = .35 + 1.4 * frame.surfaceWeather.w;
        float2 wind = float2(2.2 + 4 * rain + gust, 1.1 + rain) * windStrength;
        // World-anchored periodic volume prevents drops following the camera.
        float3 camera = column(item.model, 3).xyz;
        float3 travel = float3((2.2 + 4 * rain) * windStrength, -speed, (1.1 + rain) * windStrength) * frame.sunTime.w;
        travel.x -= cos(frame.sunTime.w * .8) * .375 + cos(frame.sunTime.w * 1.7) * .070588;
        localPosition =
            floorMod(input.position * float3(32, 16, 32) + travel - camera, float3(32, 16, 32)) - float3(16, 8, 16);
        float3 right = normalize(float3(column(frame.vp, 0)[0], column(frame.vp, 1)[0], column(frame.vp, 2)[0]));
        float width = lerp(lerp(.006,.018,rain),.065,snow) * (.7 + input.position.z * .6);
        float streak = lerp(lerp(.28,.85,rain),.12,snow) * (.6 + input.position.x * .8);
        localPosition += right * input.uv.x * width + normalize(float3(-wind.x, speed, -wind.y)) * input.uv.y * streak;
    }
    if ((item.data.z & 536870912u) != 0u) {
        float phase=item.color.w+frame.sunTime.w*.35;
        localPosition.x += sin(frame.sunTime.w*7+input.position.z*15+item.color.w)*.025*smoothstep(.0,.3,input.position.z);
        float angle=phase+3.14159265;
        float2x2 rotation=float2x2(cos(angle),-sin(angle),sin(angle),cos(angle));
        localPosition.xz=mul(rotation,localPosition.xz)+float2(cos(phase),sin(phase))*.85;
        localNormal.xz=mul(rotation,localNormal.xz);
        localPosition.y+=sin(phase*2)*.025;
    }
    if ((item.data.z & 1073741824u) != 0u && item.color.z < .5 && input.uv.x != 0) {
        // CPU supplies a bounded wing angle from shared world time. No local
        // renderer clock enters wildlife motion. UV.x identifies the wing side.
        float angle = item.color.x * input.uv.x;
        float2x2 hinge = float2x2(cos(angle), -sin(angle), sin(angle), cos(angle));
        localPosition.xy = mul(hinge, localPosition.xy);
        localNormal.xy = mul(hinge, localNormal.xy);
    }
    bool crawler = (item.data.z & 1073741824u) != 0u && item.color.z > .5;
    bool plantCrawler = crawler && item.color.z < 1.5;
    float3 crawlerPosition = localPosition;
    if (crawler && item.data.y != 0xffffffffu) {
        localPosition.z += input.uv.x * item.color.x * .0015;
        crawlerPosition = localPosition;
        float4x4 attachment = bones[item.data.y];
        localPosition = mul(attachment, float4(localPosition, 1)).xyz;
        localNormal = normalize(mul((float3x3)attachment, localNormal));
    }
    float4x4 skin = identity4();
    bool skinned = !crawler && !P.sceneryOnly() && dot(input.weights, float4(1)) > .001 && item.data.y != 0xffffffffu;
    float4 p;
    if (skinned) {
        skin = bones[item.data.y + input.joints.x] * input.weights.x +
               bones[item.data.y + input.joints.y] * input.weights.y +
               bones[item.data.y + input.joints.z] * input.weights.z +
               bones[item.data.y + input.joints.w] * input.weights.w;
        p = mul(mul(item.model, skin), float4(localPosition, 1));
    } else {
        // Keep the identity skin matrix out of the unskinned hot path. A merged
        // matrix otherwise makes every forest vertex execute a matrix product.
        p = mul(item.model, float4(localPosition, 1));
    }
    // Preserve geometry motion before procedural world-space offsets. Previous
    // bone palettes live in this frame's buffer: no in-flight buffer is reused.
    float3 temporalBase = p.xyz, previousBase = p.xyz;
    float4x4 previousModel = item.model;
    bool temporalPass = !P.shadowOnly() && push.unused0 == 0u && frame.temporal.x > 0;
    if (temporalPass) {
        if (item.previousData.y == 1u)
            previousModel = item.previousModel;
        float3 previousLocal = localPosition;
        uint previousBones = item.previousData.y == 1u ? item.previousData.x : item.data.y;
        if (crawler && previousBones != 0xffffffffu)
            previousLocal = mul(bones[previousBones], float4(crawlerPosition, 1)).xyz;
        if (skinned && previousBones != 0xffffffffu) {
            float4x4 previousSkin = bones[previousBones + input.joints.x] * input.weights.x +
                                   bones[previousBones + input.joints.y] * input.weights.y +
                                   bones[previousBones + input.joints.z] * input.weights.z +
                                   bones[previousBones + input.joints.w] * input.weights.w;
            previousBase = mul(mul(previousModel, previousSkin), float4(previousLocal, 1)).xyz;
        } else
            previousBase = mul(previousModel, float4(previousLocal, 1)).xyz;
    }
    if ((item.data.z & 1048576u) != 0u) {
        float h = input.position.y;
        float2 root = p.xz - frame.cameraOffset.xz;
        float variation = .82 + .18 * sin(p.x * .1227185 + sin(p.z * .2086214));
        float pressed = surfaceDisturbance(root).x;
        p.y -= h * .42 * (1 - variation * (1 - pressed * .82));
        float sway = sin(frame.sunTime.w * 1.5 + p.x * .3558835 + p.z * .2331651);
        float flutter = sin(frame.sunTime.w * 3.7 + p.x * 2.1598449 + p.z * 1.7794177) * .16;
        p.xz += float2(.095, .045) * h * h * ((sway + flutter) * (.3 + frame.surfaceWeather.w * .7) + pressed * 1.5);
    }
    if (((item.data.z & 131072u) != 0u || plantCrawler) && frame.cameraOffset.w > 0) {
        float2 root = column(item.model, 3).xz;
        float height = column(item.model, 3).y + frame.atmosphere.y - frame.cameraOffset.y;
        float weight = reliefDistanceWeight(root, height);
        if (weight > 0)
            p.y += reliefField(root).x * weight;
    }

    if ((item.data.z & 131072u) != 0u || plantCrawler) {
        float bend = localPosition.y * localPosition.y;
        p.xz += float2(.10, .065) * bend *
                sin(frame.vegetationMotion.x + frame.vegetationMotion.y + column(item.model, 3).x * .7 + column(item.model, 3).z * .4);
    }
    if ((item.data.z & 32768u) != 0u && (item.data.z & 133120u) == 0u && input.uv.x >= .5) {
        float flutter = sin(frame.sunTime.w * 1.6 + column(item.model, 3).x * .13 + column(item.model, 3).z * .17 +
                            localPosition.y);
        p.xz += float2(.08, .045) * flutter * smoothstep(1, 5, localPosition.y);
    }
    if (dust) {
        float3 right = normalize(float3(column(frame.vp, 0)[0], column(frame.vp, 1)[0], column(frame.vp, 2)[0]));
        float3 up = -normalize(float3(column(frame.vp, 0)[1], column(frame.vp, 1)[1], column(frame.vp, 2)[1]));
        p.xyz += (right * (input.uv.x * 2 - 1) + up * (input.uv.y * 2 - 1)) * (.035 + dustLife * .07);
    }
    if (splash) {
        float size = .012 + dustLife * .075;
        p.xz += (input.uv * 2 - 1) * size;
    }
    output.worldPosition = p.xyz - frame.cameraOffset.xyz;
    if (skinned)
        output.worldNormal = normalize(mul(normalMatrix(mul(item.model, skin)), localNormal));
    else {
        // Draw transforms are translation/rotation/scale, without shear. Avoid a
        // general matrix inverse for every terrain, trunk and foliage vertex.
        float3x3 model = ((float3x3)(item.model));
        float3 scaleSquared = float3(dot(column(model, 0), column(model, 0)), dot(column(model, 1), column(model, 1)),
                                     dot(column(model, 2), column(model, 2)));
        output.worldNormal = normalize(mul(model, (localNormal / max(scaleSquared, float3(1e-12)))));
    }
    if ((item.data.z & 131072u) != 0u || plantCrawler) {
        // Inverse-transpose of the wind shear, matching the displaced surface.
        float sway = sin(frame.vegetationMotion.x + frame.vegetationMotion.y + column(item.model, 3).x * .7 + column(item.model, 3).z * .4);
        float slope = 2 * localPosition.y * sway / max(.001, length(column(item.model, 1).xyz));
        output.worldNormal.y -= dot(output.worldNormal.xz, float2(.10, .065)) * slope;
        output.worldNormal = normalize(output.worldNormal);
    }
    if (!P.shadowOnly()) {
        if (waterSplash) {
            float3 base = output.worldPosition - float3(0, .012, 0);
            output.worldPosition.y += waterWaves(base.xz + frame.cameraOffset.xz, frame.sunTime.w).x *
                                      shoreWaveAmplitude(base);
        }
        if ((item.data.z & 2u) != 0u) {
            output.worldPosition.xz = clamp(output.worldPosition.xz, frame.waterBounds.xy, frame.waterBounds.zw);
            float3 wave = waterWaves(output.worldPosition.xz + frame.cameraOffset.xz, frame.sunTime.w);
            float fade = 1 - smoothstep(52, 64, max(abs(localPosition.x), abs(localPosition.z)));
            fade *= shoreWaveAmplitude(output.worldPosition);
            waterAmplitude = fade;
            output.worldPosition.y += wave.x * fade;
            output.worldNormal = normalize(float3(-wave.y * fade, 1, -wave.z * fade));
        }
    }
    if ((item.data.z & 2048u) != 0u) {
        float3 root = column(item.model, 3).xyz - frame.cameraOffset.xyz;
        float2 facing = push.unused0 == 0u   ? -root.xz
                        : push.unused0 <= 3u ? frame.sunTime.xz
                                             : frame.localShadowLight.xz - root.xz;
        facing = dot(facing, facing) > 1e-8 ? normalize(facing) : float2(0, 1);
        float3 right = float3(facing.y, 0, -facing.x);
        float2 size = float2(length(column(item.model, 0).xyz), length(column(item.model, 1).xyz));
        if ((item.data.z & 1024u) != 0u && push.unused0 == 0u) {
            // Depth-pyramid level zero has half the drawable's resolution.
            float2 expanded = flameBillboardSize(root, size, 2 * float(textureExtent(depthPyramid, 0).y));
            // The small glow dims continuously with apparent source size. Alpha
            // remains the animation phase, so pass coverage through tint RGB.
            flameCoverage = sqrt(min(size.x / max(.00001, expanded.x), size.y / max(.00001, expanded.y)));
            size = expanded;
        }
        output.worldPosition = root + right * input.position.x * size.x + float3(0, input.position.y * size.y, 0);
        output.worldNormal = float3(facing.x, 0, facing.y);
    }
    output.texCoord = relief || clutter ? input.uv + item.color.xy * 2 : input.uv;
    output.tint = (item.data.z & 1048576u) != 0u ? input.color : input.color * item.color;
    if ((item.data.z & 1024u) != 0u) output.tint.rgb *= flameCoverage;
    // Texture-free flower fallbacks keep foliage untinted. Alpha encodes
    // pigment coverage on these meshes, not transparency.
    if ((item.data.z & (256u | 8192u)) == 256u)
        output.tint = float4(input.color.rgb * lerp(float3(1), item.color.rgb, input.color.a), item.color.a);
    if (relief)
        output.tint = float4(1);
    if (clutter)
        output.tint = float4(input.color.rgb, 1);
    if (clutter || (item.data.z & 1048576u) != 0u)
        output.tint.a = detailCoverage;
    if ((item.data.z & 33554432u) != 0u)
        output.tint = float4(1);
    if (splash)
        output.tint.a = particleSeed;
    if ((item.data.z & 536870912u) != 0u) output.tint.a=1;
    if ((item.data.z & 1073741824u) != 0u)
        output.tint = float4(input.color.rgb, item.color.y);
    output.flags = item.data.z;
    output.materialFactors = item.material;
    output.mirror = item.data.w >> 1;
    if (!P.shadowOnly()) {
        output.rockBroad = output.rockJoints = float4(0);
        output.localHeight = clutter                          ? input.color.a
                             : dust || splash                 ? dustLife
                             : (item.data.z & 2u) != 0u       ? waterAmplitude
                             : (item.data.z & 1048576u) != 0u ? input.position.y
                                                              : localPosition.y;
        // Entrance metadata is only consumed by the general colour pass.
        // Static scenery pipelines omit both attributes from their layout, so
        // exclude these reads at specialization time, not through a flag mask.
        if (!P.sceneryOnly()) {
            if ((item.data.z & 134217728u) != 0u && input.joints.x != 0u) {
                output.terrainMaterial = input.joints.x;
                output.localHeight = input.weights.x;
            }
        }
        uint seed = asuint(item.lod.z);
        if ((item.data.z & 131072u) != 0u) {
            uint2 root = asuint(float2(length(column(item.model, 0).xyz), column(item.model, 0).x));
            seed = root.x * 1664525u ^ root.y * 1013904223u;
            seed ^= seed >> 16;
        }
        output.lodTransition =
            float4(length(column(item.model, 3).xyz - frame.cameraOffset.xyz), item.lod.xy, float(seed & 65535u));
    }
    if (any((frame.highlightedObject.xy != uint2(0))) && all((asuint(item.lod.zw) == frame.highlightedObject.xy)))
        output.flags |= 4u;
    output.clipDistance=push.unused0>=10u ? dot(frame.mirrorPlane[push.unused0-10u],float4(output.worldPosition,1))-.005 : 1;
    output.clipPosition = mul(passViewProjection(push.unused0), float4(output.worldPosition, 1));
    if (temporalPass) {
        float3 previousPosition = output.worldPosition + previousBase - temporalBase;
        if ((item.data.z & 131072u) != 0u || plantCrawler) {
            float currentSway = sin(frame.vegetationMotion.x + frame.vegetationMotion.y +
                                    column(item.model, 3).x * .7 + column(item.model, 3).z * .4);
            float previousSway = sin(frame.temporal.z + frame.vegetationMotion.y +
                                     column(previousModel, 3).x * .7 + column(previousModel, 3).z * .4);
            previousPosition.xz += float2(.10, .065) * localPosition.y * localPosition.y * (previousSway - currentSway);
        }
        if ((item.data.z & 32768u) != 0u && (item.data.z & 133120u) == 0u && input.uv.x >= .5) {
            float currentFlutter = sin(frame.sunTime.w * 1.6 + column(item.model, 3).x * .13 +
                                       column(item.model, 3).z * .17 + localPosition.y);
            float previousFlutter = sin(frame.temporal.y * 1.6 + column(previousModel, 3).x * .13 +
                                        column(previousModel, 3).z * .17 + localPosition.y);
            previousPosition.xz += float2(.08, .045) * (previousFlutter - currentFlutter) * smoothstep(1, 5, localPosition.y);
        }
        output.currentClip = mul(frame.unjitteredViewProjection, float4(output.worldPosition, 1));
        output.previousClip = mul(frame.previousViewProjection, float4(previousPosition, 1));
        output.temporalHistory = item.previousData.y;
    }
    if ((item.data.z & 512u) != 0u)
        output.clipPosition.z = 0;
    return output;
}
// Vulkan indices include firstInstance, as required by the indirect visible list.
[shader("vertex")]
WorldVaryings worldVertex(VertexInput input, uint instanceID : SV_VulkanInstanceID) {
    return transformVertex<MainView>(input, instanceID);
}

struct ShadowVaryings {
    precise float4 clipPosition : SV_Position;
    [[vk::location(0)]] float detailCoverage : TEXCOORD0;
    [[vk::location(2)]] float2 texCoord : TEXCOORD2;
    [[vk::location(3)]] float4 tint : TEXCOORD3;
};

[shader("vertex")]
ShadowVaryings shadowVertex(VertexInput input, uint instanceID : SV_VulkanInstanceID) {
    let v = transformVertex<ShadowView>(input, instanceID);
    return {v.clipPosition, (v.flags & 16777216u) != 0u ? v.tint.a : 1, v.texCoord,
            float4(v.tint.rgb, (v.flags & 16777216u) != 0u ? 1 : v.tint.a)};
}

[shader("vertex")]
WorldVaryings sceneryVertex(VertexInput input, uint instanceID : SV_VulkanInstanceID) {
    return transformVertex<SceneryView>(input, instanceID);
}
[shader("vertex")]
ShadowVaryings sceneryShadowVertex(VertexInput input, uint instanceID : SV_VulkanInstanceID) {
    let v = transformVertex<SceneryShadow>(input, instanceID);
    return {v.clipPosition, 1, v.texCoord, v.tint};
}
