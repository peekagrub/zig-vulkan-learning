const std = @import("std");
const vk = @import("vulkan");
const glfw = @import("glfw");

const Self = @This();

pub fn init() !Self {
    return Self{};
}

pub fn deinit(self: *Self) void {
    _ = self; // autofix
}

pub fn run(self: *Self) !void {
    _ = self; // autofix
}
