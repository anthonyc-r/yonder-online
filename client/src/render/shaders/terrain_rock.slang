import shader_math;
import materials;
import rock_noise;
void terrainRock(float3 p, float3 px, float3 py, float3 geometricNormal, float weight, inout float4 base,
                 inout float4 detail, inout float3 n, out float cavity, uint flags, float4 rockBroad, float4 rockJoints,
                 float4 tint) {
    float3 axes = pow(abs(geometricNormal), float3(4));
    axes /= max(dot(axes, float3(1)), .0001);
    float4 stone = float4(0), data = float4(0);
    float3 micro = float3(0);
    // The side projections include height: vertical cliffs no longer stretch
    // a single row of the horizontal ground texture over hundreds of metres.
    for (int axis = 0; axis < 3; ++axis) {
        if (axes[axis] < .001)
            continue;
        float2 uv = axis == 0 ? p.zy : axis == 1 ? p.xz : p.xy;
        float2 dx = axis == 0 ? px.zy : axis == 1 ? px.xz : px.xy;
        float2 dy = axis == 0 ? py.zy : axis == 1 ? py.xz : py.xy;
        float4 sampleDetail = material.terrainDetail.SampleGrad(float3(uv * .25, 4), dx * .25, dy * .25);
        stone += material.terrainAlbedo.SampleGrad(float3(uv * .25, 4), dx * .25, dy * .25) * axes[axis];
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
