const std = @import("std");
const vk = @import("vulkan");
const glm = @import("glm").as(f32);

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;
const Pipeline = @import("pipeline.zig").Pipeline;
const Vertex = @import("vertex.zig").Vertex;
const UniformBufferObject = @import("uniform_buffers.zig").UniformBufferObject;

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
    var timer: std.time.Timer = undefined;

    allocator: Allocator,

    framebuffers: []vk.Framebuffer,
    graphics_command_pool: vk.CommandPool,
    transfer_command_pool: vk.CommandPool,
    vertex_buffer: Buffer,
    index_buffer: Buffer,
    uniform_buffers: []Buffer,
    descriptor_pool: vk.DescriptorPool,
    descriptor_sets: []vk.DescriptorSet,
    graphics_command_buffers: []vk.CommandBuffer,

    pub fn init(
        gc: *const GraphicsContext,
        swapchain: Swapchain,
        pipeline: Pipeline,
        allocator: Allocator,
    ) !Buffers {
        timer = try .start();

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
        errdefer gc.dev.destroyCommandPool(transfer_command_pool, null);

        var vertex_buffer = try init_vertex_buffer(transfer_command_pool, gc, allocator);
        errdefer vertex_buffer.deinit(gc);
        var index_buffer = try init_index_buffer(transfer_command_pool, gc, allocator);
        errdefer index_buffer.deinit(gc);

        const uniform_buffers = try init_uniform_buffers(frames_in_flight, gc, allocator);
        errdefer for (uniform_buffers) |*uniform| uniform.deinit(gc);

        const descriptor_pool = try init_descriptor_pool(frames_in_flight, gc);
        errdefer gc.dev.destroyDescriptorPool(descriptor_pool, null);
        const descriptor_sets = try init_descriptor_sets(frames_in_flight, descriptor_pool, pipeline.descriptor_layout, uniform_buffers, gc, allocator);
        // no need for errdefer, these get cleaned up by destroyDescriptorPool

        const command_buffers = try init_command_buffers(frames_in_flight, graphics_command_pool, gc, allocator);
        errdefer {
            gc.dev.freeCommandBuffers(graphics_command_pool, @intCast(command_buffers.len), command_buffers.ptr);
            allocator.free(command_buffers);
        }

        return Buffers{
            .allocator = allocator,
            .framebuffers = framebuffers,
            .graphics_command_pool = graphics_command_pool,
            .transfer_command_pool = transfer_command_pool,
            .vertex_buffer = vertex_buffer,
            .index_buffer = index_buffer,
            .uniform_buffers = uniform_buffers,
            .descriptor_pool = descriptor_pool,
            .descriptor_sets = descriptor_sets,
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

        var staging_buffer = try create_buffer(
            buffer_size,
            .{ .transfer_src_bit = true },
            .{ .host_visible_bit = true, .host_coherent_bit = true },
            .concurrent,
            queue_families.unmanaged,
            gc,
        );
        defer staging_buffer.deinit(gc);

        try staging_buffer.map(0, buffer_size, .{}, gc);
        {
            defer staging_buffer.unmap(gc);
            try staging_buffer.copy(Vertex, &vertices);
        }

        var vertex_buffer = try create_buffer(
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
        const buffer_size: comptime_int = @sizeOf(@TypeOf(indices));

        var queue_families: std.AutoArrayHashMap(u32, void) = .init(allocator);
        defer queue_families.deinit();

        try queue_families.ensureTotalCapacity(2);
        queue_families.putAssumeCapacity(gc.graphics_queue.family, {});
        queue_families.putAssumeCapacity(gc.transfer_queue.family, {});

        var staging_buffer = try create_buffer(
            buffer_size,
            .{ .transfer_src_bit = true },
            .{ .host_visible_bit = true, .host_coherent_bit = true },
            .concurrent,
            queue_families.unmanaged,
            gc,
        );
        defer staging_buffer.deinit(gc);

        try staging_buffer.map(0, buffer_size, .{}, gc);
        {
            defer staging_buffer.unmap(gc);
            try staging_buffer.copy(u16, &indices);
        }

        var index_buffer = try create_buffer(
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

    fn init_uniform_buffers(count: usize, gc: *const GraphicsContext, allocator: Allocator) ![]Buffer {
        const buffer_size: comptime_int = @sizeOf(UniformBufferObject);

        var uniform_buffers = try allocator.alloc(Buffer, count);
        errdefer allocator.free(uniform_buffers);

        var queue_families: std.AutoArrayHashMap(u32, void) = .init(allocator);
        defer queue_families.deinit();

        try queue_families.ensureTotalCapacity(2);
        queue_families.putAssumeCapacity(gc.graphics_queue.family, {});
        queue_families.putAssumeCapacity(gc.transfer_queue.family, {});

        var i: usize = 0;
        errdefer for (uniform_buffers[0..i]) |*uniform| uniform.deinit(gc);

        for (uniform_buffers) |*uniform| {
            uniform.* = try create_buffer(
                buffer_size,
                .{ .uniform_buffer_bit = true },
                .{ .host_visible_bit = true, .host_coherent_bit = true },
                .concurrent,
                queue_families.unmanaged,
                gc,
            );
            errdefer uniform.deinit(gc);

            try uniform.map(0, buffer_size, .{}, gc);

            i += 1;
        }

        return uniform_buffers;
    }

    fn init_descriptor_pool(count: u32, gc: *const GraphicsContext) !vk.DescriptorPool {
        const pool_size = vk.DescriptorPoolSize{
            .type = .uniform_buffer,
            .descriptor_count = count,
        };

        const pool_info = vk.DescriptorPoolCreateInfo{
            .pool_size_count = 1,
            .p_pool_sizes = @ptrCast(&pool_size),
            .max_sets = count,
        };

        return try gc.dev.createDescriptorPool(&pool_info, null);
    }

    fn init_descriptor_sets(count: u32, pool: vk.DescriptorPool, layout: vk.DescriptorSetLayout, uniform_buffers: []Buffer, gc: *const GraphicsContext, allocator: Allocator) ![]vk.DescriptorSet {
        const layouts = try allocator.alloc(vk.DescriptorSetLayout, count);
        defer allocator.free(layouts);

        @memset(layouts, layout);

        const alloc_info = vk.DescriptorSetAllocateInfo{
            .descriptor_pool = pool,
            .descriptor_set_count = count,
            .p_set_layouts = layouts.ptr,
        };

        const sets = try allocator.alloc(vk.DescriptorSet, count);
        errdefer allocator.free(sets);

        try gc.dev.allocateDescriptorSets(&alloc_info, sets.ptr);

        for (sets, uniform_buffers) |set, uniform| {
            const buffer_info = vk.DescriptorBufferInfo{
                .buffer = uniform.handle,
                .offset = 0,
                .range = uniform.size,
            };

            const descriptor_write = vk.WriteDescriptorSet{
                .dst_set = set,
                .dst_binding = 0,
                .dst_array_element = 0,
                .descriptor_type = .uniform_buffer,
                .descriptor_count = 1,
                .p_buffer_info = @ptrCast(&buffer_info),
                .p_image_info = undefined,
                .p_texel_buffer_view = undefined,
            };

            gc.dev.updateDescriptorSets(1, @ptrCast(&descriptor_write), 0, null);
        }

        return sets;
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

        return .{ .size = size, .handle = buffer, .memory = memory };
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
            .y = @floatFromInt(swapchain.extent.height),
            .width = @floatFromInt(swapchain.extent.width),
            .height = @floatFromInt(-@as(i33, swapchain.extent.height)),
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

        gc.dev.cmdBindVertexBuffers(cmdbuf, 0, 1, @ptrCast(&self.vertex_buffer.handle), &.{0});
        gc.dev.cmdBindIndexBuffer(cmdbuf, self.index_buffer.handle, 0, .uint16);

        gc.dev.cmdSetViewport(cmdbuf, 0, 1, @ptrCast(&viewport));
        gc.dev.cmdSetScissor(cmdbuf, 0, 1, @ptrCast(&scissor));

        gc.dev.cmdBindDescriptorSets(cmdbuf, .graphics, pipeline.pipeline_layout, 0, 1, @ptrCast(&self.descriptor_sets[buffer_index]), 0, null);

        gc.dev.cmdDrawIndexed(cmdbuf, @intCast(indices.len), 1, 0, 0, 0);

        gc.dev.cmdEndRenderPass(cmdbuf);
        try gc.dev.endCommandBuffer(cmdbuf);

        return cmdbuf;
    }

    pub fn update_uniform_buffer(
        self: Buffers,
        buffer_index: usize,
        extent: vk.Extent2D,
    ) !void {
        const time = timer.read();
        const float_time: f32 = @floatFromInt(time);
        const time_seconds: f32 = float_time / std.time.ns_per_s;

        const width: f32 = @floatFromInt(extent.width);
        const height: f32 = @floatFromInt(extent.height);

        const ubo = UniformBufferObject{
            .model = glm.Mat4.createAngleAxis(glm.Vec3.unitZ, std.math.degreesToRadians(90) * time_seconds),
            .view = glm.Mat4.createLookAt(glm.Vec3.all(2), glm.Vec3.zero, glm.Vec3.unitZ),
            .proj = glm.Mat4.createPerspective(std.math.degreesToRadians(45), width / height, 0.1, 10),
        };

        try self.uniform_buffers[buffer_index].copy(UniformBufferObject, @ptrCast(&ubo));
    }

    pub fn deinit(self: *Buffers, gc: *const GraphicsContext) void {
        self.deinit_command_buffers(gc);

        gc.dev.destroyDescriptorPool(self.descriptor_pool, null);
        self.allocator.free(self.descriptor_sets);

        for (self.uniform_buffers) |*uniform| uniform.deinit(gc);
        self.allocator.free(self.uniform_buffers);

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
    size: vk.DeviceSize,
    handle: vk.Buffer,
    memory: vk.DeviceMemory,
    data: ?*anyopaque = null,

    fn copy(self: *Buffer, source_type: type, source: []const source_type) !void {
        if (self.data) |data| {
            const dest: [*]source_type = @ptrCast(@alignCast(data));
            @memcpy(dest, source);
        } else {
            return error.NotMapped;
        }
    }

    fn map(self: *Buffer, offset: u64, size: u64, flags: vk.MemoryMapFlags, gc: *const GraphicsContext) !void {
        self.data = try gc.dev.mapMemory(self.memory, offset, size, flags);
    }

    fn unmap(self: *Buffer, gc: *const GraphicsContext) void {
        if (self.data != null) {
            gc.dev.unmapMemory(self.memory);
            self.data = null;
        }
    }

    fn deinit(self: *Buffer, gc: *const GraphicsContext) void {
        self.unmap(gc);

        gc.dev.destroyBuffer(self.handle, null);
        gc.dev.freeMemory(self.memory, null);
    }
};
