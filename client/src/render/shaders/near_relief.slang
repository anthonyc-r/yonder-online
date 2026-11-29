import shader_math;
import frame;
import terrain_pages;
import terrain_relief;
// Nearby terrain uses the same height pages as movement/picking. Only the
// rendered surface is displaced; shared rock edges move together.
// Folded, domain-warped triangle noise inspired by the terrain() field in
// https://www.shadertoy.com/view/fldSRB (reference supplied by the user).
// Integer octave transforms preserve the field across 512 m origin rebases.
// Three geometric octaves resolve broad facets and chips at our mesh spacing;
// the existing triplanar material supplies the smaller surface grain.
float3 nearRockFold(float3 p) { return abs(frac(p) - .5); }
float4 nearRockField(float3 p, bool derivatives) {
    const float3x3 octave = fromColumns(float3(1, 1, -1), float3(-1, 1, 1), float3(1, -1, 1));
    float shape = 0, amplitude = .36;
    float3 gradient = float3(0);
    // Slowly warp the domain so the folded octaves do not repeat every 8 m.
    // This shifts the facets, without adding a smooth height/wave component.
    float3 warp = reliefNoise(float2(p.x + p.y, p.z - p.y) * .125);
    const float3 warpDirection = float3(1.7, .8, 1.1);
    float3 warpGradient = float3(warp.y, warp.y - warp.z, warp.z) * .125;
    float3x3 transform = identity3() + outerProduct(warpDirection, warpGradient);
    p += warpDirection * warp.x;
    for (int i = 0; i < 3; ++i) {
        float3 inner = p.yzx * .375;
        float3 outer = p * .5 + nearRockFold(inner);
        shape += dot(nearRockFold(outer) - .25, float3(amplitude));
        if (derivatives) {
            float3 a = sign(frac(outer) - .5), b = sign(frac(inner) - .5);
            float3 localGradient = a * .5 + (a * b).zxy * .375;
            gradient += mul(transpose(transform), localGradient) * amplitude;
            transform = mul(octave, transform);
        }
        amplitude *= -.55;
        p = mul(octave, p) + float3(17, 31, 11);
    }
    return float4(shape, gradient);
}

// Value and derivative of the bounded fades used below.
float2 nearRockFade(float lo, float hi, float x) {
    float t = clamp((x - lo) / (hi - lo), 0, 1);
    return float2(t * t * (3 - 2 * t), 6 * t * (1 - t) / (hi - lo));
}
float3 nearTerrainPoint(uint page, int2 tile, float2 uv, float2 origin, bool derivatives, out float3 surfaceNormal) {
    uint corner = page + uint(tile.y) * 33u + uint(tile.x);
    float4 h = float4(asfloat(terrain[corner]), asfloat(terrain[corner + 1u]), asfloat(terrain[corner + 33u]),
                      asfloat(terrain[corner + 34u]));
    float height = lerp(lerp(h.x, h.y, uv.x), lerp(h.z, h.w, uv.x), uv.y);
    float hu = lerp(h.y - h.x, h.w - h.z, uv.y), hv = lerp(h.z - h.x, h.w - h.y, uv.x);
    float3 unnormalized = float3(-hu * .25, 1, hv * .25);
    float normalLength = length(unnormalized);
    float3 normal = unnormalized / normalLength;
    float2 world = origin + uv * float2(4, -4);
    float3 p = float3(world.x, height, world.y);
    float4 a = terrainCornerFrame(page, tile), b = terrainCornerFrame(page, tile + int2(1, 0));
    float4 c = terrainCornerFrame(page, tile + int2(0, 1)), d = terrainCornerFrame(page, tile + int2(1));
    float4 cornerFrame = lerp(lerp(a, b, uv.x), lerp(c, d, uv.x), uv.y);
    float sharedLength = length(cornerFrame.xyz);
    // Zero metadata is supported for synthetic pages used by ground-only tests.
    float3 direction = sharedLength > .001 ? cornerFrame.xyz / sharedLength : normal;
    float3 ground = terrainReliefAt(page, tile, uv, world, height, direction);
    p.y += ground.x;
    surfaceNormal = normalize(direction + float3(-ground.y, 0, -ground.z));
    float distance = length(world - frame.cameraOffset.xz);
    if (frame.cameraOffset.w == 0 || distance >= 64 || (reliefMask(page, tile) & 1536u) != 0u)
        return p;
    uint surface = reliefMask(page, tile) & 255u;
    bool rockMaterial = surface == 4u || surface == 12u || surface == 13u;
    float exposure = rockMaterial ? 1 : 1 - smoothstep(.35, .68, normal.y);
    if (exposure <= 0 && cornerFrame.w <= 0)
        return p;
    // Interior rock edges have full shared coverage, with no tile collar.
    // Only the boundary of a rock region eases back to non-rock/settled ground.
    // The interior term still gives isolated rock tiles their full relief.
    float2 edge = smoothstep(float2(0), float2(.15), uv) * smoothstep(float2(0), float2(.15), 1 - uv);
    float collar = edge.x * edge.y;
    float coverage = cornerFrame.w + (1 - cornerFrame.w) * exposure * collar;
    float weight = coverage * (1 - smoothstep(32, 64, distance)) * smoothstep(.08, .4, height - frame.ambient.w);
    // Sample the full 3D surface; vertical and diagonal faces receive the same
    // intersecting facets without a preferred set of horizontal layers.
    float4 field = nearRockField(float3(world.x, height, world.y), derivatives);
    p += direction * field.x * weight;
    if (derivatives) {
        // Differentiate once instead of evaluating the entire surface at five
        // positions per generated vertex. Shadow/depth passes skip this block.
        float3 du = float3(4, hu, 0), dv = float3(0, hv, -4);
        float mixed = (h.x - h.y - h.z + h.w) * .25;
        float3 nu = float3(0, 0, mixed), nv = float3(-mixed, 0, 0);
        nu = (nu - normal * dot(normal, nu)) / normalLength;
        nv = (nv - normal * dot(normal, nv)) / normalLength;
        float2 u0 = nearRockFade(0, .15, uv.x), u1 = nearRockFade(0, .15, 1 - uv.x);
        float2 v0 = nearRockFade(0, .15, uv.y), v1 = nearRockFade(0, .15, 1 - uv.y);
        float2 shore = nearRockFade(.08, .4, height - frame.ambient.w);
        float2 range = nearRockFade(32, 64, distance);
        float2 slope = rockMaterial ? float2(0) : nearRockFade(.35, .68, normal.y);
        float fade = 1 - range.x;
        float4 sharedU = lerp(b - a, d - c, uv.y), sharedV = lerp(c - a, d - b, uv.x);
        float3 directionU =
            sharedLength > .001 ? (sharedU.xyz - direction * dot(direction, sharedU.xyz)) / sharedLength : nu;
        float3 directionV =
            sharedLength > .001 ? (sharedV.xyz - direction * dot(direction, sharedV.xyz)) / sharedLength : nv;
        float2 collarGradient = float2((u0.y * u1.x - u0.x * u1.y) * edge.y, (v0.y * v1.x - v0.x * v1.y) * edge.x);
        float2 radialGradient = (world - frame.cameraOffset.xz) * float2(4, -4) / max(.001, distance);
        float2 coverageGradient =
            float2(sharedU.w, sharedV.w) * (1 - exposure * collar) +
            (1 - cornerFrame.w) * (exposure * collarGradient - slope.y * float2(nu.y, nv.y) * collar);
        float2 weightGradient = coverageGradient * fade * shore.x +
                                coverage * (-range.y * radialGradient * shore.x + fade * shore.y * float2(hu, hv));
        float2 shapeGradient = float2(dot(field.yzw, du), dot(field.yzw, dv)) * weight + field.x * weightGradient;
        du += directionU * field.x * weight + direction * shapeGradient.x + float3(0, ground.y * 4, 0);
        dv += directionV * field.x * weight + direction * shapeGradient.y + float3(0, -ground.z * 4, 0);
        // Rotate the relief normal into the shared shading frame. This keeps
        // the rock's facets while removing the underlying tile-slope crease.
        float3 detailedNormal = normalize(cross(du, dv));
        float3 axis = cross(normal, direction);
        surfaceNormal = normalize(detailedNormal + cross(axis, detailedNormal) +
            cross(axis, cross(axis, detailedNormal)) / max(.0001, 1 + dot(normal, direction)));
    }
    return p;
}
