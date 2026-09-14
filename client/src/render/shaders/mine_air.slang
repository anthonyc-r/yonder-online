import frame;

// Camera-relative cells keep dust inside excavated space, including sloping
// passages, including their recessed rock faces. The view through a portal stays outdoors.
bool inMineAir(float3 p) {
    for (int cell = 0; cell < int(frame.mineCounts.x); ++cell) {
        float3 q = p - frame.mineAirPosition[cell].xyz;
        float floor = dot(q.xz, frame.mineAirSlope[cell].xy);
        if (all(abs(q.xz) <= float2(2.26)) && q.y >= floor - .01 && q.y <= floor + 3.26)
            return true;
    }
    return false;
}
float mineDaylight(float3 p) {
    float daylight = 0;
    for (int portal = 0; portal < int(frame.mineCounts.y); ++portal) {
        float d = length(p - frame.minePortals[portal].xyz);
        daylight = max(daylight, 1 - smoothstep(1, frame.minePortals[portal].w, d));
    }
    // Bounced skylight dies completely within six metres of an open-air cell.
    return daylight * daylight;
}

// The ocean is a continuous grid, normally hidden by the terrain depth. Dry
// mine cuts remove that terrain, so punch out their footprints explicitly.
bool mineWaterHole(float2 p) {
    for (int portal = 0; portal < int(frame.mineCounts.y); ++portal)
        if (all(abs(p - frame.minePortals[portal].xz) <= float2(2.001))) return true;
    return false;
}
