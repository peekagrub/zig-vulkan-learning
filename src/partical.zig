const vk = @import("vulkan");
const glm = @import("glm").as(f32, .Vulkan);

const util = @import("util.zig");

pub const Particle = struct {
    position: glm.Vec2,
    color: glm.Vec4,
    velocity: glm.Vec2,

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
