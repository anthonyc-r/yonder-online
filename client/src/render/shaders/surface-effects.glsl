// Bounded, camera-relative local surface memory. Analytic gradients preserve the
// existing terrain topology and physics while lighting the shallow impression.
vec4 surfaceDisturbance(vec2 position) {
    vec4 result = vec4(0);
    if (dot(position, position) > 100 || frame.surfaceWeather.y == 0 || frame.surfaceWeather.z < .5) return result;
    for (int i = 0; i < int(frame.surfaceWeather.z); ++i) {
        vec4 mark = frame.surfaceMarkPosition[i];
        vec2 delta = position - mark.xy;
        if (mark.z <= 0 || dot(delta, delta) > .075) continue;
        vec2 forward = frame.surfaceMarkDirection[i].xy, side = vec2(-forward.y, forward.x);
        vec2 p = vec2(dot(delta, side) / .08, dot(delta, forward) / .17);
        float e = dot(p, p);
        if (e > 1.6) continue;
        float u = clamp((e - .55) / .45, 0, 1);
        float inside = 1 - u * u * (3 - 2 * u);
        float rim = exp(-45 * (e - 1.1) * (e - 1.1));
        float slope = 6 * u * (1 - u) / .45 - .18 * 90 * (e - 1.1) * rim;
        vec2 gradient = 2 * (p.x / .08 * side + p.y / .17 * forward);
        result.x += inside * mark.z;
        result.yz += gradient * slope * mark.z;
        result.w += inside * (.65 + .35 * pow(.5 + .5 * cos(p.y * 23), 4)) * mark.z;
    }
    result.xw = min(result.xw, vec2(1));
    return result;
}
