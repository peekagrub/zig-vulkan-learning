const std = @import("std");
const TriangleApp = @import("triangle_app.zig").TriangleApp;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    const app = try TriangleApp.init(allocator);
    defer app.deinit();

    std.log.info("[Device] {s}\n", .{app.gc.get_device_name()});

    // try app.run();
}
