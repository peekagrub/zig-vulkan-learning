const std = @import("std");
const gpu = std.gpu;

const positions = [_]@Vector(2, f32){
    .{ 0, -0.5 },
    .{ 0.5, 0.5 },
    .{ -0.5, 0.5 },
};
const colors = [_]@Vector(3, f32){
    .{ 1, 0, 0 },
    .{ 0, 1, 0 },
    .{ 0, 0, 1 },
};

const v_color = @extern(*addrspace(.output) @Vector(3, f32), .{
    .name = "v_color",
    .decoration = .{ .location = 0 },
});

export fn vertMain() callconv(.spirv_vertex) void {
    const vid = gpu.vertex_index;

    gpu.position_out.* = .{ positions[vid][0], positions[vid][1], 0, 1 };
    v_color.* = colors[vid];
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
