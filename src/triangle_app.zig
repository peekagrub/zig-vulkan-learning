const std = @import("std");
const vk = @import("vulkan");
const glfw = @import("glfw");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;

const Allocator = std.mem.Allocator;

pub const TriangleApp = struct {
    const Self = @This();

    allocator: Allocator,

    gc: GraphicsContext,
    swapchain: Swapchain,

    pub fn init(allocator: Allocator) !Self {
        var self: Self = undefined;
        self.allocator = allocator;

        self.gc = try GraphicsContext.init(allocator);
        self.swapchain = try Swapchain.init(&self.gc, allocator, self.gc.get_window_size());

        return self;
    }

    pub fn deinit(self: Self) void {
        self.swapchain.deinit();
        self.gc.deinit();
    }

    pub fn run(self: *const Self) !void {
        while (!self.window.shouldClose()) {
            glfw.pollEvents();
        }
    }
};
