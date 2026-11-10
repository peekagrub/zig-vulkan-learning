struct VSInput
{
    float2 position;
    float4 color;
};

struct VSOutput
{
    float4 pos : SV_Position;
    float point_size : SV_PointSize;
    float3 frag_color : COLOR0;
};

struct PSInput
{
    float4 pos : SV_POSITION;
    float3 frag_color : COLOR0;
    float2 point_coord : SV_PointCoord;
};

[shader("vertex")]
VSOutput vertMain(VSInput input)
{
    VSOutput output;
    output.point_size = 14.0;
    output.pos = float4(input.position, 1.0, 1.0);
    output.frag_color = input.color.rgb;
    return output;
}

[shader("fragment")]
float4 fragMain(PSInput input) : SV_TARGET
{
    float2 coord = input.point_coord - float2(0.5);
    return float4(input.frag_color, 0.5 - length(coord));
}

struct Particle
{
    float2 position;
    float2 velocity;
    float4 color;
};

struct UniformBuffer
{
    float delta_time;
};
ConstantBuffer<UniformBuffer> ubo;

struct ParticleSSBO
{
    Particle particles;
};
StructuredBuffer<ParticleSSBO> particles_in;
RWStructuredBuffer<ParticleSSBO> particles_out;

[shader("compute")]
[numthreads(256, 1, 1)]
void compMain(uint3 threadId: SV_DispatchThreadID)
{
    uint index = threadId.x;

    particles_out[index].particles.position =
        particles_in[index].particles.position + particles_in[index].particles.velocity.xy * ubo.delta_time;
    particles_out[index].particles.velocity = particles_in[index].particles.velocity;

    // Flip movement at window border
    if ((particles_out[index].particles.position.x <= -1.0) || (particles_out[index].particles.position.x >= 1.0))
    {
        particles_out[index].particles.velocity.x = -particles_out[index].particles.velocity.x;
    }
    if ((particles_out[index].particles.position.y <= -1.0) || (particles_out[index].particles.position.y >= 1.0))
    {
        particles_out[index].particles.velocity.y = -particles_out[index].particles.velocity.y;
    }
}
