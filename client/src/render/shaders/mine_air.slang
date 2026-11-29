import frame;

// Camera-relative cells keep dust inside excavated space, including sloping
// passages, including their recessed rock faces. The view through a portal stays outdoors.
bool inMineAir(float3 p) {
    bool inside = false;
    // Diving calls this from divergent fragment paths as well as compute.
    // Expand the fixed-capacity scan in Slang itself: [unroll] only emits a
    // driver hint and leaves a loop that can time out on AMD/MoltenVK.
    [ForceUnroll]
    for (int cell = 0; cell < 32; ++cell) {
        if (cell < int(frame.mineCounts.x)) {
            float3 q = p - frame.mineAirPosition[cell].xyz;
            float floor = dot(q.xz, frame.mineAirSlope[cell].xy);
            inside = inside || (all(abs(q.xz) <= float2(2.26)) && q.y >= floor - .01 && q.y <= floor + 3.26);
        }
    }
    return inside;
}

// Weather still lies between an outdoor camera and a dark tunnel wall. Stop
// distance fog at the first covered cell; underground dust is integrated by
// the atmosphere pass. A camera already inside that cell has no outdoor path.
float mineOutdoorDistance(float3 p) {
    float distance = length(p);
    float3 ray = p / max(distance, .00001);
    float outdoor = distance;
    for (int cell = 0; cell < int(frame.mineCounts.x); ++cell) {
        float3 origin = -frame.mineAirPosition[cell].xyz;
        float3 direction = ray;
        // Shear the ray into the sloping cell's floor-relative coordinates.
        origin.y -= dot(origin.xz, frame.mineAirSlope[cell].xy);
        direction.y -= dot(direction.xz, frame.mineAirSlope[cell].xy);
        float near = 0, far = distance;
        for (int axis = 0; axis < 3; ++axis) {
            float low = axis == 1 ? -.01 : -2.26;
            float high = axis == 1 ? 3.26 : 2.26;
            if (abs(direction[axis]) < .00001) {
                if (origin[axis] < low || origin[axis] > high) far = -1;
            } else {
                float a = (low - origin[axis]) / direction[axis];
                float b = (high - origin[axis]) / direction[axis];
                near = max(near, min(a, b));
                far = min(far, max(a, b));
            }
        }
        if (far >= near) {
            if (near == 0) return 0;
            outdoor = min(outdoor, near);
        }
    }
    return outdoor;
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
