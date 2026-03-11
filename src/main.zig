const std = @import("std");
const TriangleApp = @import("hello-triangle.zig").TriangleApp;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var app = try TriangleApp.init(allocator);
    defer app.deinit();

    // try app.run();
}
