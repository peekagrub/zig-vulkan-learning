const std = @import("std");
const TriangleApp = @import("triangle_app.zig").TriangleApp;

pub fn main(init: std.process.Init) !void {
    var app = try TriangleApp.init(init.gpa, init.io);
    defer app.deinit();

    std.log.info("[Device] {s}\n", .{app.gc.get_device_name()});

    try app.run();
}
