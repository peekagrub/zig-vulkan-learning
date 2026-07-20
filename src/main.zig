const std = @import("std");

const HelloTriangleApp = @import("hello_trianlge_app.zig").HelloTriangleApp;

pub fn main(init: std.process.Init) !void {
    var app: HelloTriangleApp = try .init(800, 600, "Vulkan Tutorial", init.gpa, init.io);
    defer app.deinit();

    try app.run();
}
