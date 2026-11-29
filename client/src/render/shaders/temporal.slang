import stage_types;
import frame;

// FSR 2 consumes unjittered current-to-previous motion in texture coordinates.
// Both positions retain clip W until after perspective interpolation. Dividing
// in the vertex shader would produce incorrect motion across large triangles.
float2 temporalMotion(WorldVaryings input) {
    if (frame.temporal.x <= 0 || input.currentClip.w <= 0 || input.previousClip.w <= 0)
        return float2(0);
    return (input.previousClip.xy / input.previousClip.w - input.currentClip.xy / input.currentClip.w) * .5;
}

SurfaceOutput temporalSurface(WorldVaryings input, float4 color, float4 selection) {
    float reactive = 0;
    // Translucency and shader-driven appearance need less historical color.
    // Untracked procedural animation is deliberately reactive as well; rigid
    // and skinned actors use their actual previous transform and pose.
    uint changing = 2u | 16u | 64u | 1024u | 2048u |
                    1048576u | 2097152u | 4194304u | 536870912u | 1073741824u;
    if ((input.flags & changing) != 0u)
        reactive = saturate(color.a);
    // Tree flutter and plant sway have previous-frame positions. Keep their
    // opaque interiors stable while relaxing history at filtered cutout edges.
    else if ((input.flags & (32768u | 131072u)) != 0u)
        reactive = .5 * saturate(1 - color.a);
    if (input.mirror > 0u || input.temporalHistory == 2u || input.previousClip.w <= 0)
        reactive = 1;
    return {color, selection, temporalMotion(input), reactive};
}
