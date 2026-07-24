const std = @import("std");
const glm = @import("glm").as(f32, .Vulkan);

const gpu = std.gpu;

const float2 = glm.Vec2;
const float4 = glm.Vec4;
const float4x4 = glm.Mat4;

const UniformBuffer = extern struct {
    model: float4x4 align(16),
    view: float4x4 align(16),
    proj: float4x4 align(16),
};

const a_pos = @extern(*addrspace(.input) @Vector(2, f32), .{
    .name = "a_pos",
    .decoration = .{ .location = 0 },
});
const a_color = @extern(*addrspace(.input) @Vector(3, f32), .{
    .name = "a_color",
    .decoration = .{ .location = 1 },
});

const ubo = @extern(*addrspace(.uniform) UniformBuffer, .{
    .name = "ubo",
    .decoration = .{
        .descriptor = .{ .binding = 0, .set = 0 },
    },
});

const v_color = @extern(*addrspace(.output) @Vector(3, f32), .{
    .name = "v_color",
    .decoration = .{ .location = 0 },
});

export fn vertMain() callconv(.spirv_vertex) void {
    gpu.position_out.* = .{ a_pos[0], a_pos[1], 0, 1 };
    v_color.* = a_color.*;
}

const vi_color = @extern(*addrspace(.input) @Vector(3, f32), .{
    .name = "v_color",
    .decoration = .{ .location = 0 },
});
const f_color = @extern(*addrspace(.output) @Vector(4, f32), .{
    .name = "f_color",
    .decoration = .{ .location = 0 },
});

export fn fragMain() callconv(.spirv_fragment) void {
    f_color.* = .{ vi_color.*[0], vi_color.*[1], vi_color.*[2], 1.0 };
}
