const std = @import("std");
const mathlib = @import("zig_glm").as(f32, .Vulkan);

pub fn main() !void {
    const vec1 = mathlib.Vec2.new(3, 5);

    std.log.debug("{f}", .{vec1});
    std.log.debug("{f}", .{vec1.rotate(25)});
    std.log.debug("{f}", .{vec1.addScalar(25)});
    std.log.debug("{f}", .{mathlib.Vec3.unitX.cross(mathlib.Vec3.unitY)});

    std.log.debug("{d}", .{@alignOf(@Vector(4, f32))});
    std.log.debug("{d}", .{@alignOf(@Vector(3, f32))});
    std.log.debug("{d}", .{@alignOf(@Vector(2, f32))});
    std.log.debug("{d}", .{@alignOf(@Vector(1, f32))});
}
