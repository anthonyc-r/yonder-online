import mine_air;
import shader_math;
import frame;
import local_shadow;
import underwater;

[[vk::binding(5, 0)]] Sampler2DArrayShadow shadowMap;
[[vk::binding(0, 1)]] Sampler2D sceneDepth;
[[vk::binding(1, 1)]][format("rgba16f")] RWTexture2D<float4> volume;
float shadowAt(float3 p) {
    float distance = length(p);
    int layer = distance < frame.shadowRanges.x ? 0 : distance < frame.shadowRanges.y ? 1 : 2;
    float4 clip = mul(frame.shadowVp[layer], float4(p, 1));
    float3 q = clip.xyz / clip.w;
    q.xy = q.xy * .5 + .5;
    if (any((q < float3(0))) || any((q > float3(1))))
        return 1;
    return shadowMap.SampleCmpLevelZero(float3(q.xy, float(layer)), q.z - .0003);
}
[shader("compute")]
[numthreads(8, 8, 1)]
void main(uint3 dispatchID : SV_DispatchThreadID) {
    int2 pixel = int2(dispatchID.xy), size = imageExtent(volume);
    if (any((pixel >= size)))
        return;
    float2 uv = (float2(pixel) + .5) / float2(size);
    float depth = sceneDepth.SampleLevel(uv, 0).r;
    float4 point = mul(frame.inverseVp, float4(uv * 2 - 1, depth, 1));
    float3 end = point.xyz / point.w;
    float distance = min(length(end), 70);
    float3 ray = normalize(end);
    bool underwater = submergedCamera();
    if (underwater && ray.y > .001) distance=min(distance,max(0,(frame.ambient.w-frame.atmosphere.y)/ray.y));
    if (frame.atmosphere.y > frame.ambient.w && ray.y < -.001)
        distance = min(distance, max(0, (frame.ambient.w - frame.atmosphere.y) / ray.y));
    float jitter = frac(52.9829189 * frac(dot(float2(pixel), float2(.06711056, .00583715))));
    float cosine = dot(ray, normalize(frame.sunTime.xyz)), g = .55;
    float phase = 2.8 * (1 - g * g) / (12.56637 * pow(1 + g * g - 2 * g * cosine, 1.5));
    // Spend extra samples only toward the light, where long canopy shafts expose
    // integration noise. Elsewhere retain the inexpensive 24-sample march.
    int steps = int(lerp(24, 48, smoothstep(.6, .95, cosine)));
    bool mineNearby = frame.mineCounts.x > 0;
    if (mineNearby) steps = 48;
    if (underwater) steps = 16;
    // Short dusty segments at a portal need dense near-camera sampling. A
    // uniform 70 m march can miss the entire segment and leave a checkerboard
    // of bright/attenuated sky. Midpoints keep this boundary temporally stable.
    jitter = mineNearby ? .5 : lerp(.5, jitter, .5);
    float transmittance = 1;
    float3 scattering = float3(0);
    for (int i = 0; i < steps; ++i) {
        float begin = float(i) / float(steps), end = float(i + 1) / float(steps);
        if (mineNearby) { begin *= begin; end *= end; }
        float stepSize = distance * (end - begin);
        float3 p = ray * (distance * lerp(begin, end, jitter));
        float height = p.y + 2;
        bool mine = inMineAir(p);
        float density = mine ? frame.mineCounts.z : frame.atmosphere.x * exp(-max(0, height - 2) * .10);
        if (underwater) density = .018;
        // Two drifting scales break the shafts into slow-moving pockets of dusty air.
        float3 world = p + frame.cameraOffset.xyz;
        // Integer harmonics of the 512 m origin cell stay continuous when it rebases.
        world *= 6.28318531 / 512;
        float drift = frame.sunTime.w * .035;
        density *= .75 + .20 * sin(world.x * 15 + sin(world.z * 11 + drift) + world.y * 20 - drift) +
                   .10 * sin(world.z * 50 - world.x * 30 + world.y * 34 + drift * 1.7);
        float extinction = exp(-density * stepSize);
        float daylight = mine ? mineDaylight(p) : 1;
        float3 light = (frame.ambient.rgb * (mine ? .045 : .16) +
                        frame.sunColorRain.rgb * phase * shadowAt(p)) * daylight;
        if (underwater) light = light * float3(.3,.75,.85) * exp(-max(0,frame.ambient.w-frame.atmosphere.y-p.y)*.045);
        // The two nearest lamps reveal dust even when there is no celestial light.
        // Reuse the forward-light list; no extra particles, buffers or shadow passes.
        for (int lamp = 0; lamp < 2; ++lamp) {
            float radius = frame.lightPosition[lamp].w;
            if (radius <= 0)
                continue;
            float attenuation = max(0, 1 - length(frame.lightPosition[lamp].xyz - p) / radius);
            if (attenuation > 0) {
                float d = length(frame.lightPosition[lamp].xyz - p);
                float shadow = frame.lightColor[lamp].w > 0 ? localVisibility(p, float3(0)) : 1;
                light += frame.lightColor[lamp].rgb * attenuation * attenuation * .12 * shadow / (1 + d * d * .65);
            }
        }
        scattering += transmittance * (1 - extinction) * light;
        transmittance *= extinction;
    }
    volume[pixel] = float4(scattering, transmittance);
}
