import frame;
import mine_air;

// Reuse the existing water plane and camera height: no extra render targets,
// per-pixel ray marches or depth copies are needed for underwater visibility.
bool submergedCamera() {
    return frame.atmosphere.y < frame.ambient.w - .025 && !inMineAir(float3(0));
}
float3 waterHaze() {
    float depth = max(0, frame.ambient.w - frame.atmosphere.y);
    float daylight = clamp(length(frame.sunColorRain.rgb) * .4, .08, 1);
    return lerp(float3(.025, .23, .255), float3(.009, .065, .12), 1-exp(-depth*.035)) * daylight;
}
float3 underwaterTransmission(float3 color, float distance) {
    float3 transmission = exp(-float3(.085, .033, .022) * max(0, distance));
    return color * transmission + waterHaze() * (1-transmission);
}
float causticLight(float2 p, float time) {
    // Two equal sine waves factor into crossing bands, even after warping.
    // Independently warped waves in four directions make irregular folds.
    // Integer spatial phases keep the light anchored through 512 m rebases.
    float2 q = p * .0122718463;
    float field = sin(dot(q, float2(121, 37)) - time * .67 +
                      2 * sin(dot(q, float2(53, -43)) + time * .19)) +
                  .97 * sin(dot(q, float2(-43, 139)) + time * .43 + 1.7 +
                            2 * sin(dot(q, float2(47, 67)) - time * .15)) +
                  .93 * sin(dot(q, float2(83, -101)) - time * .51 + 3.1 +
                            2 * sin(dot(q, float2(-61, 23)) + time * .13)) +
                  .89 * sin(dot(q, float2(157, 71)) + time * .37 + 2.4 +
                            2 * sin(dot(q, float2(29, 71)) - time * .17));
    // Broaden subpixel folds while reducing their energy, then fade unresolved
    // detail so the narrow highlights cannot alias into a distant grid.
    float width = .24 + fwidth(field);
    float ridge = 1 - smoothstep(.035, width, abs(field));
    float footprint = max(length(ddx(p)), length(ddy(p)));
    return ridge * ridge * (.24 / width) * (1 - smoothstep(.25, .75, footprint));
}
