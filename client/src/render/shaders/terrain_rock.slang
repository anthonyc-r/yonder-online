import shader_math;
import materials;
import rock_noise;
import frame;
void terrainRock(float3 p, float3 px, float3 py, float3 geometricNormal, float weight, inout float4 base,
                 inout float4 detail, inout float3 n, out float cavity, uint flags, float4 rockBroad, float4 rockJoints,
                 float4 tint, float3 rockLayers) {
    float3 axes = pow(abs(geometricNormal), float3(4));
    axes /= max(dot(axes, float3(1)), .0001);
    float4 stone = float4(0), data = float4(0);
    float3 micro = float3(0);
    float closeDetail = 1 - smoothstep(3, 9, length(p - frame.cameraOffset.xyz));
    int grainAxis = axes.x >= axes.y && axes.x >= axes.z ? 0 : axes.y >= axes.z ? 1 : 2;
    int grainLayer = rockLayers.x >= rockLayers.y && rockLayers.x >= rockLayers.z ? 0 : rockLayers.y >= rockLayers.z ? 1 : 2;
    float4 grain = float4(.5);
    if (closeDetail > .001) {
        // Select coordinates before sampling, so a pixel pays for one fine
        // texture fetch even where neighbouring pixels choose different axes.
        float2 uv = grainAxis == 0 ? p.zy : grainAxis == 1 ? p.xz : p.xy;
        float2 dx = grainAxis == 0 ? px.zy : grainAxis == 1 ? px.xz : px.xy;
        float2 dy = grainAxis == 0 ? py.zy : grainAxis == 1 ? py.xz : py.xy;
        uint layer = grainLayer == 0 ? 4u : grainLayer == 1 ? 12u : 13u;
        grain = material.terrainDetail.SampleGrad(float3(uv * 2 + float2(.31, .67), layer), dx * 2, dy * 2);
    }
    // The side projections include height: vertical cliffs no longer stretch
    // a single row of the horizontal ground texture over hundreds of metres.
    for (int axis = 0; axis < 3; ++axis) {
        if (axes[axis] < .001)
            continue;
        float2 uv = axis == 0 ? p.zy : axis == 1 ? p.xz : p.xy;
        float2 dx = axis == 0 ? px.zy : axis == 1 ? px.xz : px.xy;
        float2 dy = axis == 0 ? py.zy : axis == 1 ? py.xz : py.xy;
        float4 sampleDetail = float4(0), sampleStone = float4(0);
        for (int layer = 0; layer < 3; ++layer) {
            if (rockLayers[layer] <= 0)
                continue;
            uint id = layer == 0 ? 4u : layer == 1 ? 12u : 13u;
            float4 layerDetail = material.terrainDetail.SampleGrad(float3(uv * .25, id), dx * .25, dy * .25);
            float4 layerStone = material.terrainAlbedo.SampleGrad(float3(uv * .25, id), dx * .25, dy * .25);
            if (closeDetail > .001 && axis == grainAxis && layer == grainLayer) {
                // One fine sample on the dominant stone/projection overlays the
                // four-metre geological map. Low contrast hides projection seams.
                // Keep the large formations while increasing nearby texel density
                // eightfold; mip gradients remove grain before it can shimmer.
                layerDetail.xy += (grain.xy - .5) * closeDetail * .38;
                layerStone.rgb *= 1 + (grain.a - .5) * closeDetail * .16;
            }
            sampleDetail += layerDetail * rockLayers[layer];
            sampleStone += layerStone * rockLayers[layer];
        }
        stone += sampleStone * axes[axis];
        data += sampleDetail * axes[axis];
        float2 slope = sampleDetail.xy * 2 - 1;
        micro += (axis == 0   ? float3(0, slope.y, slope.x)
                  : axis == 1 ? float3(slope.x, 0, slope.y)
                              : float3(slope.x, slope.y, 0)) *
                 axes[axis];
    }
    float4 broad, joints;
    if ((flags & 8388608u) != 0u) {
        // These 16–64 m fields are smoothly interpolated from the tessellated
        // vertices nearby, avoiding sixteen 3D hash probes per rock pixel.
        broad = rockBroad;
        joints = rockJoints;
    } else
        rockGeology(p, px, py, broad, joints);
    float seam = joints.x - .5;
    float recess = 1 - smoothstep(.025, .16, abs(seam));
    float phase = p.y * .3926990817 + broad.x * 12 + joints.x * 3;
    float3 phaseGradient = float3(0, .3926990817, 0) + broad.yzw * 12 + joints.yzw * 3;
    float layerFade = 1 - smoothstep(.8, 3, max(abs(dot(phaseGradient, px)), abs(dot(phaseGradient, py))));
    float bedding = sin(phase) * layerFade;
    // Rounded joint crests keep the normal continuous at the centre of a seam.
    // Fine chips come from the already-filtered stone maps, not another 3D field.
    float3 gradient = broad.yzw * 4 + joints.yzw * (seam / sqrt(seam * seam + .0064)) * 6 +
                      cos(phase) * phaseGradient * .075 * layerFade - micro * .30;
    float3 rockNormal = normalize(geometricNormal - (gradient - geometricNormal * dot(gradient, geometricNormal)));
    float3 mineral = lerp(float3(.80, .86, .92), float3(1.10, 1.02, .88), broad.x);
    stone.rgb *= mineral * (.83 + .32 * broad.x + .035 * bedding) * (1 - .22 * recess);
    base = lerp(base, stone * tint, weight);
    detail = lerp(detail, data, weight);
    n = normalize(lerp(n, rockNormal, weight));
    cavity = 1 - recess * weight * .22;
}
