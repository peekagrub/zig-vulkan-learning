const std = @import("std");

const log = std.log.scoped(.mesh);

const glm = @import("glm").as(f32, .Vulkan);
const vk = @import("vulkan");

const util = @import("util.zig");

const float = f32;
const float2 = struct { f32, f32 };
const float3 = struct { f32, f32, f32 };

pub const Vertex = struct {
    pos: float3,
    color: float3,
    tex_coord: float2,

    pub const binding_description = vk.VertexInputBindingDescription{
        .binding = 0,
        .stride = @sizeOf(@This()),
        .input_rate = .vertex,
    };

    pub const attribute_description = util.generateAttribueDescription(
        @This(),
        binding_description.binding,
        0,
    );

    const last_location = attribute_description[attribute_description.len - 1].location;
};

pub const Instance = struct {
    pos: float3,
    axis: glm.Vec3,
    angle: float,
    scale: float,

    pub const binding_description = vk.VertexInputBindingDescription{
        .binding = 1,
        .stride = @sizeOf(@This()),
        .input_rate = .instance,
    };

    pub const attribute_description = util.generateAttribueDescription(
        @This(),
        binding_description.binding,
        Vertex.last_location + 1,
    );

    const last_location = attribute_description[attribute_description.len - 1].location;
};

pub const Index = u32;
