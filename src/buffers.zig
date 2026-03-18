const std = @import("std");
const vk = @import("vulkan");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;
const Pipeline = @import("pipeline.zig").Pipeline;
const Vertex = @import("vertex.zig").Vertex;

const Allocator = std.mem.Allocator;

const frames_in_flight = @import("swapchain.zig").frames_in_flight;
const vertices = [_]Vertex{
    .{ .pos = .{ 0, -0.5 }, .color = .{ 1, 0, 0 } },
    .{ .pos = .{ 0.5, 0.5 }, .color = .{ 0, 1, 0 } },
    .{ .pos = .{ -0.5, 0.5 }, .color = .{ 0, 0, 1 } },
};

pub const Buffers = struct {
    allocator: Allocator,

    framebuffers: []vk.Framebuffer,
    command_pool: vk.CommandPool,
    vertex_buffer: vk.Buffer,
    vertex_memory: vk.DeviceMemory,
    command_buffers: []vk.CommandBuffer,

    pub fn init(
        gc: *const GraphicsContext,
        swapchain: Swapchain,
        pipeline: Pipeline,
        allocator: Allocator,
    ) !Buffers {
        const framebuffers = try init_framebuffers(gc, swapchain, pipeline, allocator);
        errdefer {
            for (framebuffers) |framebuf| gc.dev.destroyFramebuffer(framebuf, null);
            allocator.free(framebuffers);
        }

        const command_pool = try gc.dev.createCommandPool(&vk.CommandPoolCreateInfo{
            .flags = .{ .reset_command_buffer_bit = true },
            .queue_family_index = gc.graphics_queue.family,
        }, null);
        errdefer gc.dev.destroyCommandPool(command_pool, null);

        const vertex_buffer = try gc.dev.createBuffer(&vk.BufferCreateInfo{
            .size = @sizeOf(@TypeOf(vertices)),
            .usage = .{ .vertex_buffer_bit = true },
            .sharing_mode = .exclusive,
        }, null);

        const mem_requirements = gc.dev.getBufferMemoryRequirements(vertex_buffer);
        const vertex_memory = try gc.allocate(mem_requirements, .{ .host_visible_bit = true, .host_coherent_bit = true });

        try gc.dev.bindBufferMemory(vertex_buffer, vertex_memory, 0);

        const data: ?[*]Vertex = @ptrCast(@alignCast(try gc.dev.mapMemory(vertex_memory, 0, @sizeOf(@TypeOf(vertices)), .{})));
        defer gc.dev.unmapMemory(vertex_memory);
        @memcpy(data.?, &vertices);

        const command_buffers = try init_command_buffers(frames_in_flight, command_pool, gc, allocator);

        return Buffers{
            .allocator = allocator,
            .framebuffers = framebuffers,
            .command_pool = command_pool,
            .vertex_buffer = vertex_buffer,
            .vertex_memory = vertex_memory,
            .command_buffers = command_buffers,
        };
    }

    fn init_framebuffers(
        gc: *const GraphicsContext,
        swapchain: Swapchain,
        pipeline: Pipeline,
        allocator: Allocator,
    ) ![]vk.Framebuffer {
        const framebuffers = try allocator.alloc(vk.Framebuffer, swapchain.swap_images.len);
        errdefer allocator.free(framebuffers);

        var i: usize = 0;
        errdefer for (framebuffers[0..i]) |fb| gc.dev.destroyFramebuffer(fb, null);

        for (framebuffers) |*fb| {
            fb.* = try gc.dev.createFramebuffer(&vk.FramebufferCreateInfo{
                .render_pass = pipeline.render_pass,
                .attachment_count = 1,
                .p_attachments = @ptrCast(&swapchain.swap_images[i].view),
                .width = swapchain.extent.width,
                .height = swapchain.extent.height,
                .layers = 1,
            }, null);

            i += 1;
        }

        return framebuffers;
    }

    fn init_command_buffers(
        count: usize,
        command_pool: vk.CommandPool,
        gc: *const GraphicsContext,
        allocator: Allocator,
    ) ![]vk.CommandBuffer {
        const command_buffers = try allocator.alloc(vk.CommandBuffer, count);

        _ = try gc.dev.allocateCommandBuffers(&vk.CommandBufferAllocateInfo{
            .command_pool = command_pool,
            .level = .primary,
            .command_buffer_count = @intCast(command_buffers.len),
        }, command_buffers.ptr);

        return command_buffers;
    }

    pub fn record_command_buffer(
        self: Buffers,
        buffer_index: usize,
        frame_index: usize,
        gc: *const GraphicsContext,
        swapchain: Swapchain,
        pipeline: Pipeline,
    ) !vk.CommandBuffer {
        const cmdbuf = self.command_buffers[buffer_index];
        const framebuf = self.framebuffers[frame_index];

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

        try gc.dev.beginCommandBuffer(cmdbuf, &.{});

        const render_area = vk.Rect2D{
            .offset = .{ .x = 0, .y = 0 },
            .extent = swapchain.extent,
        };

        gc.dev.cmdBeginRenderPass(cmdbuf, &.{
            .render_pass = pipeline.render_pass,
            .framebuffer = framebuf,
            .render_area = render_area,
            .clear_value_count = 1,
            .p_clear_values = @ptrCast(&clear),
        }, .@"inline");

        gc.dev.cmdBindPipeline(cmdbuf, .graphics, pipeline.handle);

        gc.dev.cmdBindVertexBuffers(cmdbuf, 0, 1, @ptrCast(&self.vertex_buffer), &.{0});

        gc.dev.cmdSetViewport(cmdbuf, 0, 1, @ptrCast(&viewport));
        gc.dev.cmdSetScissor(cmdbuf, 0, 1, @ptrCast(&scissor));

        gc.dev.cmdDraw(cmdbuf, 3, 1, 0, 0);

        gc.dev.cmdEndRenderPass(cmdbuf);
        try gc.dev.endCommandBuffer(cmdbuf);

        return cmdbuf;
    }

    pub fn deinit(self: Buffers, gc: *const GraphicsContext) void {
        self.deinit_command_buffers(gc);

        gc.dev.destroyBuffer(self.vertex_buffer, null);
        gc.dev.freeMemory(self.vertex_memory, null);

        gc.dev.destroyCommandPool(self.command_pool, null);
        self.deinit_framebuffers(gc);
    }

    fn deinit_framebuffers(self: Buffers, gc: *const GraphicsContext) void {
        for (self.framebuffers) |fb| gc.dev.destroyFramebuffer(fb, null);
        self.allocator.free(self.framebuffers);
    }

    fn deinit_command_buffers(self: Buffers, gc: *const GraphicsContext) void {
        gc.dev.freeCommandBuffers(self.command_pool, @intCast(self.command_buffers.len), self.command_buffers.ptr);
        self.allocator.free(self.command_buffers);
    }

    pub fn recreate(self: *Buffers, gc: *const GraphicsContext, swapchain: Swapchain, pipeline: Pipeline) !void {
        self.deinit_command_buffers(gc);
        self.deinit_framebuffers(gc);
        self.framebuffers = try init_framebuffers(gc, swapchain, pipeline, self.allocator);
        self.command_buffers = try init_command_buffers(
            frames_in_flight,
            self.command_pool,
            gc,
            self.allocator,
        );
    }
};
