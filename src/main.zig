const std = @import("std");

const HelloTriangleApp = @import("hello_trianlge_app.zig").HelloTriangleApp;

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;

    const app: HelloTriangleApp = try .init(600, 800, "Vulkan Tutorial", gpa);
    defer app.deinit();

    app.run();
}
