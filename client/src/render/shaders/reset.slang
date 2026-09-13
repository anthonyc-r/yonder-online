import shader_math;
import scene_types;

[[vk::binding(4, 0)]] RWStructuredBuffer<Command> commands;

[shader("compute")]
[numthreads(64, 1, 1)]
void main(uint3 dispatchID : SV_DispatchThreadID) {
    uint i = dispatchID.x;
    if (i < push.count)
        commands[i].instanceCount = 0;
}
