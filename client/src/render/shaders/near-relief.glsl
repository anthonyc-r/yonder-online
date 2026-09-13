// Nearby terrain uses the same height pages as movement/picking. Only the
// rendered surface is displaced; shared rock edges move together.
// Folded, domain-warped triangle noise inspired by the terrain() field in
// https://www.shadertoy.com/view/fldSRB (reference supplied by the user).
// Integer octave transforms preserve the field across 512 m origin rebases.
// Three geometric octaves resolve broad facets and chips at our mesh spacing;
// the existing triplanar material supplies the smaller surface grain.
vec3 nearRockFold(vec3 p) { return abs(fract(p) - .5); }
vec4 nearRockField(vec3 p, bool derivatives) {
    const mat3 octave = mat3(vec3(1,1,-1), vec3(-1,1,1), vec3(1,-1,1));
    float shape = 0, amplitude = .36;
    vec3 gradient = vec3(0);
    // Slowly warp the domain so the folded octaves do not repeat every 8 m.
    // This shifts the facets, without adding a smooth height/wave component.
    vec3 warp = reliefNoise(vec2(p.x+p.y,p.z-p.y) * .125);
    const vec3 warpDirection = vec3(1.7,.8,1.1);
    vec3 warpGradient = vec3(warp.y,warp.y-warp.z,warp.z) * .125;
    mat3 transform = mat3(1) + outerProduct(warpDirection,warpGradient);
    p += warpDirection * warp.x;
    for (int i = 0; i < 3; ++i) {
        vec3 inner = p.yzx * .375;
        vec3 outer = p * .5 + nearRockFold(inner);
        shape += dot(nearRockFold(outer) - .25, vec3(amplitude));
        if (derivatives) {
            vec3 a = sign(fract(outer) - .5), b = sign(fract(inner) - .5);
            vec3 localGradient = a * .5 + (a * b).zxy * .375;
            gradient += transpose(transform) * localGradient * amplitude;
            transform = octave * transform;
        }
        amplitude *= -.55;
        p = octave * p + vec3(17,31,11);
    }
    return vec4(shape, gradient);
}

// Value and derivative of the bounded fades used below.
vec2 nearRockFade(float lo, float hi, float x) {
    float t = clamp((x - lo) / (hi - lo), 0, 1);
    return vec2(t * t * (3 - 2 * t), 6 * t * (1 - t) / (hi - lo));
}
vec4 nearRockCorner(uint page, ivec2 corner) {
    uint offset = page + 2245u + uint(corner.y * 33 + corner.x) * 4u;
    return uintBitsToFloat(uvec4(terrain[offset],terrain[offset+1u],terrain[offset+2u],terrain[offset+3u]));
}
vec3 nearTerrainPoint(uint page, ivec2 tile, vec2 uv, vec2 origin, bool derivatives, out vec3 surfaceNormal) {
    uint corner = page + uint(tile.y) * 33u + uint(tile.x);
    vec4 h = vec4(uintBitsToFloat(terrain[corner]), uintBitsToFloat(terrain[corner+1u]),
                  uintBitsToFloat(terrain[corner+33u]), uintBitsToFloat(terrain[corner+34u]));
    float height = mix(mix(h.x, h.y, uv.x), mix(h.z, h.w, uv.x), uv.y);
    float hu = mix(h.y-h.x, h.w-h.z, uv.y), hv = mix(h.z-h.x, h.w-h.y, uv.x);
    vec3 unnormalized = vec3(-hu * .25, 1, hv * .25);
    float normalLength = length(unnormalized);
    vec3 normal = unnormalized / normalLength;
    vec2 world = origin + uv * vec2(4, -4);
    vec3 p = vec3(world.x, height, world.y);
    vec4 a = nearRockCorner(page,tile), b = nearRockCorner(page,tile+ivec2(1,0));
    vec4 c = nearRockCorner(page,tile+ivec2(0,1)), d = nearRockCorner(page,tile+ivec2(1));
    vec4 cornerFrame = mix(mix(a,b,uv.x),mix(c,d,uv.x),uv.y);
    float sharedLength = length(cornerFrame.xyz);
    // Zero metadata is supported for synthetic pages used by ground-only tests.
    vec3 direction = sharedLength > .001 ? cornerFrame.xyz/sharedLength : normal;
    vec3 ground = terrainReliefAt(page, tile, uv, world, height, direction);
    p.y += ground.x;
    surfaceNormal = normalize(normal + vec3(-ground.y, 0, -ground.z));
    float distance = length(world - frame.cameraOffset.xz);
    if (frame.cameraOffset.w == 0 || distance >= 64 || (reliefMask(page, tile) & 1536u) != 0u) return p;
    bool rockMaterial = (reliefMask(page, tile) & 255u) == 4u;
    float exposure = rockMaterial ? 1 : 1 - smoothstep(.35, .68, normal.y);
    if (exposure <= 0 && cornerFrame.w <= 0) return p;
    // Interior rock edges have full shared coverage, with no tile collar.
    // Only the boundary of a rock region eases back to non-rock/settled ground.
    // The interior term still gives isolated rock tiles their full relief.
    vec2 edge = smoothstep(vec2(0), vec2(.15), uv) * smoothstep(vec2(0), vec2(.15), 1 - uv);
    float collar = edge.x * edge.y;
    float coverage = cornerFrame.w + (1 - cornerFrame.w) * exposure * collar;
    float weight = coverage * (1 - smoothstep(32, 64, distance)) *
                   smoothstep(.08, .4, height - frame.ambient.w);
    // Sample the full 3D surface; vertical and diagonal faces receive the same
    // intersecting facets without a preferred set of horizontal layers.
    vec4 field = nearRockField(vec3(world.x, height, world.y), derivatives);
    p += direction * field.x * weight;
    if (derivatives) {
        // Differentiate once instead of evaluating the entire surface at five
        // positions per generated vertex. Shadow/depth passes skip this block.
        vec3 du = vec3(4, hu, 0), dv = vec3(0, hv, -4);
        float mixed = (h.x - h.y - h.z + h.w) * .25;
        vec3 nu = vec3(0,0,mixed), nv = vec3(-mixed,0,0);
        nu = (nu - normal * dot(normal, nu)) / normalLength;
        nv = (nv - normal * dot(normal, nv)) / normalLength;
        vec2 u0 = nearRockFade(0,.15,uv.x), u1 = nearRockFade(0,.15,1-uv.x);
        vec2 v0 = nearRockFade(0,.15,uv.y), v1 = nearRockFade(0,.15,1-uv.y);
        vec2 shore = nearRockFade(.08,.4,height-frame.ambient.w);
        vec2 range = nearRockFade(32,64,distance);
        vec2 slope = rockMaterial ? vec2(0) : nearRockFade(.35,.68,normal.y);
        float fade = 1 - range.x;
        vec4 sharedU = mix(b-a,d-c,uv.y), sharedV = mix(c-a,d-b,uv.x);
        vec3 directionU = sharedLength > .001 ?
            (sharedU.xyz-direction*dot(direction,sharedU.xyz))/sharedLength : nu;
        vec3 directionV = sharedLength > .001 ?
            (sharedV.xyz-direction*dot(direction,sharedV.xyz))/sharedLength : nv;
        vec2 collarGradient = vec2((u0.y*u1.x-u0.x*u1.y)*edge.y,
                                   (v0.y*v1.x-v0.x*v1.y)*edge.x);
        vec2 radialGradient = (world-frame.cameraOffset.xz) * vec2(4,-4) / max(.001,distance);
        vec2 coverageGradient = vec2(sharedU.w,sharedV.w) * (1-exposure*collar) +
            (1-cornerFrame.w) * (exposure*collarGradient - slope.y*vec2(nu.y,nv.y)*collar);
        vec2 weightGradient = coverageGradient * fade * shore.x + coverage *
            (-range.y * radialGradient * shore.x + fade * shore.y * vec2(hu,hv));
        vec2 shapeGradient = vec2(dot(field.yzw,du),dot(field.yzw,dv)) * weight + field.x * weightGradient;
        du += directionU * field.x * weight + direction * shapeGradient.x + vec3(0,ground.y*4,0);
        dv += directionV * field.x * weight + direction * shapeGradient.y + vec3(0,-ground.z*4,0);
        surfaceNormal = normalize(cross(du,dv));
    }
    return p;
}
