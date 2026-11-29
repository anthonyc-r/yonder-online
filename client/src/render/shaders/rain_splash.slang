import stage_types;
import frame;
import scene_types;
import temporal;

// Match the RainSplash branch in surface.slang without refactoring that large
// shader: unrelated particle paths are sensitive to Radeon/Metal codegen changes.
SurfaceOutput rainSplash(float2 texCoord, float4 tint, float3 worldPosition,
                         float localHeight, uint terrainMaterial, uint flags) {
    float4 outColor;
    float4 outSelection = float4((flags & 4u) != 0u ? 1 : 0, 0, 0, 1);
    float rain = frame.sunColorRain.w, life = localHeight;
    float seed = tint.a;
    if (seed > rain * rain || length(worldPosition.xz) > 10)
        discard;
    float2 p = texCoord * 2 - 1;
    float r = length(p);
    float ring = 1 - smoothstep(.05, .20, abs(r - .65));
    float crown = pow(max(0, cos(atan2(p.y, p.x) * 7 + seed * 20)), 8) *
                  (1 - smoothstep(.05, .20, abs(r - .9))) * (1 - life);
    float alpha = max(ring, crown) * (1 - life) * .28 * rain;
    // Loose stone drains between fragments. Keep impacts subtle on dry
    // land; submerged scree still uses the normal water-splash treatment.
    if ((terrainMaterial == 10u || terrainMaterial == 16u) &&
        worldPosition.y + frame.atmosphere.y > frame.ambient.w + .08)
        alpha *= .3;
    alpha *= 1 - smoothstep(6, 10, length(worldPosition.xz));
    if (alpha < .006)
        discard;
    float3 light = frame.skyFog.rgb + frame.ambient.rgb * .5;
    outColor = float4(light, alpha);
    outSelection.a = alpha;
    return {outColor, outSelection, float2(0), alpha};
}

[shader("fragment")]
SurfaceOutput main(WorldVaryings input) {
    if (push.unused0 >= 10u &&
        dot(frame.mirrorPlane[push.unused0 - 10u], float4(input.worldPosition, 1)) < .005)
        discard;
    SurfaceOutput result = rainSplash(input.texCoord, input.tint, input.worldPosition,
                                     input.localHeight, input.terrainMaterial, input.flags);
    return temporalSurface(input, result.outColor, result.outSelection);
}
