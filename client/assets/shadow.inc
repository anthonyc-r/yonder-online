// Compare against the focused directional shadow map with 3x3 PCF.
// Requires SAMPLER2D(shadowMap, ...) and uniform shadowStrength.
// sampler2D (not sampler2DShadow) so albedo and the depth map can share a
// program: GL validates samplers at link time while every unit is still 0.
// Express the receiver offset in metres in WorldView, then normalise by the
// finite shadow-camera depth range. It must not depend on the player's near clip.
OGRE_UNIFORMS(
    uniform float shadowDepthBias;
)

float sampleShadowAt(vec3 uvz)
{
    float depth = clamp(uvz.z, 0.0, 1.0);
#if defined(OGRE_REVERSED_Z)
    depth = saturate(depth + shadowDepthBias);
    return step(texture2D(shadowMap, uvz.xy).r, depth);
#else
    depth = saturate(depth - shadowDepthBias);
    return step(depth, texture2D(shadowMap, uvz.xy).r);
#endif
}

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

    // Distant tree cards and terrain lie outside the focused map. They are
    // fully lit regardless of its contents, so avoid nine dependent samples.
    if (inMap * fade * strength <= 0.0)
        return 1.0;

    vec2 texel = vec2(1.0 / 2048.0, 1.0 / 2048.0);

    float s = 0.0;
    for (int y = -1; y <= 1; ++y)
    {
        for (int x = -1; x <= 1; ++x)
        {
            vec3 uvz = vec3(sp.xy + vec2(float(x), float(y)) * texel, sp.z);
            s += sampleShadowAt(uvz);
        }
    }
    s *= 1.0 / 9.0;
    return mix(1.0, s, inMap * fade * strength);
}
