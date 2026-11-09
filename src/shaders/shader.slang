struct ProjectionMatrices
{
    float4x4 model;
    float4x4 view;
    float4x4 proj;
};
ConstantBuffer<ProjectionMatrices> mvp;

ConstantBuffer<float> time;

struct VertexInput
{
    float3 pos;
    float3 color;
    float2 tex_coord;
};

struct InstanceInput
{
    float3 pos;
    float3 axis;
    float angle;
    float scale;
};

struct VertexOutput
{
    float4 pos : SV_Position;
    float3 color;
    float2 tex_coord;
};

[shader("vertex")]
VertexOutput vertMain(VertexInput input, InstanceInput instance)
{
    VertexOutput output;
    float angle = instance.angle * time;

    float s = sin(angle);
    float c = cos(angle);

    float x = instance.axis.x;
    float y = instance.axis.y;
    float z = instance.axis.z;

    float4x4 rotation = { c + x * x * (1 - c),
                          x * y * (1 - c) + z * s,
                          x * z * (1 - c) - y * s,
                          0,

                          y * x * (1 - c) - z * s,
                          c + y * y * (1 - c),
                          y * z * (1 - c) + x * s,
                          0,

                          z * x * (1 - c) + y * s,
                          z * y * (1 - c) - x * s,
                          c + z * z * (1 - c),
                          0,

                          0,
                          0,
                          0,
                          1 };

    float4x4 scale = { instance.scale,
                       0,
                       0,
                       0,

                       0,
                       instance.scale,
                       0,
                       0,

                       0,
                       0,
                       instance.scale,
                       0,

                       0,
                       0,
                       0,
                       1 };

    float4 local_pos = mul(rotation, mul(scale, float4(input.pos, 1)));

    float4 pos = float4(local_pos.xyz + instance.pos, 1);

    output.pos = mul(mvp.proj, mul(mvp.view, mul(mvp.model, pos)));
    output.color = input.color;
    output.tex_coord = input.tex_coord;
    return output;
}

Sampler2D texture;

[shader("fragment")]
float4 fragMain(VertexOutput input) : SV_Target
{
    return texture.Sample(input.tex_coord);
}

[shader("compute")]
[numthreads(256, 1, 1)]
void compMain(uint3 threadId: SV_DispatchThreadID)
{
}
