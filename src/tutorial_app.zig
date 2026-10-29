const std = @import("std");
const vk = @import("vulkan");

const glfw = @import("glfw.zig");
const buffer = @import("buffer.zig");
const mesh = @import("mesh.zig");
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

        self.vertex_buffer.deinit(self.gc.device);
        self.index_buffer.deinit(self.gc.device);

        self.gc.device.freeMemory(self.buffer_memory, null);

        self.deinitFences();
        self.gpa.free(self.draw_fences);

        self.gc.freeGraphicsCommandBuffers(self.cmd_buf_handles);
        self.gpa.free(self.cmd_buf_proxies);

        self.sc.deinit();
        self.gc.deinit();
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

        return Self{
            .io = io,
            .gpa = gpa,
            .heap = heap,
            .window = window,
            .gc = gc,
            .sc = sc,
            .draw_fences = draw_fences,
            .cmd_buf_handles = cmd_buf_handles,
            .cmd_buf_proxies = cmd_buf_proxies,
            .buffer_memory = memory,
            .vertex_buffer = vertex_buffer,
            .index_buffer = index_buffer,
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

        const memory, const alignment = try Buffer.allocateMemory(
            &.{ vertices_size, indices_size },
            .{ .vertex_buffer = true, .index_buffer = true },
            .{ .device_local = true },
            null,
            gc.instance,
            gc.physical_device,
            gc.device,
        );

        log.debug("Memory alignment should be: 0x{x}", .{alignment});

        const vertex_buffer = try gc.stagingBufferCopyAllocated(
            Vertex,
            &vertices,
            .{ .vertex_buffer = true },
            memory,
            0,
            0,
            copy_cmd_buf,
        );
        errdefer vertex_buffer.deinit(gc.device);

        const index_buffer = try gc.stagingBufferCopyAllocated(
            Index,
            &indices,
            .{ .index_buffer = true },
            memory,
            vertices_size + alignment - (vertices_size % alignment),
            vertices_size + alignment - (vertices_size % alignment),
            copy_cmd_buf,
        );
        errdefer index_buffer.deinit(gc.device);

        try copy_cmd_buf.endCommandBuffer();
        const fence = try gc.submitTransportCommand(copy_cmd_buf.handle);

        return .{
            vertex_buffer,
            index_buffer,
            memory,
            copy_cmd_buf.handle,
            fence,
        };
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

        while (!self.window.shouldClose()) : (self.frame_index += 1) {
            glfw.pollEvents();

            const index = self.frame_index % max_frames_in_flight;

            _ = try self.gc.device.waitForFences(
                &.{self.draw_fences[index]},
                .true,
                std.math.maxInt(u64),
            );

            const image = try self.sc.acquireNextImage(index);

            try self.gc.device.resetFences(&.{self.draw_fences[index]});

            try self.drawFrame(image);
            try self.submitFrame(image.render_semaphore, index);

            const present_state = try self.sc.present(self.gc.present_queue);
            if (present_state == .suboptimal) {
                try self.sc.recreate(getFramebufferExtent(self.window));
            }
        }
    }

    fn drawFrame(self: *Self, image: swapchain.SwapImage) !void {
        const cmd_proxy = self.cmd_buf_proxies[self.frame_index % max_frames_in_flight];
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
            .load_op = .dont_care,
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
