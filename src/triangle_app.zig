const std = @import("std");
const vk = @import("vulkan");
const glfw = @import("glfw");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;
const Pipeline = @import("pipeline.zig").Pipeline;
const Buffers = @import("buffers.zig").Buffers;

const Allocator = std.mem.Allocator;

pub const TriangleApp = struct {
    allocator: Allocator,

    gc: GraphicsContext,
    swapchain: Swapchain,
    pipeline: Pipeline,
    buffers: Buffers,

    pub fn init(allocator: Allocator) !TriangleApp {
        var self: TriangleApp = undefined;
        self.allocator = allocator;

        self.gc = try GraphicsContext.init(allocator);
        self.swapchain = try Swapchain.init(&self.gc, allocator, self.gc.get_window_size());
        self.pipeline = try Pipeline.init(&self.gc, self.swapchain);
        self.buffers = try Buffers.init(&self.gc, self.swapchain, self.pipeline, allocator);

        return self;
    }

    pub fn deinit(self: TriangleApp) void {
        self.gc.dev.deviceWaitIdle() catch {};

        self.buffers.deinit(&self.gc);
        self.pipeline.deinit(&self.gc);
        self.swapchain.deinit(&self.gc);
        self.gc.deinit();
    }

    pub fn run(self: TriangleApp) !void {
        while (!self.gc.window.shouldClose()) {
            glfw.pollEvents();
            try self.swapchain.present(&self.gc, self.pipeline, self.buffers);
        }
    }

    fn draw(self: TriangleApp) !void {
        _ = try self.gc.dev.waitForFences(1, @ptrCast(&self.swapchain.in_flight_fence), .true, std.math.maxInt(u64));
        try self.gc.dev.resetFences(1, @ptrCast(&self.swapchain.in_flight_fence));

        const result = try self.gc.dev.acquireNextImageKHR(self.swapchain.handle, std.math.maxInt(u64), self.swapchain.image_available_semaphore, .null_handle);

        try self.buffers.record_command_buffer(result.image_index, &self.gc, self.swapchain, self.pipeline);

        const wait_stage = vk.PipelineStageFlags{ .color_attachment_output_bit = true };

        const submit_info = vk.SubmitInfo{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&self.swapchain.image_available_semaphore),
            .p_wait_dst_stage_mask = @ptrCast(&wait_stage),
            .command_buffer_count = 1,
            .p_command_buffers = @ptrCast(&self.buffers.command_buffer),
            .signal_semaphore_count = 1,
            .p_signal_semaphores = @ptrCast(&self.swapchain.render_finished_semaphore),
        };

        try self.gc.dev.queueSubmit(self.gc.graphics_queue.handle, 1, @ptrCast(&submit_info), self.swapchain.in_flight_fence);

        const present_info = vk.PresentInfoKHR{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = @ptrCast(&self.swapchain.render_finished_semaphore),
            .swapchain_count = 1,
            .p_swapchains = @ptrCast(&self.swapchain.handle),
            .p_image_indices = @ptrCast(&result.image_index),
            .p_results = null,
        };

        _ = try self.gc.dev.queuePresentKHR(self.gc.present_queue.handle, @ptrCast(&present_info));
    }
};
