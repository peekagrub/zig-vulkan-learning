const std = @import("std");
const gpu = std.gpu;

extern var v_color: @Vector(3, f32) addrspace(.output);

const positions = [_]@Vector(2, f32){
    .{ 0.0, -0.5 },
    .{ 0.5, 0.5 },
    .{ -0.5, 0.5 },
};

const colors = [_]@Vector(3, f32){
    .{ 1.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0 },
    .{ 0.0, 0.0, 1.0 },
};

export fn main() callconv(.spirv_vertex) void {
    gpu.location(&v_color, 0);

    gpu.position_out.* = .{ positions[gpu.vertex_index][0], positions[gpu.vertex_index][1], 0.0, 1.0 };
    v_color = colors[gpu.vertex_index];
}
