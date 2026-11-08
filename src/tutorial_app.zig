const std = @import("std");

const vk = @import("vulkan");
const obj = @import("obj");
const stbi = @import("stb_image");
const glm = @import("glm").as(f32, .Vulkan);

const glfw = @import("glfw.zig");
const util = @import("util.zig");
const mesh_zig = @import("mesh.zig");
const img = @import("image.zig");
const buffer = @import("buffer.zig");
const ub = @import("uniform_buffer.zig");
const swapchain = @import("swapchain.zig");
const graphics_context = @import("graphics_context.zig");

const BufferInitMultipleInfo = graphics_context.BufferInitMultipleInfo;
const StagingBufferCopyMultipleInfo = graphics_context.StagingBufferCopyMultipleInfo;
const LayoutTransitionInfo = graphics_context.LayoutTransitionInfo;

const Buffer = buffer.Buffer;
const Swapchain = swapchain.Swapchain;
const GraphicsContext = graphics_context.GraphicsContext;

const Vertex = mesh_zig.Vertex;
const Instance = mesh_zig.Instance;
const Index = mesh_zig.Index;

const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

const log = std.log.scoped(.app);

pub const max_frames_in_flight = 2;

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

    primary_cmd_bufs: []vk.CommandBuffer,
    secondary_cmd_bufs: []vk.CommandBuffer,
    cmd_buf_proxies: []vk.CommandBufferProxy,

    texture: img.Image,
    texture_view: vk.ImageView,
    sampler: vk.Sampler,

    instance_count: u32,
    index_count: u32,

    data_memory: vk.DeviceMemory,
    vertex_buffer: Buffer,
    instance_buffer: Buffer,
    index_buffer: Buffer,

    uniform_device_memory: vk.DeviceMemory,
    uniform_offsets: []vk.DeviceSize,
    projection_offsets: []vk.DeviceSize,
    time_offsets: []vk.DeviceSize,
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
        self.gpa.free(self.uniform_offsets);
        self.gc.device.freeMemory(self.uniform_device_memory, null);

        self.vertex_buffer.deinit(self.gc.device);
        self.instance_buffer.deinit(self.gc.device);
        self.index_buffer.deinit(self.gc.device);

        self.gc.device.destroySampler(self.sampler, null);
        self.gc.device.destroyImageView(self.texture_view, null);
        self.texture.deinit(self.gc.device);

        self.gc.device.freeMemory(self.data_memory, null);

        self.deinitFences();
        self.gpa.free(self.draw_fences);

        self.gc.freeGraphicsCommandBuffers(self.primary_cmd_bufs);
        self.gc.freeGraphicsCommandBuffers(self.secondary_cmd_bufs);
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
        const own_heap = try gpa.create(ArenaAllocator);
        errdefer gpa.destroy(own_heap);
        defer _ = own_heap.reset(.free_all);

        own_heap.* = .init(heap.allocator());

        const window = try initGlfw();

        var gc = try GraphicsContext.init(window, gpa, heap.allocator(), io);
        errdefer gc.deinit();

        const texture, const texture_view, const sampler, const tex_cmd_buf, const tex_fence = try createTextureResources(
            &gc,
            own_heap.allocator(),
        );

        var sc = try Swapchain.init(
            getFramebufferExtent(window),
            &gc,
            gpa,
            heap.allocator(),
        );
        errdefer sc.deinit();

        const uniform_buffers, const uniform_memory, const uniform_offsets = try createUniformBuffers(
            &gc,
            sc.swapchain_extent,
            gpa,
        );

        try gc.allocDescriptorSets(max_frames_in_flight);

        var buf_infos: [max_frames_in_flight * 2]vk.DescriptorBufferInfo = undefined;
        for (uniform_buffers, &buf_infos) |buf, *buf_info| {
            buf_info.* = .{ .buffer = buf.handle, .offset = 0, .range = buf.size };
        }

        log.debug("Image info: {any}", .{.{
            .sampler = sampler,
            .image_view = texture_view,
            .image_layout = .shader_read_only_optimal,
        }});

        gc.updateDescriptorsTuple(.{
            .{ 0, .uniform_buffer, buf_infos },
            .{ 1, .uniform_buffer, buf_infos[max_frames_in_flight..] },
            .{ 2, .combined_image_sampler, .{
                .sampler = sampler,
                .image_view = texture_view,
                .image_layout = .shader_read_only_optimal,
            } },
        }, max_frames_in_flight);

        const primary_cmd_bufs, const secondary_cmd_bufs, const cmd_proxies =
            try allocCommandBuffers(&gc, gc.device.wrapper, gpa);
        const secondary_cmd_proxies = cmd_proxies[max_frames_in_flight..];

        const draw_fences = try allocDrawFences(&gc.device, gpa);

        const instances = try createInstanceData(own_heap.allocator(), io);
        const vertices, const indices = try loadModelData(own_heap.allocator(), io);

        try gc.releaseTransportCommand(tex_cmd_buf, tex_fence);

        // zig fmt: off
        const data_buffers, 
        const data_memory, 
        const buf_cmd_buf, 
        const buf_fence = 
        // zig fmt: on
            try createDataBuffers(&gc, vertices, instances, indices);

        try recordSecondaryCommandBuffer(
            secondary_cmd_proxies,
            data_buffers[0].handle,
            data_buffers[1].handle,
            data_buffers[2].handle,
            @intCast(indices.len),
            @intCast(instances.len),
            gc.graphics_pipeline,
            gc.graphics_pipeline_layout,
            sc.surface_format.format,
            sc.depth_format,
            sc.sample_count,
            gc.descriptor_sets,
        );

        try gc.releaseTransportCommand(buf_cmd_buf, buf_fence);

        return Self{
            .io = io,
            .gpa = gpa,
            .heap = own_heap,
            .window = window,
            .gc = gc,
            .sc = sc,
            .draw_fences = draw_fences,
            .primary_cmd_bufs = primary_cmd_bufs,
            .secondary_cmd_bufs = secondary_cmd_bufs,
            .cmd_buf_proxies = cmd_proxies,
            .instance_count = @intCast(instances.len),
            .index_count = @intCast(indices.len),
            .texture = texture,
            .texture_view = texture_view,
            .sampler = sampler,
            .data_memory = data_memory,
            .vertex_buffer = data_buffers[0],
            .instance_buffer = data_buffers[1],
            .index_buffer = data_buffers[2],
            .uniform_device_memory = uniform_memory,
            .uniform_offsets = uniform_offsets,
            .projection_offsets = uniform_offsets[0..max_frames_in_flight],
            .time_offsets = uniform_offsets[max_frames_in_flight..],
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
        glfw.windowHint(.resizable, true);

        return glfw.Window.create(800, 600, "Vulkan App", null, null) catch |err| {
            glfwErrorLog(err, true, "glfwCreateWindow error: {s} with description: {s}");
            return err;
        };
    }

    fn allocCommandBuffers(
        gc: *const GraphicsContext,
        wrapper: *const vk.CommandBufferProxy.Wrapper,
        allocator: Allocator,
    ) !struct { []vk.CommandBuffer, []vk.CommandBuffer, []vk.CommandBufferProxy } {
        const primary_handles = try gc.allocGraphicsCommandBuffers(max_frames_in_flight, .primary);
        errdefer gc.freeGraphicsCommandBuffers(primary_handles);

        const secondary_handles = try gc.allocGraphicsCommandBuffers(max_frames_in_flight, .secondary);
        errdefer gc.freeGraphicsCommandBuffers(secondary_handles);

        const proxies = try allocator.alloc(vk.CommandBufferProxy, max_frames_in_flight * 2);
        errdefer allocator.free(proxies);

        for (proxies[0..max_frames_in_flight], primary_handles) |*proxy, handle| {
            proxy.* = .init(handle, wrapper);
        }

        for (proxies[max_frames_in_flight..], secondary_handles) |*proxy, handle| {
            proxy.* = .init(handle, wrapper);
        }

        return .{ primary_handles, secondary_handles, proxies };
    }

    fn createInstanceData(allocator: Allocator, io: Io) ![]Instance {
        var buf: [64 / 8]u8 = undefined;
        io.random(&buf);

        const seed: *align(1) u64 = @ptrCast(@alignCast(&buf));

        var random_gen = std.Random.DefaultPrng.init(seed.*);
        const random = random_gen.random();

        const instance_count = random.intRangeAtMost(u32, 2, 5);
        const instances = try allocator.alloc(Instance, instance_count);

        for (instances) |*instance| {
            const x = (random.float(f32) - 0.5) * 3;
            const y = (random.float(f32) - 0.5) * 3;
            const z = (random.float(f32) - 0.5) * 3;
            instance.* = .{
                .pos = .{ x, y, z },
                .axis = glm.Vec3.new(random.float(f32), random.float(f32), random.float(f32)).normalize(),
                .angle = std.math.degreesToRadians((random.float(f32) * 2 - 1) * 180),
                .scale = random.float(f32) / 2 + 0.5,
            };
        }

        return instances;
    }

    fn loadModelData(allocator: Allocator, io: Io) !struct { []Vertex, []Index } {
        const model_path = "./models/viking_room.obj";

        var model = blk: {
            const model_file = try Io.Dir.openFile(Io.Dir.cwd(), io, model_path, .{ .mode = .read_only, .allow_directory = false });
            defer model_file.close(io);

            const model_file_stat = try model_file.stat(io);

            var model_mmap = try model_file.createMemoryMap(io, .{
                .len = model_file_stat.size,
                .protection = .{ .read = true, .write = false },
            });
            defer model_mmap.destroy(io);

            try model_mmap.read(io);

            break :blk try obj.parseObj(allocator, model_mmap.memory);
        };
        defer model.deinit(allocator);

        var unique_vertices = std.ArrayHashMapUnmanaged(Vertex, Index, HashVertexContex, true).empty;
        defer unique_vertices.deinit(allocator);

        try unique_vertices.ensureTotalCapacity(allocator, model.vertices.len >> 2);

        var indices = std.ArrayListUnmanaged(Index).empty;
        errdefer indices.deinit(allocator);

        for (model.meshes) |mesh| {
            for (mesh.indices) |index| {
                const vertex = Vertex{
                    .pos = .{
                        model.vertices[3 * index.vertex.? + 0],
                        model.vertices[3 * index.vertex.? + 1],
                        model.vertices[3 * index.vertex.? + 2],
                    },
                    .tex_coord = .{
                        model.tex_coords[2 * index.tex_coord.? + 0],
                        model.tex_coords[2 * index.tex_coord.? + 1],
                    },
                    .color = .{ 1, 1, 1 },
                };

                const indices_size: u32 = @intCast(unique_vertices.count());
                const result = unique_vertices.getOrPutAssumeCapacity(vertex);
                if (!result.found_existing) {
                    result.value_ptr.* = indices_size;
                }
                try indices.append(allocator, result.value_ptr.*);
            }
        }

        var vertices = std.ArrayListUnmanaged(Vertex).empty;
        errdefer vertices.deinit(allocator);

        try vertices.appendSlice(allocator, unique_vertices.keys());

        return .{ vertices.items, indices.items };
    }

    fn createDataBuffers(
        gc: *GraphicsContext,
        vertices: []Vertex,
        instances: []Instance,
        indices: []Index,
    ) !struct { [3]Buffer, vk.DeviceMemory, vk.CommandBuffer, vk.Fence } {
        const copy_cmd_buf = try gc.obtainTransportCommand();

        try copy_cmd_buf.beginCommandBuffer(&vk.CommandBufferBeginInfo{ .flags = .{
            .one_time_submit = true,
        } });

        const vertices_size = @sizeOf(Vertex) * vertices.len;
        const indices_size = @sizeOf(Index) * indices.len;

        log.debug("creating vertex buffer of size 0x{x} for {} vertices", .{ vertices_size, vertices.len });
        log.debug("creating index buffer of size 0x{x} for {} indices", .{ indices_size, indices.len });

        const data_buffers, const data_memory = try gc.stagingBufferInitCopyMultiple(.{
            .{ vertices, vk.BufferUsageFlags{ .vertex_buffer = true } },
            .{ instances, vk.BufferUsageFlags{ .vertex_buffer = true } },
            .{ indices, vk.BufferUsageFlags{ .index_buffer = true } },
        }, .{ .device_local = true }, copy_cmd_buf);

        try copy_cmd_buf.endCommandBuffer();
        const fence = try gc.submitTransportCommand(copy_cmd_buf.handle);

        return .{
            data_buffers,
            data_memory,
            copy_cmd_buf.handle,
            fence,
        };
    }

    fn createUniformBuffers(
        gc: *GraphicsContext,
        swapchain_extent: vk.Extent2D,
        allocator: Allocator,
    ) !struct {
        []buffer.Buffer,
        vk.DeviceMemory,
        []vk.DeviceSize,
    } {
        const uniform_buffers = try allocator.alloc(buffer.Buffer, max_frames_in_flight * 2);
        errdefer allocator.free(uniform_buffers);

        const address_offsets = try allocator.alloc(vk.DeviceSize, max_frames_in_flight * 2);
        errdefer allocator.free(address_offsets);

        const tuple_fields: [max_frames_in_flight * 2]type = @splat(BufferInitMultipleInfo);
        const Infos = @Tuple(&tuple_fields);

        comptime var infos: Infos = undefined;
        inline for (&infos, 0..) |*field, i| {
            if (i < max_frames_in_flight) {
                field.* = .{ @sizeOf(ub.ProjectionMatrices), vk.BufferUsageFlags{ .uniform_buffer = true } };
            } else {
                field.* = .{ @sizeOf(ub.Time), vk.BufferUsageFlags{ .uniform_buffer = true } };
            }
        }

        const aligned_sizes, const buffers, const uniform_memory = try gc.bufferInitMultiple(
            infos,
            .{ .host_visible = true, .host_coherent = true },
        );

        @memcpy(uniform_buffers, &buffers);

        var running_offset: vk.DeviceSize = 0;

        for (address_offsets, aligned_sizes) |*offset, size| {
            offset.* = running_offset;
            running_offset += size;
        }

        const data: [*]u8 = @ptrCast(@alignCast(try gc.device.mapMemory2(&vk.MemoryMapInfo{
            .memory = uniform_memory,
            .offset = 0,
            .size = vk.WHOLE_SIZE,
        })));

        for (address_offsets[0..max_frames_in_flight]) |offset| {
            const projection_matrices: *ub.ProjectionMatrices = @ptrCast(@alignCast(
                data + offset,
            ));
            projection_matrices.update(swapchain_extent);
        }

        for (address_offsets[max_frames_in_flight..]) |offset| {
            const time: *ub.Time = @ptrCast(@alignCast(data + offset));
            time.* = 0;
        }

        gc.device.unmapMemory(uniform_memory);

        return .{
            uniform_buffers,
            uniform_memory,
            address_offsets,
        };
    }

    fn createTextureResources(gc: *GraphicsContext, allocator: Allocator) !struct {
        img.Image,
        vk.ImageView,
        vk.Sampler,
        vk.CommandBuffer,
        vk.Fence,
    } {
        _ = allocator; // autofix
        var tex_width: c_int = undefined;
        var tex_height: c_int = undefined;
        var tex_channels: c_int = undefined;

        const texture_path = "./textures/viking_room.png";

        const pixels: ?[*]stbi.stbi_uc = stbi.stbi_load(
            texture_path,
            &tex_width,
            &tex_height,
            &tex_channels,
            stbi.STBI_rgb_alpha,
        );
        defer (stbi.stbi_image_free(pixels));
        if (pixels == null) {
            log.err("Image failed with reason: '{s}'", .{stbi.stbi_failure_reason()});
            return error.ImageLoadFailed;
        }

        const img_width: u32 = @intCast(tex_width);
        const img_height: u32 = @intCast(tex_height);

        const image_size: vk.DeviceSize = img_width * img_height * stbi.STBI_rgb_alpha;

        const mimpap_levels = @as(u32, @intFromFloat(@floor(@log2(@as(f32, @floatFromInt(@max(tex_width, tex_height))))))) + 1;

        const copy_cmd_buf = try gc.obtainTransportCommand();

        try copy_cmd_buf.beginCommandBuffer(&vk.CommandBufferBeginInfo{ .flags = .{
            .one_time_submit = true,
        } });

        const image = try gc.stagingImageInit(
            pixels.?[0..image_size],
            .{ .width = img_width, .height = img_height, .depth = 1 },
            mimpap_levels,
            .r8g8b8a8_srgb,
            .optimal,
            .{ .transfer_dst = true, .transfer_src = true, .sampled = true },
            .{ .device_local = true },
            copy_cmd_buf,
        );
        gc.transitionImageLayout(copy_cmd_buf, .{
            image.handle,
            .transfer_dst_optimal,
            .transfer_dst_optimal,
            .{ .copy = true },
            .{ .transfer_write = true },
            .{ .blit = true },
            .{ .transfer_write = true },
            .{ .color = true },
            mimpap_levels,
            0,
        });

        try gc.generateMipmaps(
            copy_cmd_buf,
            image.handle,
            .r8g8b8a8_srgb,
            @intCast(img_width),
            @intCast(img_height),
            mimpap_levels,
        );

        gc.transitionImageLayouts(copy_cmd_buf, .{ LayoutTransitionInfo{
            image.handle,
            .transfer_src_optimal,
            .shader_read_only_optimal,
            .{ .blit = true },
            .{ .transfer_read = true },
            .{ .fragment_shader = true },
            .{ .shader_sampled_read = true },
            .{ .color = true },
            mimpap_levels - 1,
            0,
        }, LayoutTransitionInfo{
            image.handle,
            .transfer_dst_optimal,
            .shader_read_only_optimal,
            .{ .blit = true },
            .{ .transfer_write = true },
            .{ .fragment_shader = true },
            .{ .shader_sampled_read = true },
            .{ .color = true },
            1,
            mimpap_levels - 1,
        } });
        errdefer image.deinit(gc.device);

        try copy_cmd_buf.endCommandBuffer();
        const fence = try gc.submitTransportCommand(copy_cmd_buf.handle);

        const image_view = try gc.device.createImageView(&vk.ImageViewCreateInfo{
            .image = image.handle,
            .view_type = .@"2d",
            .format = .r8g8b8a8_srgb,
            .components = .{
                .r = .identity,
                .g = .identity,
                .b = .identity,
                .a = .identity,
            },
            .subresource_range = .{
                .aspect_mask = .{ .color = true },
                .base_mip_level = 0,
                .level_count = mimpap_levels,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        }, null);
        errdefer gc.device.destroyImageView(image_view, null);

        const properties = gc.instance.getPhysicalDeviceProperties(gc.physical_device);

        const sampler = try gc.device.createSampler(&vk.SamplerCreateInfo{
            .mag_filter = .linear,
            .min_filter = .linear,
            .mipmap_mode = .linear,
            .address_mode_u = .repeat,
            .address_mode_v = .repeat,
            .address_mode_w = .repeat,
            .mip_lod_bias = 0,
            .anisotropy_enable = .fromBool(gc.has_anisotropy),
            .max_anisotropy = if (gc.has_anisotropy) properties.limits.max_sampler_anisotropy else 1,
            .compare_enable = .false,
            .compare_op = .never,
            .min_lod = 0,
            .max_lod = vk.LOD_CLAMP_NONE,
            .border_color = .int_opaque_black,
            .unnormalized_coordinates = .false,
        }, null);
        errdefer gc.device.destroySampler(sampler, null);

        return .{
            image,
            image_view,
            sampler,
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

        const start_time = Io.Clock.Timestamp.now(self.io, .real);

        while (!self.window.shouldClose()) {
            @branchHint(.likely);

            _ = self.heap.reset(.retain_capacity);
            glfw.pollEvents();

            const time = start_time.untilNow(self.io);
            const time_seconds: f32 = @as(f32, @floatFromInt(time.raw.toNanoseconds())) / std.time.ns_per_s;

            const index = self.frame_index % max_frames_in_flight;

            _ = try self.gc.device.waitForFences(
                &.{self.draw_fences[index]},
                .true,
                std.math.maxInt(u64),
            );

            const image = self.sc.acquireNextImage(index) catch |err| {
                if (err == error.OutOfDateKHR) {
                    try self.sc.recreate(getFramebufferExtent(self.window), self.gc.present_queue);

                    try self.updateProjectionBuffers();
                    continue;
                } else return err;
            };

            defer self.frame_index += 1;

            try self.gc.device.resetFences(&.{self.draw_fences[index]});
            try self.drawFrame(image, index);

            try self.updateTime(time_seconds, index);

            try self.submitFrame(image.render_semaphore, index);

            const present_state = try self.sc.present(self.gc.present_queue);
            if (present_state == .suboptimal) {
                try self.sc.recreate(getFramebufferExtent(self.window), self.gc.present_queue);

                try self.updateProjectionBuffers();
            }
        }
    }

    fn updateTime(self: *Self, time_seconds: f32, index: u64) !void {
        const data = try self.gc.device.mapMemory(
            self.uniform_device_memory,
            self.time_offsets[index],
            @sizeOf(ub.Time),
            .{},
        );

        const time: *ub.Time = @ptrCast(@alignCast(data));
        time.* = time_seconds;

        self.gc.device.unmapMemory(self.uniform_device_memory);
    }

    fn updateProjectionBuffers(self: *Self) !void {
        const data = try self.gc.device.mapMemory(
            self.uniform_device_memory,
            self.projection_offsets[0],
            self.projection_offsets[self.projection_offsets.len - 1] + @sizeOf(ub.ProjectionMatrices),
            .{},
        );

        const bytes: [*]u8 = @ptrCast(@alignCast(data));

        for (self.projection_offsets) |offset| {
            const projection_matrices: *ub.ProjectionMatrices = @ptrCast(@alignCast(
                bytes + offset - self.projection_offsets[0],
            ));
            projection_matrices.update(self.sc.swapchain_extent);
        }

        self.gc.device.unmapMemory(self.uniform_device_memory);
    }

    fn drawFrame(self: *Self, image: swapchain.SwapImage, index: u64) !void {
        const cmd_proxy = self.cmd_buf_proxies[index];
        try cmd_proxy.beginCommandBuffer(&vk.CommandBufferBeginInfo{
            .flags = .{ .one_time_submit = true },
        });

        var transition_infos: [3]LayoutTransitionInfo = [_]LayoutTransitionInfo{
            LayoutTransitionInfo{
                image.handle,
                .undefined,
                .color_attachment_optimal,
                .{ .color_attachment_output = true },
                .{},
                .{ .color_attachment_output = true },
                .{ .color_attachment_write = true },
                .{ .color = true },
                1,
                0,
            },
            LayoutTransitionInfo{
                self.sc.depth_image.handle,
                .undefined,
                .depth_attachment_optimal,
                .{ .early_fragment_tests = true, .late_fragment_tests = true },
                .{ .depth_stencil_attachment_write = true },
                .{ .early_fragment_tests = true, .late_fragment_tests = true },
                .{ .depth_stencil_attachment_write = true },
                .{ .depth = true },
                1,
                0,
            },
            LayoutTransitionInfo{
                .null,
                .undefined,
                .color_attachment_optimal,
                .{ .color_attachment_output = true },
                .{ .color_attachment_write = true },
                .{ .color_attachment_output = true },
                .{ .color_attachment_write = true },
                .{ .color = true },
                1,
                0,
            },
        };

        const color_attachment = if (self.sc.color_image_view == .null)
            vk.RenderingAttachmentInfo{
                .image_view = image.image_view,
                .image_layout = .color_attachment_optimal,
                .resolve_mode = .{},
                .resolve_image_view = .null,
                .resolve_image_layout = .color_attachment_optimal,
                .load_op = .clear,
                .store_op = .store,
                .clear_value = .{ .color = .{ .float_32 = .{ 0, 0, 0, 0 } } },
            }
        else blk: {
            @branchHint(.likely);
            transition_infos[2][0] = self.sc.color_image.handle;

            break :blk vk.RenderingAttachmentInfo{
                .image_view = self.sc.color_image_view,
                .image_layout = .color_attachment_optimal,
                .resolve_mode = .{ .average = true },
                .resolve_image_view = image.image_view,
                .resolve_image_layout = .color_attachment_optimal,
                .load_op = .clear,
                .store_op = .dont_care,
                .clear_value = .{ .color = .{ .float_32 = .{ 0, 0, 0, 0 } } },
            };
        };

        self.gc.transitionImageLayouts(cmd_proxy, transition_infos);

        const depth_attachment = vk.RenderingAttachmentInfo{
            .image_view = self.sc.depth_image_view,
            .image_layout = .depth_attachment_optimal,
            .resolve_mode = .{},
            .resolve_image_view = .null,
            .resolve_image_layout = .undefined,
            .load_op = .clear,
            .store_op = .dont_care,
            .clear_value = .{ .depth_stencil = .{ .depth = 1, .stencil = 0 } },
        };

        const render_info = vk.RenderingInfo{
            .flags = .{ .contents_secondary_command_buffers = true },
            .render_area = .{
                .offset = .{ .x = 0, .y = 0 },
                .extent = self.sc.swapchain_extent,
            },
            .layer_count = 1,
            .view_mask = 0,
            .color_attachment_count = 1,
            .p_color_attachments = &.{color_attachment},
            .p_depth_attachment = &depth_attachment,
        };

        {
            cmd_proxy.beginRendering(&render_info);
            defer cmd_proxy.endRendering();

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
            cmd_proxy.executeCommands(&.{self.secondary_cmd_bufs[index]});
        }

        self.gc.transitionImageLayout(cmd_proxy, .{
            image.handle,
            .color_attachment_optimal,
            .present_src_khr,
            .{ .color_attachment_output = true },
            .{ .color_attachment_write = true },
            .{ .color_attachment_output = true },
            .{},
            .{ .color = true },
            1,
            0,
        });

        try cmd_proxy.endCommandBuffer();
    }

    fn recordSecondaryCommandBuffer(
        cmd_bufs: []vk.CommandBufferProxy,
        vertex_buffer: vk.Buffer,
        instance_buffer: vk.Buffer,
        index_buffer: vk.Buffer,
        index_count: u32,
        instance_count: u32,
        pipeline: vk.Pipeline,
        pipeline_layout: vk.PipelineLayout,
        color_format: vk.Format,
        depth_format: vk.Format,
        samples: vk.SampleCountFlags,
        descriptor_sets: []vk.DescriptorSet,
    ) !void {
        const CommandBufferInheritanceChain = struct {
            vk.CommandBufferInheritanceInfo,
            vk.CommandBufferInheritanceRenderingInfo,
            vk.CommandBufferInheritanceViewportScissorInfoNV,
        };

        var chain = CommandBufferInheritanceChain{
            vk.CommandBufferInheritanceInfo{
                .subpass = 0,
                .occlusion_query_enable = .false,
            },
            vk.CommandBufferInheritanceRenderingInfo{
                .view_mask = 0,
                .color_attachment_count = 1,
                .p_color_attachment_formats = &.{color_format},
                .depth_attachment_format = depth_format,
                .stencil_attachment_format = .undefined,
                .rasterization_samples = samples,
            },
            vk.CommandBufferInheritanceViewportScissorInfoNV{
                .viewport_scissor_2d = .true,
                .viewport_depth_count = 1,
                .p_viewport_depths = &vk.Viewport{
                    .x = 0,
                    .y = 0,
                    .width = 0,
                    .height = 0,
                    .min_depth = 0,
                    .max_depth = 1,
                },
            },
        };

        util.chain_tuple(&chain);

        for (cmd_bufs, descriptor_sets) |cmd_buf, set| {
            try cmd_buf.beginCommandBuffer(&vk.CommandBufferBeginInfo{
                .flags = .{ .simultaneous_use = true, .render_pass_continue = true },
                .p_inheritance_info = &chain[0],
            });

            cmd_buf.bindPipeline(.graphics, pipeline);
            cmd_buf.bindVertexBuffers(0, &.{vertex_buffer}, &.{0});
            cmd_buf.bindVertexBuffers(1, &.{instance_buffer}, &.{0});
            cmd_buf.bindIndexBuffer(index_buffer, 0, .uint32);

            cmd_buf.bindDescriptorSets(.graphics, pipeline_layout, 0, &.{set}, null);

            cmd_buf.drawIndexed(index_count, instance_count, 0, 0, 0);

            try cmd_buf.endCommandBuffer();
        }
    }

    fn submitFrame(self: *const Self, semaphore: vk.Semaphore, index: usize) !void {
        const command_buffer_info = vk.CommandBufferSubmitInfo{
            .command_buffer = self.primary_cmd_bufs[index],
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

const HashVertexContex = struct {
    const Context = @This();
    const VertexInt = struct {
        pos: int3,
        color: int3,
        tex_coord: int2,

        const int2 = struct { u32, u32 };
        const int3 = struct { u32, u32, u32 };
    };

    pub fn hash(_: Context, key: Vertex) u32 {
        var hasher = std.hash.Wyhash.init(0);

        const int_key = VertexInt{
            .pos = .{
                @bitCast(key.pos.@"0"),
                @bitCast(key.pos.@"1"),
                @bitCast(key.pos.@"2"),
            },
            .color = .{
                @bitCast(key.color.@"0"),
                @bitCast(key.color.@"1"),
                @bitCast(key.color.@"2"),
            },
            .tex_coord = .{
                @bitCast(key.tex_coord.@"0"),
                @bitCast(key.tex_coord.@"1"),
            },
        };

        std.hash.autoHash(&hasher, int_key);

        return @truncate(hasher.final());
    }

    pub fn eql(_: Context, a: Vertex, b: Vertex, _: usize) bool {
        return std.meta.eql(a, b);
    }
};
