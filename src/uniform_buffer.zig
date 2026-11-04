const std = @import("std");

const vk = @import("vulkan");
const glm = @import("glm").as(f32, .Vulkan);

const Buffer = @import("buffer.zig").Buffer;

pub const ProjectionMatrices = extern struct {
    model: glm.Mat4 align(16) = .identity,
    view: glm.Mat4 align(16) = .identity,
    proj: glm.Mat4 align(16) = .identity,

    pub fn update(self: *ProjectionMatrices, swapchain_extent: vk.Extent2D) void {
        const width: f32, const height: f32 = blk: {
            break :blk .{
                @floatFromInt(swapchain_extent.width),
                @floatFromInt(swapchain_extent.height),
            };
        };

        self.* = ProjectionMatrices{
            .model = .identity,
            .view = glm.Mat4.createLookAt(glm.Vec3.all(2), glm.Vec3.zero, glm.Vec3.unitZ),
            .proj = glm.Mat4.createPerspective(std.math.degreesToRadians(45), width / height, 0.1, 10),
        };
    }
};

pub const Time = f32;
