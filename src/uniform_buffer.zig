const std = @import("std");

const vk = @import("vulkan");
const glm = @import("glm").as(f32, .Vulkan);

const Buffer = @import("buffer.zig").Buffer;

pub const ProjectionMatrices = extern struct {
    model: glm.Mat4 align(16) = .identity,
    view: glm.Mat4 align(16) = .identity,
    projection: glm.Mat4 align(16) = .identity,

    pub fn update(self: *ProjectionMatrices, width: f32, height: f32) void {
        self.* = ProjectionMatrices{
            .model = .identity,
            .view = glm.Mat4.createLookAt(glm.Vec3.new(0, 0, 6), glm.Vec3.zero, glm.Vec3.unitY),
            .projection = glm.Mat4.createPerspective(std.math.degreesToRadians(50), width / height, 0.1, 10),
        };
    }
};

pub const Time = f32;
