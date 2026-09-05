// Compare against the focused directional shadow map.
// Requires SAMPLER2D(shadowMap, ...) and uniform shadowStrength.
// sampler2D (not sampler2DShadow) so albedo and the depth map can share a
// program: GL validates samplers at link time while every unit is still 0.
float sampleFocusedShadow(vec4 shadowPos)
{
    float strength = saturate(shadowStrength);
    float valid = step(1e-5, abs(shadowPos.w));
    vec4 sp = shadowPos / max(shadowPos.w, 1e-5);
#if !defined(OGRE_REVERSED_Z) && !defined(OGRE_HLSL) && !defined(VULKAN)
    sp.z = sp.z * 0.5 + 0.5;
#endif
    float inMap = valid * step(0.0, sp.x) * step(sp.x, 1.0) * step(0.0, sp.y) * step(sp.y, 1.0) *
                  step(0.0, sp.z) * step(sp.z, 1.0);
    float edge = min(min(sp.x, 1.0 - sp.x), min(sp.y, 1.0 - sp.y));
    float fade = smoothstep(0.0, 0.08, edge);
    float depth = clamp(sp.z, 0.0, 1.0);
#if defined(OGRE_REVERSED_Z)
    depth = saturate(depth + 0.0015);
    float s = step(texture2D(shadowMap, sp.xy).r, depth);
#else
    depth = saturate(depth - 0.0015);
    float s = step(depth, texture2D(shadowMap, sp.xy).r);
#endif
    return mix(1.0, s, inMap * fade * strength);
}
