#include "rock-noise.glsl"
void terrainRock(vec3 p, vec3 px, vec3 py, vec3 geometricNormal, float weight,
                 inout vec4 base, inout vec4 detail, inout vec3 n, out float cavity) {
    vec3 axes = pow(abs(geometricNormal), vec3(4));
    axes /= max(dot(axes, vec3(1)), .0001);
    vec4 stone = vec4(0), data = vec4(0);
    vec3 micro = vec3(0);
    // The side projections include height: vertical cliffs no longer stretch
    // a single row of the horizontal ground texture over hundreds of metres.
    for (int axis = 0; axis < 3; ++axis) {
        if (axes[axis] < .001) continue;
        vec2 uv = axis == 0 ? p.zy : axis == 1 ? p.xz : p.xy;
        vec2 dx = axis == 0 ? px.zy : axis == 1 ? px.xz : px.xy;
        vec2 dy = axis == 0 ? py.zy : axis == 1 ? py.xz : py.xy;
        vec4 sampleDetail = textureGrad(terrainDetail, vec3(uv * .25, 4), dx * .25, dy * .25);
        stone += textureGrad(terrainAlbedo, vec3(uv * .25, 4), dx * .25, dy * .25) * axes[axis];
        data += sampleDetail * axes[axis];
        vec2 slope = sampleDetail.xy * 2 - 1;
        micro += (axis == 0 ? vec3(0, slope.y, slope.x) :
                  axis == 1 ? vec3(slope.x, 0, slope.y) : vec3(slope.x, slope.y, 0)) * axes[axis];
    }
    vec4 broad, joints;
    if ((flags & 8388608u) != 0u) {
        // These 16–64 m fields are smoothly interpolated from the tessellated
        // vertices nearby, avoiding sixteen 3D hash probes per rock pixel.
        broad = rockBroad; joints = rockJoints;
    } else rockGeology(p, px, py, broad, joints);
    float seam = joints.x - .5;
    float recess = 1 - smoothstep(.025, .16, abs(seam));
    float phase = p.y * .3926990817 + broad.x * 12 + joints.x * 3;
    vec3 phaseGradient = vec3(0, .3926990817, 0) + broad.yzw * 12 + joints.yzw * 3;
    float layerFade = 1 - smoothstep(.8, 3, max(abs(dot(phaseGradient, px)), abs(dot(phaseGradient, py))));
    float bedding = sin(phase) * layerFade;
    // Rounded joint crests keep the normal continuous at the centre of a seam.
    // Fine chips come from the already-filtered stone maps, not another 3D field.
    vec3 gradient = broad.yzw * 4 + joints.yzw * (seam / sqrt(seam * seam + .0064)) * 6 +
                    cos(phase) * phaseGradient * .075 * layerFade - micro * .30;
    vec3 rockNormal = normalize(geometricNormal - (gradient - geometricNormal * dot(gradient, geometricNormal)));
    vec3 mineral = mix(vec3(.80, .86, .92), vec3(1.10, 1.02, .88), broad.x);
    stone.rgb *= mineral * (.83 + .32 * broad.x + .035 * bedding) * (1 - .22 * recess);
    base = mix(base, stone * tint, weight);
    detail = mix(detail, data, weight);
    n = normalize(mix(n, rockNormal, weight));
    cavity = 1 - recess * weight * .22;
}
