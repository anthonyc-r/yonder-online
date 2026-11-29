import shader_math;
import sky;
float waterWaveFilter(float2 frequency, float2 footprintAcross, float2 footprintAlong) {
    // Phase variation across a projected pixel, in radians. The box footprint
    // has variance width^2/12: a whole radian per pixel is still well resolved.
    // Keep this anisotropic so grazing views retain waves running across the
    // screen, then remove frequencies before they cross the sampling limit.
    float2 phaseSpan = float2(dot(frequency, footprintAcross), dot(frequency, footprintAlong));
    float spanSquared = dot(phaseSpan, phaseSpan);
    return exp2(-spanSquared * .0601122934) * (1 - smoothstep(2.2, 3.14159265, sqrt(spanSquared)));
}
// Periodic phases are continuous through the renderer's 512 m origin rebases.
float3 waterWaves(float2 p, float time, float2 footprintAcross = float2(0), float2 footprintAlong = float2(0)) {
    // A shared wind direction avoids the old criss-cross egg-box pattern.
    // Slowly bending the crests breaks straight repeating lines, with the
    // derivative included so displacement and lighting still agree.
    const float2 k[4] = {float2(18, 4), float2(29, -7), float2(43, 17), float2(71, -11)};
    const float amplitude[4] = {.12, .075, .035, .014};
    float2 bendFrequency = float2(3, -5) * .0122718463;
    float bendPhase = dot(p, bendFrequency) - time * .23;
    float bend = sin(bendPhase) * .65;
    float2 bendGradient = cos(bendPhase) * bendFrequency * .65;
    float3 wave = float3(0);
    [ForceUnroll]
    for (int i = 0; i < 4; ++i) {
        float2 frequency = k[i] * .0122718463;
        float phase = dot(p, frequency) - sqrt(9.81 * length(frequency)) * time + float(i) * 1.7 + bend;
        float crest = sin(phase), slope = cos(phase);
        // Slightly narrow crests and broad troughs without another trig call.
        float2 phaseGradient = frequency + bendGradient;
        float filtered = waterWaveFilter(phaseGradient, footprintAcross, footprintAlong);
        float crestFiltered = waterWaveFilter(phaseGradient * 2, footprintAcross, footprintAlong);
        wave.x += (crest * filtered + .18 * (crest * crest - .5) * crestFiltered) * amplitude[i];
        wave.yz += slope * (filtered + .36 * crest * crestFiltered) * amplitude[i] * phaseGradient;
    }
    return wave;
}

// GGX with correlated Smith visibility. The distribution of unresolved slopes
// supplies a continuous sun path when individual wavelets become subpixel.
// Bound every cosine and the half-vector length: grazing/antiparallel rays must
// not inject NaNs or extreme fireflies into the temporal reconstruction.
float waterSunReflection(float3 n, float3 view, float3 light, float footprint, float wind) {
    float nv = saturate(dot(n, view)), nl = saturate(dot(n, light));
    if (nv <= 0 || nl <= 0) return 0;
    float3 halfSum = view + light;
    float3 h = halfSum * rsqrt(max(dot(halfSum, halfSum), .000001));
    float nh = saturate(dot(n, h)), vh = saturate(dot(view, h));
    float alpha = .045 + saturate(wind) * .045 + .06 * smoothstep(.15, 8, footprint);
    float a2 = alpha * alpha;
    float denominator = nh * nh * (a2 - 1) + 1;
    float distribution = a2 / max(.000001, 3.14159265 * denominator * denominator);
    float visibility = .5 / max(.0001,
        nl * sqrt(nv * nv * (1 - a2) + a2) + nv * sqrt(nl * nl * (1 - a2) + a2));
    float grazing = 1 - vh;
    float fresnel = .02 + .98 * grazing * grazing * grazing * grazing * grazing;
    return min(4, distribution * visibility * fresnel * nl);
}

// Independent drifting ripples, with analytic slopes from the same samples.
// Each frequency band is filtered separately; metre-scale chop still breaks
// up reflections when a cliff viewpoint can no longer resolve fine ripples.
// Wrapped lattices keep all phases stable on rebasing.
float3 waterRipples(float2 p, float time, float footprint) {
    float2 chopUv = float2(p.x * 2 + p.y, p.y * 2 - p.x) * .25 + time * float2(-.11, .04);
    float3 chop = groundField(chopUv, 128);
    float chopResolved = 1 - smoothstep(.35, 3, footprint);
    float2 chopSlope = float2(2 * chop.y - chop.z, chop.y + 2 * chop.z) * (.25 * .16 * chopResolved);
    float chopCoverage = lerp(.5, chop.x, chopResolved);
    if (footprint >= .8) return float3(chopCoverage, chopSlope);
    float3 patches = groundField(p * .125 + time * float2(-.006, .004), 64);
    float2 q = float2(p.x * 2 + p.y, p.y * 2 - p.x) + time * float2(-.31, .09);
    float3 a = groundField(q + patches.x * .7, 512);
    float2 slope = float2(2 * a.y - a.z, a.y + 2 * a.z);
    slope += (a.y + a.z) * patches.yz * (.125 * .7);
    float resolved = 1 - smoothstep(.08, .30, footprint);
    float3 result = float3(a.x, slope * resolved * .028);
    if (footprint < .12) {
        float2 fineUv = float2(p.x * 5 - p.y * 3, p.x * 3 + p.y * 5) + time * float2(-.16, -.27);
        float3 b = groundField(fineUv, 512);
        float fineResolved = 1 - smoothstep(.035, .12, footprint);
        result.x = lerp(result.x, result.x * .75 + b.x * .25, fineResolved);
        result.yz += float2(5 * b.y + 3 * b.z, -3 * b.y + 5 * b.z) * (.008 * fineResolved);
    }
    result.yz *= .65 + patches.x * .7;
    result.yz += chopSlope;
    result.x = lerp(chopCoverage, result.x, resolved);
    return result;
}

float4 distantWaterSwell(float2 p, float time, float2 footprintAcross, float2 footprintAlong) {
    // Broad 95/54/35/22 m waves give cliff views a continuous range of scales.
    // Related wind directions and independent phase offsets avoid a regular
    // corrugated surface. Integer periods retain phase through origin rebases.
    const float2 frequencies[4] = {float2(5, 2) * .0122718463, float2(8, -5) * .0122718463,
                                   float2(13, 7) * .0122718463, float2(23, -6) * .0122718463};
    const float amplitudes[4] = {.62, .40, .26, .16};
    const float phaseOffsets[4] = {0, 2.13, 5.7, 1.23};
    const float bendWeights[4] = {3.2, -4, 5, -6};
    // One drifting 64 m field supplies curved crests and uneven wave groups.
    // Its analytic gradient keeps these variations in the actual wave slope,
    // and the eight-cell lattice wraps exactly at the 512 m origin boundary.
    float3 groups = groundField(p / 64 + time * float2(-.002, .0013), 8);
    float groupFootprint = max(length(footprintAcross), length(footprintAlong)) / 64;
    float groupResolved = 1 - smoothstep(.2, 1, groupFootprint);
    groups.x = (groups.x - .5) * groupResolved;
    groups.yz *= groupResolved / 64;
    float envelope = 1 + groups.x * .85;
    float2 envelopeGradient = groups.yz * .85;
    float4 swell = float4(0);
    [ForceUnroll]
    for (int i = 0; i < 4; ++i) {
        float2 frequency = frequencies[i];
        float phase = dot(p, frequency) - sqrt(9.81 * length(frequency)) * time + phaseOffsets[i] + groups.x * bendWeights[i];
        float2 phaseGradient = frequency + groups.yz * bendWeights[i];
        float filtered = waterWaveFilter(phaseGradient, footprintAcross, footprintAlong);
        float crest = sin(phase);
        swell.yz += (cos(phase) * phaseGradient * envelope + crest * envelopeGradient) * amplitudes[i] * filtered;
        // Keep the foam coverage tied to the two broadest crests. Filtering
        // the doubled phase separately prevents minified whitecap flicker.
        if (i < 2) {
            swell.x += crest * filtered * .5;
            float crestFiltered = waterWaveFilter(phaseGradient * 2, footprintAcross, footprintAlong);
            swell.w += sin(phase * 2 + float(i)) * crestFiltered * .5;
        }
    }
    return swell;
}
