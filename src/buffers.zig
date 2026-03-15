const std = @import("std");
const vk = @import("vulkan");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;
const Pipeline = @import("pipeline.zig").Pipeline;

const Allocator = std.mem.Allocator;

pub const Buffers = struct {
    allocator: Allocator,

    framebuffers: []vk.Framebuffer,
    command_pool: vk.CommandPool,
    command_buffer: vk.CommandBuffer,

    pub fn init(gc: *const GraphicsContext, swapchain: Swapchain, pipeline: Pipeline, allocator: Allocator) !Buffers {
        const framebuffers = try allocator.alloc(vk.Framebuffer, swapchain.swap_chain_images.len);
        errdefer allocator.free(framebuffers);

        var i: usize = 0;
        errdefer for (framebuffers[0..i]) |fb| gc.dev.destroyFramebuffer(fb, null);

        for (framebuffers) |*fb| {
            fb.* = try gc.dev.createFramebuffer(&vk.FramebufferCreateInfo{
                .render_pass = pipeline.render_pass,
                .attachment_count = 1,
                .p_attachments = @ptrCast(&swapchain.swap_chain_images[i].view),
                .width = swapchain.extent.width,
                .height = swapchain.extent.height,
                .layers = 1,
            }, null);

            i += 1;
        }

        const command_pool = try gc.dev.createCommandPool(&vk.CommandPoolCreateInfo{
            .flags = .{ .reset_command_buffer_bit = true },
            .queue_family_index = gc.graphics_queue.family,
        }, null);
        errdefer gc.dev.destroyCommandPool(command_pool, null);

        var command_buffer: vk.CommandBuffer = undefined;

        _ = try gc.dev.allocateCommandBuffers(&vk.CommandBufferAllocateInfo{
            .command_pool = command_pool,
            .level = .primary,
            .command_buffer_count = 1,
        }, @ptrCast(&command_buffer));

        return Buffers{
            .allocator = allocator,
            .framebuffers = framebuffers,
            .command_pool = command_pool,
            .command_buffer = command_buffer,
        };
    }

    pub fn deinit(self: Buffers, gc: *const GraphicsContext) void {
        gc.dev.freeCommandBuffers(self.command_pool, 1, @ptrCast(&self.command_buffer));
        gc.dev.destroyCommandPool(self.command_pool, null);
        for (self.framebuffers) |fb| gc.dev.destroyFramebuffer(fb, null);

        self.allocator.free(self.framebuffers);
    }

    pub fn record_command_buffer(self: Buffers, image_index: usize, gc: *const GraphicsContext, swapchain: Swapchain, pipeline: Pipeline) !void {
        _ = try gc.dev.resetCommandBuffer(self.command_buffer, .{});

        const clear = vk.ClearValue{
            .color = .{ .float_32 = .{ 0, 0, 0, 1 } },
        };

        const viewport = vk.Viewport{
            .x = 0,
            .y = 0,
            .width = @floatFromInt(swapchain.extent.width),
            .height = @floatFromInt(swapchain.extent.height),
            .min_depth = 0,
            .max_depth = 1,
        };

        const scissor = vk.Rect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = swapchain.extent,
        };

        try gc.dev.beginCommandBuffer(self.command_buffer, &.{});

        const render_area = vk.Rect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = swapchain.extent,
        };

        gc.dev.cmdBeginRenderPass(self.command_buffer, &.{
            .render_pass = pipeline.render_pass,
            .framebuffer = self.framebuffers[image_index],
            .render_area = render_area,
            .clear_value_count = 1,
            .p_clear_values = @ptrCast(&clear),
        }, .@"inline");

        gc.dev.cmdBindPipeline(self.command_buffer, .graphics, pipeline.handle);

        gc.dev.cmdSetViewport(self.command_buffer, 0, 1, @ptrCast(&viewport));
        gc.dev.cmdSetScissor(self.command_buffer, 0, 1, @ptrCast(&scissor));

        gc.dev.cmdDraw(self.command_buffer, 3, 1, 0, 0);

        gc.dev.cmdEndRenderPass(self.command_buffer);
        try gc.dev.endCommandBuffer(self.command_buffer);
    }
};
