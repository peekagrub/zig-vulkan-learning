const std = @import("std");
const VulkanEngine = @import("vulkan_engine.zig").VulkanEngine;

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    var engine = try VulkanEngine.init(allocator, "Meemawmaw");
    defer engine.deinit();

    engine.run();
}
