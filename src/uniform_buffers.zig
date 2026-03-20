const vk = @import("vulkan");
const zmath = @import("zmath");
const glm = @import("glm").as(f32);

pub const UniformBufferObject = extern struct {
    pub const layout_binding = vk.DescriptorSetLayoutBinding{
        .binding = 0,
        .descriptor_type = .uniform_buffer,
        .descriptor_count = 1,
        .stage_flags = .{ .vertex_bit = true },
    };

    model: glm.Mat4,
    view: glm.Mat4,
    proj: glm.Mat4,
};
