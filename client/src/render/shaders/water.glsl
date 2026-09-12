// Periodic phases are continuous through the renderer's 512 m origin rebases.
vec3 waterWaves(vec2 p, float time) {
    const vec2 k[4] = vec2[4](vec2(18, 4), vec2(-11, 23), vec2(37, 19), vec2(-51, 57));
    const float amplitude[4] = float[4](.16, .11, .06, .025);
    vec3 wave = vec3(0);
    for (int i = 0; i < 4; ++i) {
        vec2 frequency = k[i] * .0122718463;
        float phase = dot(p, frequency) - sqrt(9.81 * length(frequency)) * time + float(i) * 1.7;
        wave.x += sin(phase) * amplitude[i];
        wave.yz += cos(phase) * amplitude[i] * frequency;
    }
    return wave;
}
