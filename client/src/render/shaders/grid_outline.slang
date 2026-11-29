import stage_types;
import frame;
import scene_types;
import temporal;

SurfaceOutput gridOutline(float2 uv) {
    // Only the parametric boundary is outlined, never interior occluders.
    float2 pixelsToSide = min(uv, float2(1) - uv) / max(fwidth(uv), float2(1e-6));
    float coverage = 1 - smoothstep(1, 2, min(pixelsToSide.x, pixelsToSide.y));
    if (coverage <= 0) discard;
    return {float4(.015, .8, .55, coverage), float4(0), float2(0), coverage};
}

[shader("fragment")]
SurfaceOutput main(WorldVaryings input) {
    if (push.unused0 >= 10u &&
        dot(frame.mirrorPlane[push.unused0 - 10u], float4(input.worldPosition, 1)) < .005)
        discard;
    SurfaceOutput result = gridOutline(input.texCoord);
    return temporalSurface(input, result.outColor, result.outSelection);
}
