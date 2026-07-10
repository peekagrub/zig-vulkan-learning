const std = @import("std");

const HelloTriangleApp = @import("hello_trianlge_app.zig").HelloTriangleApp;

pub fn main() !void {
    const app: HelloTriangleApp = try .init(600, 800, "Vulkan Tutorial");
    defer app.deinit();

    app.run();
}
