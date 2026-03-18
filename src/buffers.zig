const std = @import("std");
const vk = @import("vulkan");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;
const Pipeline = @import("pipeline.zig").Pipeline;
const Vertex = @import("vertex.zig").Vertex;

const Allocator = std.mem.Allocator;

const frames_in_flight = @import("swapchain.zig").frames_in_flight;
const vertices = [_]Vertex{
    .{ .pos = .{ -0.5, -0.5 }, .color = .{ 1, 0, 0 } },
    .{ .pos = .{ 0.5, -0.5 }, .color = .{ 0, 1, 0 } },
    .{ .pos = .{ 0.5, 0.5 }, .color = .{ 0, 0, 1 } },
    .{ .pos = .{ -0.5, 0.5 }, .color = .{ 1, 1, 1 } },
};
const indices = [_]u16{ 0, 1, 2, 2, 3, 0 };

pub const Buffers = struct {
    allocator: Allocator,

    framebuffers: []vk.Framebuffer,
    graphics_command_pool: vk.CommandPool,
    transfer_command_pool: vk.CommandPool,
    vertex_buffer: Buffer,
    index_buffer: Buffer,
    graphics_command_buffers: []vk.CommandBuffer,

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

        const graphics_command_pool = try gc.dev.createCommandPool(&vk.CommandPoolCreateInfo{
            .flags = .{ .reset_command_buffer_bit = true },
            .queue_family_index = gc.graphics_queue.family,
        }, null);
        errdefer gc.dev.destroyCommandPool(graphics_command_pool, null);

        const transfer_command_pool = try gc.dev.createCommandPool(&vk.CommandPoolCreateInfo{
            .flags = .{ .transient_bit = true },
            .queue_family_index = gc.transfer_queue.family,
        }, null);

        const vertex_buffer = try init_vertex_buffer(transfer_command_pool, gc, allocator);
        const index_buffer = try init_index_buffer(transfer_command_pool, gc, allocator);

        const command_buffers = try init_command_buffers(frames_in_flight, graphics_command_pool, gc, allocator);

        return Buffers{
            .allocator = allocator,
            .framebuffers = framebuffers,
            .graphics_command_pool = graphics_command_pool,
            .transfer_command_pool = transfer_command_pool,
            .vertex_buffer = vertex_buffer,
            .index_buffer = index_buffer,
            .graphics_command_buffers = command_buffers,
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

    fn init_vertex_buffer(transfer_pool: vk.CommandPool, gc: *const GraphicsContext, allocator: Allocator) !Buffer {
        const buffer_size: comptime_int = @sizeOf(@TypeOf(vertices));

        var queue_families: std.AutoArrayHashMap(u32, void) = .init(allocator);
        defer queue_families.deinit();

        try queue_families.ensureTotalCapacity(2);
        queue_families.putAssumeCapacity(gc.graphics_queue.family, {});
        queue_families.putAssumeCapacity(gc.transfer_queue.family, {});

        const staging_buffer = try create_buffer(
            buffer_size,
            .{ .transfer_src_bit = true },
            .{ .host_visible_bit = true, .host_coherent_bit = true },
            .concurrent,
            queue_families.unmanaged,
            gc,
        );
        defer staging_buffer.deinit(gc);

        const data: ?[*]Vertex = @ptrCast(@alignCast(try gc.dev.mapMemory(
            staging_buffer.memory,
            0,
            buffer_size,
            .{},
        )));
        {
            defer gc.dev.unmapMemory(staging_buffer.memory);
            @memcpy(data.?, &vertices);
        }

        const vertex_buffer = try create_buffer(
            buffer_size,
            .{ .transfer_dst_bit = true, .vertex_buffer_bit = true },
            .{ .device_local_bit = true },
            .concurrent,
            queue_families.unmanaged,
            gc,
        );
        errdefer vertex_buffer.deinit(gc);

        try copy_buffer(transfer_pool, gc.transfer_queue.handle, staging_buffer, vertex_buffer, buffer_size, gc);

        return vertex_buffer;
    }

    fn init_index_buffer(transfer_pool: vk.CommandPool, gc: *const GraphicsContext, allocator: Allocator) !Buffer {
        const buffer_size: comptime_int = @sizeOf(@TypeOf(vertices));

        var queue_families: std.AutoArrayHashMap(u32, void) = .init(allocator);
        defer queue_families.deinit();

        try queue_families.ensureTotalCapacity(2);
        queue_families.putAssumeCapacity(gc.graphics_queue.family, {});
        queue_families.putAssumeCapacity(gc.transfer_queue.family, {});

        const staging_buffer = try create_buffer(
            buffer_size,
            .{ .transfer_src_bit = true },
            .{ .host_visible_bit = true, .host_coherent_bit = true },
            .concurrent,
            queue_families.unmanaged,
            gc,
        );
        defer staging_buffer.deinit(gc);

        const data: ?[*]u16 = @ptrCast(@alignCast(try gc.dev.mapMemory(
            staging_buffer.memory,
            0,
            buffer_size,
            .{},
        )));
        {
            defer gc.dev.unmapMemory(staging_buffer.memory);
            @memcpy(data.?, &indices);
        }

        const index_buffer = try create_buffer(
            buffer_size,
            .{ .transfer_dst_bit = true, .index_buffer_bit = true },
            .{ .device_local_bit = true },
            .concurrent,
            queue_families.unmanaged,
            gc,
        );
        errdefer index_buffer.deinit(gc);

        try copy_buffer(transfer_pool, gc.transfer_queue.handle, staging_buffer, index_buffer, buffer_size, gc);

        return index_buffer;
    }

    fn copy_buffer(
        transfer_pool: vk.CommandPool,
        transfer_queue: vk.Queue,
        src_buf: Buffer,
        dst_buf: Buffer,
        size: vk.DeviceSize,
        gc: *const GraphicsContext,
    ) !void {
        var command_buffer: vk.CommandBuffer = undefined;
        try gc.dev.allocateCommandBuffers(&vk.CommandBufferAllocateInfo{
            .level = .primary,
            .command_pool = transfer_pool,
            .command_buffer_count = 1,
        }, @ptrCast(&command_buffer));
        defer gc.dev.freeCommandBuffers(transfer_pool, 1, @ptrCast(&command_buffer));

        try gc.dev.beginCommandBuffer(command_buffer, &vk.CommandBufferBeginInfo{
            .flags = .{ .one_time_submit_bit = true },
        });

        gc.dev.cmdCopyBuffer(command_buffer, src_buf.handle, dst_buf.handle, 1, &[_]vk.BufferCopy{.{
            .size = size,
            .dst_offset = 0,
            .src_offset = 0,
        }});

        try gc.dev.endCommandBuffer(command_buffer);

        try gc.dev.queueSubmit(transfer_queue, 1, &[_]vk.SubmitInfo{.{
            .command_buffer_count = 1,
            .p_command_buffers = @ptrCast(&command_buffer),
        }}, .null_handle);

        try gc.dev.queueWaitIdle(transfer_queue);
    }

    fn create_buffer(
        size: vk.DeviceSize,
        usage: vk.BufferUsageFlags,
        properties: vk.MemoryPropertyFlags,
        sharing_mode: vk.SharingMode,
        queue_families: ?std.AutoArrayHashMapUnmanaged(u32, void),
        gc: *const GraphicsContext,
    ) !Buffer {
        const actual_sharing_mode: vk.SharingMode = switch (sharing_mode) {
            .exclusive => .exclusive,
            .concurrent => if (queue_families) |qfs|
                if (qfs.count() > 1)
                    .concurrent
                else
                    .exclusive
            else
                .exclusive,
            else => .exclusive,
        };

        const buffer = try gc.dev.createBuffer(&vk.BufferCreateInfo{
            .size = size,
            .usage = usage,
            .queue_family_index_count = if (queue_families) |qfs| @intCast(qfs.count()) else 0,
            .p_queue_family_indices = if (queue_families) |qfs| qfs.keys().ptr else null,
            .sharing_mode = actual_sharing_mode,
        }, null);
        errdefer gc.dev.destroyBuffer(buffer, null);

        const mem_requirements = gc.dev.getBufferMemoryRequirements(buffer);
        const memory = try gc.allocate(mem_requirements, properties);
        errdefer gc.dev.freeMemory(memory, null);

        try gc.dev.bindBufferMemory(buffer, memory, 0);

        return .{ .handle = buffer, .memory = memory };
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
        const cmdbuf = self.graphics_command_buffers[buffer_index];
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
        gc.dev.cmdBindIndexBuffer(cmdbuf, self.index_buffer.handle, 0, .uint16);

        gc.dev.cmdSetViewport(cmdbuf, 0, 1, @ptrCast(&viewport));
        gc.dev.cmdSetScissor(cmdbuf, 0, 1, @ptrCast(&scissor));

        gc.dev.cmdDrawIndexed(cmdbuf, @intCast(indices.len), 1, 0, 0, 0);

        gc.dev.cmdEndRenderPass(cmdbuf);
        try gc.dev.endCommandBuffer(cmdbuf);

        return cmdbuf;
    }

    pub fn deinit(self: Buffers, gc: *const GraphicsContext) void {
        self.deinit_command_buffers(gc);

        self.index_buffer.deinit(gc);
        self.vertex_buffer.deinit(gc);

        gc.dev.destroyCommandPool(self.transfer_command_pool, null);
        gc.dev.destroyCommandPool(self.graphics_command_pool, null);
        self.deinit_framebuffers(gc);
    }

    fn deinit_framebuffers(self: Buffers, gc: *const GraphicsContext) void {
        for (self.framebuffers) |fb| gc.dev.destroyFramebuffer(fb, null);
        self.allocator.free(self.framebuffers);
    }

    fn deinit_command_buffers(self: Buffers, gc: *const GraphicsContext) void {
        gc.dev.freeCommandBuffers(self.graphics_command_pool, @intCast(self.graphics_command_buffers.len), self.graphics_command_buffers.ptr);
        self.allocator.free(self.graphics_command_buffers);
    }

    pub fn recreate(self: *Buffers, gc: *const GraphicsContext, swapchain: Swapchain, pipeline: Pipeline) !void {
        self.deinit_command_buffers(gc);
        self.deinit_framebuffers(gc);
        self.framebuffers = try init_framebuffers(gc, swapchain, pipeline, self.allocator);
        self.graphics_command_buffers = try init_command_buffers(
            frames_in_flight,
            self.graphics_command_pool,
            gc,
            self.allocator,
        );
    }
};

const Buffer = struct {
    handle: vk.Buffer,
    memory: vk.DeviceMemory,

    fn deinit(self: Buffer, gc: *const GraphicsContext) void {
        gc.dev.destroyBuffer(self.handle, null);
        gc.dev.freeMemory(self.memory, null);
    }
};
