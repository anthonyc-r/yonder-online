import shader_math;

[[vk::binding(0, 1)]] Sampler2D albedo;
[shader("fragment")]
void main([[vk::location(2)]] float2 texCoord : TEXCOORD2,
          [[vk::location(3)]] float4 tint : TEXCOORD3) {
    if (albedo.Sample(texCoord).a * tint.a < .35)
        discard;
}
