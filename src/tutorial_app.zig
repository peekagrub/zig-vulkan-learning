const std = @import("std");
const vk = @import("vulkan");

const glfw = @import("glfw.zig");
const buffer = @import("buffer.zig");
const mesh = @import("mesh.zig");
const ub = @import("uniform_buffer.zig");
const swapchain = @import("swapchain.zig");
const graphics_context = @import("graphics_context.zig");

const Buffer = buffer.Buffer;
const Swapchain = swapchain.Swapchain;
const GraphicsContext = graphics_context.GraphicsContext;

const Vertex = mesh.Vertex;
const Index = mesh.Index;

const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

const log = std.log.scoped(.app);

pub const max_frames_in_flight = 2;
const vertices = [_]Vertex{
    .{ .pos = .{ 0.5, -0.5 }, .color = .{ 1, 1, 1 } },
    .{ .pos = .{ 0.5, 0.5 }, .color = .{ 0, 0, 1 } },
    .{ .pos = .{ -0.5, -0.5 }, .color = .{ 0, 1, 0 } },
    .{ .pos = .{ -0.5, 0.5 }, .color = .{ 1, 0, 0 } },
};

const indices = [_]Index{
    0, 1, 2,
    3, 2, 1,
};

pub const TutorialApp = struct {
    const Self = @This();

    io: Io,
    gpa: Allocator,
    heap: *ArenaAllocator,

    window: *glfw.Window,

    gc: GraphicsContext,
    sc: Swapchain,

    frame_index: u64 = 0,
    draw_fences: []vk.Fence,

    cmd_buf_handles: []vk.CommandBuffer,
    cmd_buf_proxies: []vk.CommandBufferProxy,

    buffer_memory: vk.DeviceMemory,
    vertex_buffer: Buffer,
    index_buffer: Buffer,

    uniform_device_memory: vk.DeviceMemory,
    projection_memory: []*ub.ProjectionMatrices,
    time_memory: []*ub.Time,
    uniform_buffers: []Buffer,

    pub fn init(gpa: Allocator, heap: *ArenaAllocator, io: Io) !Self {
        return initInner(gpa, heap, io) catch |err| {
            log.err("Failed to init the app. Error: {s}", .{@errorName(err)});
            return err;
        };
    }

    pub fn run(self: *Self) !void {
        self.runInner() catch |err| {
            log.err("Problem while running the app. Error: {s}", .{@errorName(err)});
            return err;
        };
    }

    pub fn deinit(self: *const Self) void {
        self.gc.device.deviceWaitIdle() catch {};

        for (self.uniform_buffers) |buf| {
            buf.deinit(self.gc.device);
        }
        self.gpa.free(self.uniform_buffers);
        self.gpa.free(self.projection_memory);
        self.gpa.free(self.time_memory);
        self.gc.device.freeMemory(self.uniform_device_memory, null);

        self.vertex_buffer.deinit(self.gc.device);
        self.index_buffer.deinit(self.gc.device);

        self.gc.device.freeMemory(self.buffer_memory, null);

        self.deinitFences();
        self.gpa.free(self.draw_fences);

        self.gc.freeGraphicsCommandBuffers(self.cmd_buf_handles);
        self.gpa.free(self.cmd_buf_proxies);

        self.sc.deinit();
        self.gc.deinit();

        self.heap.deinit();
        self.gpa.destroy(self.heap);

        self.deinitGlfw();
    }

    pub fn getFramebufferExtent(window: *glfw.Window) vk.Extent2D {
        const width, const height = window.getFramebufferSize();

        return .{
            .width = @intCast(width),
            .height = @intCast(height),
        };
    }

    fn initInner(gpa: Allocator, heap: *ArenaAllocator, io: Io) !Self {
        const window = try initGlfw();

        var gc = try GraphicsContext.init(window, gpa, heap.allocator(), io);
        errdefer gc.deinit();

        // zig fmt: off
        const vertex_buffer, 
        const index_buffer, 
        const memory, 
        const cmd_buf, 
        const fence = 
        // zig fmt: on
            try createDataBuffers(&gc);

        const uniform_buffers, const uniform_memory, const projection_data, const time_data = try createUniformBuffers(&gc, gpa);

        try gc.allocDescriptorSets(max_frames_in_flight);
        gc.updateUniformDescriptors(uniform_buffers[0..max_frames_in_flight], 0);
        gc.updateUniformDescriptors(uniform_buffers[max_frames_in_flight..], 1);

        const cmd_buf_handles, const cmd_buf_proxies =
            try allocCommandBuffers(&gc, gc.device.wrapper, gpa);

        const draw_fences = try allocDrawFences(&gc.device, gpa);

        var sc = try Swapchain.init(
            getFramebufferExtent(window),
            &gc,
            gpa,
            heap.allocator(),
        );
        errdefer sc.deinit();

        try gc.releaseTransportCommand(cmd_buf, fence);

        const own_heap = try gpa.create(ArenaAllocator);
        errdefer gpa.destroy(own_heap);

        own_heap.* = .init(heap.allocator());

        return Self{
            .io = io,
            .gpa = gpa,
            .heap = own_heap,
            .window = window,
            .gc = gc,
            .sc = sc,
            .draw_fences = draw_fences,
            .cmd_buf_handles = cmd_buf_handles,
            .cmd_buf_proxies = cmd_buf_proxies,
            .buffer_memory = memory,
            .vertex_buffer = vertex_buffer,
            .index_buffer = index_buffer,
            .uniform_device_memory = uniform_memory,
            .projection_memory = projection_data,
            .time_memory = time_data,
            .uniform_buffers = uniform_buffers,
        };
    }

    fn initGlfw() !*glfw.Window {
        glfw.init() catch |err| {
            glfwErrorLog(err, true, "glfwInit error: {s} with description: {s}");
            return err;
        };
        errdefer glfw.terminate();

        if (!glfw.vulkanSupported()) {
            const err = glfw.Error.APIUnavailable;
            glfwErrorLog(err, false, "glfwVulkanSupported error: {s}");
        }

        glfw.windowHint(.client_api, .no_api);
        glfw.windowHint(.resizable, false);

        return glfw.Window.create(800, 600, "Vulkan App", null, null) catch |err| {
            glfwErrorLog(err, true, "glfwCreateWindow error: {s} with description: {s}");
            return err;
        };
    }

    fn allocCommandBuffers(
        gc: *const GraphicsContext,
        wrapper: *const vk.CommandBufferProxy.Wrapper,
        allocator: Allocator,
    ) !struct { []vk.CommandBuffer, []vk.CommandBufferProxy } {
        const handles = try gc.allocGraphicsCommandBuffers(max_frames_in_flight);
        errdefer gc.freeGraphicsCommandBuffers(handles);

        const proxies = try allocator.alloc(vk.CommandBufferProxy, max_frames_in_flight);
        errdefer allocator.free(proxies);

        for (proxies, handles) |*proxy, handle| {
            proxy.* = .init(handle, wrapper);
        }

        return .{ handles, proxies };
    }

    fn createDataBuffers(gc: *GraphicsContext) !struct { Buffer, Buffer, vk.DeviceMemory, vk.CommandBuffer, vk.Fence } {
        const copy_cmd_buf = try gc.obtainTransportCommand();

        try copy_cmd_buf.beginCommandBuffer(&vk.CommandBufferBeginInfo{ .flags = .{
            .one_time_submit = true,
        } });

        const vertices_size = @sizeOf(Vertex) * vertices.len;
        const indices_size = @sizeOf(Index) * indices.len;

        log.debug("creating vertex buffer of size 0x{x} for {} vertices", .{ vertices_size, vertices.len });
        log.debug("creating index buffer of size 0x{x} for {} indices", .{ indices_size, indices.len });

        const data_buffers, const memory = try gc.stagingBufferInitCopyMultiple(.{
            .{ Vertex, &vertices, vk.BufferUsageFlags{ .vertex_buffer = true } },
            .{ Index, &indices, vk.BufferUsageFlags{ .index_buffer = true } },
        }, .{ .device_local = true }, copy_cmd_buf);

        try copy_cmd_buf.endCommandBuffer();
        const fence = try gc.submitTransportCommand(copy_cmd_buf.handle);

        return .{
            data_buffers[0],
            data_buffers[1],
            memory,
            copy_cmd_buf.handle,
            fence,
        };
    }

    fn createUniformBuffers(
        gc: *GraphicsContext,
        allocator: Allocator,
    ) !struct {
        []buffer.Buffer,
        vk.DeviceMemory,
        []*ub.ProjectionMatrices,
        []*ub.Time,
    } {
        const uniform_buffers = try allocator.alloc(buffer.Buffer, max_frames_in_flight * 2);
        errdefer allocator.free(uniform_buffers);

        const projection_matrix_data = try allocator.alloc(*ub.ProjectionMatrices, max_frames_in_flight);
        errdefer allocator.free(projection_matrix_data);

        const time_data = try allocator.alloc(*ub.Time, max_frames_in_flight);
        errdefer allocator.free(time_data);

        const tuple_fields: [max_frames_in_flight * 2]type = @splat(@Tuple(&.{ vk.DeviceSize, vk.BufferUsageFlags }));
        const Tuple = @Tuple(&tuple_fields);

        comptime var tuple: Tuple = undefined;
        inline for (&tuple, 0..) |*field, i| {
            if (i < max_frames_in_flight) {
                field.* = .{ @sizeOf(ub.ProjectionMatrices), vk.BufferUsageFlags{ .uniform_buffer = true } };
            } else {
                field.* = .{ @sizeOf(ub.Time), vk.BufferUsageFlags{ .uniform_buffer = true } };
            }
        }

        const aligned_sizes, const buffers, const uniform_memory = try gc.bufferInitMultiple(
            tuple,
            .{ .host_visible = true, .host_coherent = true },
        );

        @memcpy(uniform_buffers, &buffers);

        const data: [*]u8 = @ptrCast(@alignCast(try gc.device.mapMemory2(&vk.MemoryMapInfo{
            .memory = uniform_memory,
            .offset = 0,
            .size = (@sizeOf(ub.ProjectionMatrices) + @sizeOf(ub.Time)) * max_frames_in_flight,
        })));
        projection_matrix_data[0] = @ptrCast(@alignCast(data));
        projection_matrix_data[1] = @ptrCast(@alignCast(data + aligned_sizes[0]));

        time_data[0] = @ptrCast(@alignCast(data + aligned_sizes[0] + aligned_sizes[1]));
        time_data[1] = @ptrCast(@alignCast(data + aligned_sizes[0] + aligned_sizes[1] + aligned_sizes[2]));

        return .{ uniform_buffers, uniform_memory, projection_matrix_data, time_data };
    }

    fn allocDrawFences(device: *const vk.DeviceProxy, allocator: Allocator) ![]vk.Fence {
        const fences = try allocator.alloc(vk.Fence, max_frames_in_flight);
        errdefer allocator.free(fences);

        var i: usize = 0;
        errdefer {
            for (fences[0..i]) |fence| {
                device.destroyFence(fence, null);
            }
        }

        for (fences) |*fence| {
            fence.* = try device.createFence(&vk.FenceCreateInfo{ .flags = .{ .signaled = true } }, null);
            i += 1;
        }

        return fences;
    }

    fn runInner(self: *Self) !void {
        log.debug("Beginning rendering", .{});

        while (!self.window.shouldClose()) {
            glfw.pollEvents();

            const index = self.frame_index % max_frames_in_flight;

            _ = try self.gc.device.waitForFences(
                &.{self.draw_fences[index]},
                .true,
                std.math.maxInt(u64),
            );

            const image = self.sc.acquireNextImage(index) catch |err| {
                if (err == error.OutOfDateKHR) {
                    try self.sc.recreate(getFramebufferExtent(self.window));

                    for (self.projection_memory) |ubd| {
                        ubd.update(
                            @floatFromInt(self.sc.swapchain_extent.height),
                            @floatFromInt(self.sc.swapchain_extent.height),
                        );
                    }
                    continue;
                } else return err;
            };

            defer self.frame_index += 1;

            try self.gc.device.resetFences(&.{self.draw_fences[index]});
            try self.drawFrame(image, index);

            self.time_memory[index].* = 0;

            try self.submitFrame(image.render_semaphore, index);

            const present_state = try self.sc.present(self.gc.present_queue);
            if (present_state == .suboptimal) {
                try self.sc.recreate(getFramebufferExtent(self.window));

                for (self.projection_memory) |ubd| {
                    ubd.update(
                        @floatFromInt(self.sc.swapchain_extent.height),
                        @floatFromInt(self.sc.swapchain_extent.height),
                    );
                }
            }
        }
    }

    fn drawFrame(self: *Self, image: swapchain.SwapImage, index: u64) !void {
        const cmd_proxy = self.cmd_buf_proxies[index];
        try cmd_proxy.beginCommandBuffer(&vk.CommandBufferBeginInfo{});

        self.gc.transitionImageLayout(
            cmd_proxy,
            image.image,
            .undefined,
            .color_attachment_optimal,
            .{ .color_attachment_output = true },
            .{},
            .{ .color_attachment_output = true },
            .{ .color_attachment_write = true },
            .{ .color = true },
            1,
            0,
        );

        const color_attachment = vk.RenderingAttachmentInfo{
            .image_view = image.image_view,
            .image_layout = .color_attachment_optimal,
            .resolve_mode = .{},
            .resolve_image_view = .null,
            .resolve_image_layout = .undefined,
            .load_op = .clear,
            .store_op = .store,
            .clear_value = .{ .color = .{ .float_32 = .{ 0, 0, 0, 0 } } },
        };

        const render_info = vk.RenderingInfo{
            .render_area = .{
                .offset = .{ .x = 0, .y = 0 },
                .extent = self.sc.swapchain_extent,
            },
            .layer_count = 1,
            .view_mask = 0,
            .color_attachment_count = 1,
            .p_color_attachments = &.{color_attachment},
        };

        {
            cmd_proxy.beginRendering(&render_info);
            defer cmd_proxy.endRendering();

            cmd_proxy.bindPipeline(.graphics, self.gc.pipeline);
            cmd_proxy.setViewport(0, &.{vk.Viewport{
                .x = 0,
                .y = 0,
                .width = @floatFromInt(self.sc.swapchain_extent.width),
                .height = @floatFromInt(self.sc.swapchain_extent.height),
                .min_depth = 0,
                .max_depth = 1,
            }});
            cmd_proxy.setScissor(0, &.{vk.Rect2D{
                .offset = .{ .x = 0, .y = 0 },
                .extent = self.sc.swapchain_extent,
            }});
            cmd_proxy.bindVertexBuffers(0, &.{self.vertex_buffer.handle}, &.{0});
            cmd_proxy.bindIndexBuffer(self.index_buffer.handle, 0, .uint16);
            cmd_proxy.bindDescriptorSets2(&vk.BindDescriptorSetsInfo{
                .stage_flags = .{ .vertex = true },
                .layout = self.gc.pipeline_layout,
                .first_set = 0,
                .descriptor_set_count = 1,
                .p_descriptor_sets = &.{self.gc.descriptor_sets[index]},
            });

            cmd_proxy.drawIndexed(indices.len, 1, 0, 0, 0);
        }

        self.gc.transitionImageLayout(
            cmd_proxy,
            image.image,
            .color_attachment_optimal,
            .present_src_khr,
            .{ .color_attachment_output = true },
            .{ .color_attachment_write = true },
            .{ .color_attachment_output = true },
            .{},
            .{ .color = true },
            1,
            0,
        );

        try cmd_proxy.endCommandBuffer();
    }

    fn submitFrame(self: *const Self, semaphore: vk.Semaphore, index: usize) !void {
        const command_buffer_info = vk.CommandBufferSubmitInfo{
            .command_buffer = self.cmd_buf_handles[index],
            .device_mask = 1,
        };
        const wait_semaphore_info = vk.SemaphoreSubmitInfo{
            .semaphore = self.sc.present_complete_semaphores[index],
            .value = 1,
            .stage_mask = .{ .color_attachment_output = true },
            .device_index = 1,
        };
        const signal_semaphore_info = vk.SemaphoreSubmitInfo{
            .semaphore = semaphore,
            .value = 1,
            .stage_mask = .{ .color_attachment_output = true },
            .device_index = 1,
        };

        try self.gc.submitGraphicsQueue(
            command_buffer_info,
            wait_semaphore_info,
            signal_semaphore_info,
            self.draw_fences[index],
        );
    }

    fn deinitFences(self: *const Self) void {
        for (self.draw_fences) |fence| {
            self.gc.device.destroyFence(fence, null);
        }
    }

    fn deinitGlfw(self: *const Self) void {
        self.window.destroy();
        glfw.terminate();
    }
};

fn glfwErrorLog(err: glfw.Error, comptime include_desc: bool, comptime format: []const u8) void {
    if (include_desc) {
        var desc: ?[:0]const u8 = undefined;
        glfw.maybeErrorString(&desc) catch {};

        log.err(
            format,
            .{ @errorName(err), if (desc) |s| s else "" },
        );
    } else {
        log.err(
            format,
            .{@errorName(err)},
        );
    }
}
