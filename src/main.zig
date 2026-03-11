const std = @import("std");
const TriangleApp = @import("hello-triangle.zig");

pub fn main() !void {
    var app = try TriangleApp.init();
    defer app.deinit();

    try app.run();
}
