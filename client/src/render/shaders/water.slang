import shader_math;
// Periodic phases are continuous through the renderer's 512 m origin rebases.
float3 waterWaves(float2 p, float time) {
    const float2 k[4] = {float2(18, 4), float2(-11, 23), float2(37, 19), float2(-51, 57)};
    const float amplitude[4] = {.16, .11, .06, .025};
    float3 wave = float3(0);
    for (int i = 0; i < 4; ++i) {
        float2 frequency = k[i] * .0122718463;
        float phase = dot(p, frequency) - sqrt(9.81 * length(frequency)) * time + float(i) * 1.7;
        wave.x += sin(phase) * amplitude[i];
        wave.yz += cos(phase) * amplitude[i] * frequency;
    }
    return wave;
}
