const vk = @import("vulkan");

pub const Vertex = struct {
    pos: float2,
    color: float3,

    const float2 = struct { f32, f32 };
    const float3 = struct { f32, f32, f32 };

    pub const binding_description = vk.VertexInputBindingDescription{
        .binding = 0,
        .stride = @sizeOf(@This()),
        .input_rate = .vertex,
    };

    pub const attribute_description = [_]vk.VertexInputAttributeDescription{
        .{
            .binding = 0,
            .location = 0,
            .format = .r32g32b32_sfloat,
            .offset = @offsetOf(@This(), "pos"),
        },
        .{
            .binding = 0,
            .location = 1,
            .format = .r32g32b32_sfloat,
            .offset = @offsetOf(@This(), "color"),
        },
    };
};

pub const Index = u16;
