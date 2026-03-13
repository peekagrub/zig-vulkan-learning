const std = @import("std");
const vk = @import("vulkan");
const glfw = @import("glfw");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;
const Pipeline = @import("pipeline.zig").Pipeline;

const Allocator = std.mem.Allocator;

pub const TriangleApp = struct {
    const Self = @This();

    allocator: Allocator,

    gc: GraphicsContext,
    swapchain: Swapchain,
    pipeline: Pipeline,

    pub fn init(allocator: Allocator) !Self {
        var self: Self = undefined;
        self.allocator = allocator;

        self.gc = try GraphicsContext.init(allocator);
        self.swapchain = try Swapchain.init(&self.gc, allocator, self.gc.get_window_size());
        self.pipeline = try Pipeline.init(&self.gc, self.swapchain);

        return self;
    }

    pub fn deinit(self: Self) void {
        self.pipeline.deinit();
        self.swapchain.deinit();
        self.gc.deinit();
    }

    pub fn run(self: *const Self) !void {
        while (!self.window.shouldClose()) {
            glfw.pollEvents();
        }
    }
};
