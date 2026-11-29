import shader_math;
import ground_detail;

[[vk::binding(0, 1)]] Sampler2D albedo;
[shader("fragment")]
void main(float4 fragmentPosition : SV_Position,
          [[vk::location(0)]] float detailCoverage : TEXCOORD0,
          [[vk::location(2)]] float2 texCoord : TEXCOORD2,
          [[vk::location(3)]] float4 tint : TEXCOORD3) {
    if (detailCoverage <= groundDetailNoise(fragmentPosition.xy)) discard;
    if (albedo.Sample(texCoord).a * tint.a < .35)
        discard;
}
