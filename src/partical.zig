const vk = @import("vulkan");
const glm = @import("glm").as(f32, .Vulkan);

const util = @import("util.zig");

pub const Particle = struct {
    position: glm.Vec2,
    velocity: glm.Vec2,
    color: glm.Vec4,

    pub const binding_description = vk.VertexInputBindingDescription{
        .binding = 0,
        .stride = @sizeOf(@This()),
        .input_rate = .vertex,
    };

    pub const attribute_description = [_]vk.VertexInputAttributeDescription{
        vk.VertexInputAttributeDescription{
            .location = 0,
            .binding = 0,
            .format = .r32g32_sfloat,
            .offset = @offsetOf(@This(), "position"),
        },
        vk.VertexInputAttributeDescription{
            .location = 1,
            .binding = 0,
            .format = .r32g32b32a32_sfloat,
            .offset = @offsetOf(@This(), "color"),
        },
    };

    const last_location = attribute_description[attribute_description.len - 1].location;
};
