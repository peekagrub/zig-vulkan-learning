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
const part = @import("partical.zig");
const swapchain = @import("swapchain.zig");
const graphics_context = @import("graphics_context.zig");

const BufferInitMultipleInfo = graphics_context.BufferInitMultipleInfo;
const StagingBufferCopyMultipleInfo = graphics_context.StagingBufferCopyMultipleInfo;
const LayoutTransitionInfo = graphics_context.LayoutTransitionInfo;

const Particle = part.Particle;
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
const particle_count = 8192;

pub const TutorialApp = struct {
    const Self = @This();

    io: Io,
    gpa: Allocator,
    heap: *ArenaAllocator,

    window: *glfw.Window,

    gc: GraphicsContext,
    sc: Swapchain,

    frame_index: u64 = 0,
    acquire_fences: []vk.Fence,

    timeline_value: u64 = 0,
    timeline_semaphore: vk.Semaphore,

    graphics_cmd_bufs: []vk.CommandBuffer,
    graphics_cmd_buf_proxies: []vk.CommandBufferProxy,

    compute_cmd_bufs: []vk.CommandBuffer,
    compute_cmd_buf_proxies: []vk.CommandBufferProxy,

    uniform_memory: vk.DeviceMemory,
    uniform_offsets: []vk.DeviceSize,
    delta_time_offsets: []vk.DeviceSize,
    uniform_buffers: []vk.Buffer,

    shader_storage_memory: vk.DeviceMemory,
    shader_storage_buffers: []vk.Buffer,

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

        for (self.shader_storage_buffers) |buf| {
            self.gc.device.destroyBuffer(buf, null);
        }
        self.gpa.free(self.shader_storage_buffers);
        self.gc.device.freeMemory(self.shader_storage_memory, null);

        for (self.uniform_buffers) |buf| {
            self.gc.device.destroyBuffer(buf, null);
        }
        self.gpa.free(self.uniform_buffers);
        self.gpa.free(self.uniform_offsets);
        self.gc.device.freeMemory(self.uniform_memory, null);

        self.gc.device.destroySemaphore(self.timeline_semaphore, null);
        for (self.acquire_fences) |fence| {
            self.gc.device.destroyFence(fence, null);
        }
        self.gpa.free(self.acquire_fences);

        self.gc.freeGraphicsCommandBuffers(self.compute_cmd_bufs);
        self.gpa.free(self.compute_cmd_buf_proxies);

        self.gc.freeGraphicsCommandBuffers(self.graphics_cmd_bufs);
        self.gpa.free(self.graphics_cmd_buf_proxies);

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

        const particles = try createShaderStorageData(getFramebufferExtent(window), own_heap.allocator(), io);

        // zig fmt: off
        const shader_storage_buffers, 
        const shader_storage_memory,
        const ssb_cmd_buf,
        const ssb_fence = 
        // zig fmt: on
            try createShaderStorageBuffers(&gc, particles, gpa);

        const uniform_buffers, const uniform_memory, const uniform_offsets =
            try createUniformBuffers(&gc, gpa);

        var sc = try Swapchain.init(
            getFramebufferExtent(window),
            &gc,
            gpa,
            heap.allocator(),
        );
        errdefer sc.deinit();

        try gc.allocComputeDescriptorSets(max_frames_in_flight);

        const uniform_desc_info: []const vk.DescriptorBufferInfo = &.{ vk.DescriptorBufferInfo{
            .buffer = uniform_buffers[0],
            .offset = 0,
            .range = vk.WHOLE_SIZE,
        }, .{
            .buffer = uniform_buffers[1],
            .offset = 0,
            .range = vk.WHOLE_SIZE,
        } };

        const storage_desc_info: []const vk.DescriptorBufferInfo = &.{
            vk.DescriptorBufferInfo{
                .buffer = shader_storage_buffers[0], // read
                .offset = 0,
                .range = vk.WHOLE_SIZE,
            },
            .{
                .buffer = shader_storage_buffers[1], // read
                .offset = 0,
                .range = vk.WHOLE_SIZE,
            },
            .{
                .buffer = shader_storage_buffers[1], // write
                .offset = 0,
                .range = vk.WHOLE_SIZE,
            },
            .{
                .buffer = shader_storage_buffers[0], // write
                .offset = 0,
                .range = vk.WHOLE_SIZE,
            },
        };

        gc.updateDescriptorsTuple(.{
            .{ 0, .uniform_buffer, uniform_desc_info },
            .{ 1, .storage_buffer, storage_desc_info[0..max_frames_in_flight] },
            .{ 2, .storage_buffer, storage_desc_info[max_frames_in_flight..] },
        }, max_frames_in_flight);

        const graphics_cmd_bufs, const graphics_cmd_proxies =
            try allocCommandBuffers(&gc, gc.device.wrapper, gpa);

        const compute_cmd_bufs, const compute_cmd_proxies =
            try allocCommandBuffers(&gc, gc.device.wrapper, gpa);

        const acquire_fences, const semaphore = try createSyncObjects(&gc.device, gpa);

        try gc.releaseTransportCommands(&.{ssb_cmd_buf}, &.{ssb_fence});

        return Self{
            .io = io,
            .gpa = gpa,
            .heap = own_heap,
            .window = window,
            .gc = gc,
            .sc = sc,
            .acquire_fences = acquire_fences,
            .timeline_semaphore = semaphore,
            .graphics_cmd_bufs = graphics_cmd_bufs,
            .graphics_cmd_buf_proxies = graphics_cmd_proxies,
            .compute_cmd_bufs = compute_cmd_bufs,
            .compute_cmd_buf_proxies = compute_cmd_proxies,
            .uniform_memory = uniform_memory,
            .uniform_offsets = uniform_offsets,
            .delta_time_offsets = uniform_offsets,
            .uniform_buffers = uniform_buffers,
            .shader_storage_memory = shader_storage_memory,
            .shader_storage_buffers = shader_storage_buffers,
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
    ) !struct { []vk.CommandBuffer, []vk.CommandBufferProxy } {
        const primary_handles = try gc.allocGraphicsCommandBuffers(max_frames_in_flight, .primary);
        errdefer gc.freeGraphicsCommandBuffers(primary_handles);

        const proxies = try allocator.alloc(vk.CommandBufferProxy, max_frames_in_flight);
        errdefer allocator.free(proxies);

        for (proxies, primary_handles) |*proxy, handle| {
            proxy.* = .init(handle, wrapper);
        }

        return .{ primary_handles, proxies };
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

    fn createShaderStorageData(window_extent: vk.Extent2D, allocator: Allocator, io: Io) ![]Particle {
        _ = io; // autofix
        const particles = try allocator.alloc(Particle, particle_count);
        errdefer allocator.free(particles);

        var random_gen = std.Random.DefaultPrng.init(0);
        const random = random_gen.random();

        const width: f32 = @floatFromInt(window_extent.width);
        const height: f32 = @floatFromInt(window_extent.height);

        log.debug("window: {}", .{window_extent});
        log.debug("width: {d}, height: {d}", .{ width, height });

        for (particles) |*particle| {
            const r = 0.25 * std.math.sqrt(random.float(f32));
            const theta = random.float(f32) * 2 * std.math.pi;
            const x = r * @cos(theta) * height / width;
            const y = r * @sin(theta);
            particle.* = .{
                .position = .new(x, y),
                .velocity = glm.vec2(x, y).normalize().scale(0.00025),
                .color = .new(random.float(f32), random.float(f32), random.float(f32), 1),
            };
        }

        return particles;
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

    fn createUniformBuffers(
        gc: *GraphicsContext,
        allocator: Allocator,
    ) !struct {
        []vk.Buffer,
        vk.DeviceMemory,
        []vk.DeviceSize,
    } {
        const uniform_buffers = try allocator.alloc(vk.Buffer, max_frames_in_flight);
        errdefer allocator.free(uniform_buffers);

        const address_offsets = try allocator.alloc(vk.DeviceSize, max_frames_in_flight);
        errdefer allocator.free(address_offsets);

        const tuple_fields: [max_frames_in_flight]type = @splat(BufferInitMultipleInfo);
        const Infos = @Tuple(&tuple_fields);

        comptime var infos: Infos = undefined;
        inline for (&infos) |*field| {
            field.* = .{ @sizeOf(ub.Time), vk.BufferUsageFlags{ .uniform_buffer = true } };
        }

        const aligned_sizes, const buffers, const uniform_memory = try gc.bufferInitMultiple(
            infos,
            .{ .host_visible = true, .host_coherent = true },
        );

        for (uniform_buffers, buffers) |*uniform_buffer, buf| {
            uniform_buffer.* = buf.handle;
        }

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

        for (address_offsets[0..]) |offset| {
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

    fn createShaderStorageBuffers(
        gc: *GraphicsContext,
        particles: []const Particle,
        allocator: Allocator,
    ) !struct { []vk.Buffer, vk.DeviceMemory, vk.CommandBuffer, vk.Fence } {
        const copy_cmd_buf = try gc.obtainTransportCommand();

        try copy_cmd_buf.beginCommandBuffer(&vk.CommandBufferBeginInfo{ .flags = .{
            .one_time_submit = true,
        } });

        const buffers, const memory = try gc.stagingBufferInitCopySameMultiple(
            particles,
            @sizeOf(Particle) * particles.len,
            max_frames_in_flight,
            .{ .vertex_buffer = true, .storage_buffer = true },
            .{ .device_local = true },
            copy_cmd_buf,
        );

        const shader_storage_buffers = try allocator.alloc(vk.Buffer, max_frames_in_flight);
        errdefer allocator.free(shader_storage_buffers);

        for (shader_storage_buffers, buffers) |*ssb, buf| {
            ssb.* = buf.handle;
        }

        try copy_cmd_buf.endCommandBuffer();
        const fence = try gc.submitTransportCommand(copy_cmd_buf.handle);

        return .{
            shader_storage_buffers,
            memory,
            copy_cmd_buf.handle,
            fence,
        };
    }

    fn createTextureResources(gc: *GraphicsContext) !struct {
        img.Image,
        vk.ImageView,
        vk.Sampler,
        vk.CommandBuffer,
        vk.Fence,
    } {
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

    fn createSyncObjects(device: *const vk.DeviceProxy, allocator: Allocator) !struct { []vk.Fence, vk.Semaphore } {
        const semaphore_type = vk.SemaphoreTypeCreateInfo{ .semaphore_type = .timeline, .initial_value = 0 };
        const semaphore = try device.createSemaphore(&vk.SemaphoreCreateInfo{ .p_next = &semaphore_type }, null);
        errdefer device.destroySemaphore(semaphore, null);

        const acquire_fences = try allocator.alloc(vk.Fence, max_frames_in_flight);
        errdefer allocator.free(acquire_fences);

        var i: usize = 0;
        errdefer {
            for (acquire_fences[0..i]) |fence| {
                device.destroyFence(fence, null);
            }
        }

        for (acquire_fences) |*fence| {
            fence.* = try device.createFence(&vk.FenceCreateInfo{}, null);
            i += 1;
        }

        return .{ acquire_fences, semaphore };
    }

    fn runInner(self: *Self) !void {
        log.debug("Beginning rendering", .{});

        glfw.pollEvents();

        var last_time = Io.Clock.now(.real, self.io);
        var last_frame_time = last_time.untilNow(self.io, .real);

        while (!self.window.shouldClose()) {
            @branchHint(.likely);

            defer {
                glfw.pollEvents();
                _ = self.heap.reset(.retain_capacity);
                const current_time = Io.Clock.now(.real, self.io);
                last_frame_time = last_time.durationTo(current_time);
                last_time = current_time;
            }

            const time_seconds: f32 = @as(f32, @floatFromInt(last_frame_time.nanoseconds)) / std.time.ns_per_s * 1000;

            const index = self.frame_index % max_frames_in_flight;

            try self.updateDeltaTime(time_seconds, index);

            if (try self.drawFrame(index)) {
                try self.sc.recreate(getFramebufferExtent(self.window), self.gc.present_queue);
            }
        }
    }

    fn updateDeltaTime(self: *Self, time_seconds: f32, index: u64) !void {
        const data = try self.gc.device.mapMemory(
            self.uniform_memory,
            self.delta_time_offsets[index],
            @sizeOf(ub.Time),
            .{},
        );

        const time: *ub.Time = @ptrCast(@alignCast(data));
        time.* = time_seconds;

        self.gc.device.unmapMemory(self.uniform_memory);
    }

    fn drawFrame(self: *Self, index: u64) !bool {
        defer _ = self.heap.reset(.retain_capacity);

        const image = self.sc.acquireNextImage(self.acquire_fences[index]) catch |err| {
            if (err == error.OutOfDateKHR) {
                return true;
            } else return err;
        };

        _ = try self.gc.device.waitForFences(
            &.{self.acquire_fences[index]},
            .true,
            std.math.maxInt(u64),
        );
        try self.gc.device.resetFences(&.{self.acquire_fences[index]});

        const wait_info = vk.SemaphoreWaitInfo{
            .semaphore_count = 1,
            .p_semaphores = &.{self.timeline_semaphore},
            .p_values = &.{self.timeline_value},
        };
        _ = try self.gc.device.waitSemaphores(&wait_info, std.math.maxInt(u64));

        const compute_wait_value = self.timeline_value;
        self.timeline_value += 1;
        const compute_signal_value = self.timeline_value;
        const graphics_wait_value = compute_signal_value;
        self.timeline_value += 1;
        const graphics_signal_value = self.timeline_value;

        defer self.frame_index += 1;

        try self.recordComputeCommandBuffer(index);
        try self.recordGraphicsCommandBuffer(image, index);

        try self.submitCommandBuffers(&.{ self.compute_cmd_bufs[index], self.graphics_cmd_bufs[index] }, &.{
            &.{.{ self.timeline_semaphore, compute_wait_value }},
            &.{.{ self.timeline_semaphore, graphics_wait_value }},
        }, &.{
            &.{.{ self.timeline_semaphore, compute_signal_value }},
            &.{ .{ self.timeline_semaphore, graphics_signal_value }, .{ image.render_semaphore, 1 } },
        }, .null, self.heap.allocator());

        const present_state = try self.sc.present(self.gc.present_queue);
        if (present_state == .suboptimal) {
            return true;
        }

        return false;
    }

    fn recordComputeCommandBuffer(self: *const Self, index: u64) !void {
        const cmd_proxy = self.compute_cmd_buf_proxies[index];
        try cmd_proxy.beginCommandBuffer(&vk.CommandBufferBeginInfo{
            .flags = .{ .one_time_submit = true },
        });

        self.gc.bufferBarriers(cmd_proxy, .{.{
            self.shader_storage_buffers[(index + 1) % max_frames_in_flight],
            vk.PipelineStageFlags2{ .vertex_attribute_input = true, .compute_shader = true },
            vk.AccessFlags2{ .vertex_attribute_read = true, .shader_storage_read = true },
            vk.PipelineStageFlags2{ .compute_shader = true },
            vk.AccessFlags2{ .shader_storage_write = true },
            0,
            vk.WHOLE_SIZE,
        }});

        cmd_proxy.bindPipeline(.compute, self.gc.compute_pipeline);
        cmd_proxy.bindDescriptorSets2(&vk.BindDescriptorSetsInfo{
            .stage_flags = .{ .compute = true },
            .layout = self.gc.compute_pipeline_layout,
            .first_set = 0,
            .descriptor_set_count = 1,
            .p_descriptor_sets = &.{self.gc.compute_descriptor_sets[index]},
        });
        cmd_proxy.dispatch(particle_count / 256, 1, 1);

        self.gc.bufferBarriers(cmd_proxy, .{.{
            self.shader_storage_buffers[(index + 1) % max_frames_in_flight],
            vk.PipelineStageFlags2{ .compute_shader = true },
            vk.AccessFlags2{ .shader_storage_write = true },
            vk.PipelineStageFlags2{ .vertex_attribute_input = true, .compute_shader = true },
            vk.AccessFlags2{ .vertex_attribute_read = true, .shader_storage_read = true },
            0,
            vk.WHOLE_SIZE,
        }});

        try cmd_proxy.endCommandBuffer();
    }

    fn recordGraphicsCommandBuffer(self: *const Self, image: swapchain.SwapImage, index: u64) !void {
        const cmd_proxy = self.graphics_cmd_buf_proxies[index];
        try cmd_proxy.beginCommandBuffer(&vk.CommandBufferBeginInfo{
            .flags = .{ .one_time_submit = true },
        });

        const transition_info = LayoutTransitionInfo{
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
        };

        self.gc.transitionImageLayout(cmd_proxy, transition_info);

        const color_attachment = vk.RenderingAttachmentInfo{
            .image_view = image.image_view,
            .image_layout = .color_attachment_optimal,
            .resolve_mode = .{},
            .resolve_image_view = .null,
            .resolve_image_layout = .color_attachment_optimal,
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
            cmd_proxy.bindPipeline(.graphics, self.gc.graphics_pipeline);
            cmd_proxy.bindVertexBuffers(0, &.{self.shader_storage_buffers[index]}, &.{0});

            cmd_proxy.draw(particle_count, 1, 0, 0);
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

    fn submitCommandBuffers(
        self: *const Self,
        cmd_buffers: []const vk.CommandBuffer,
        waits: []const []const struct { vk.Semaphore, u64 },
        signals: []const []const struct { vk.Semaphore, u64 },
        fence: vk.Fence,
        allocator: Allocator,
    ) !void {
        const submit_infos = try allocator.alloc(vk.SubmitInfo2, cmd_buffers.len);
        defer allocator.free(submit_infos);

        const command_buffer_infos = try allocator.alloc(vk.CommandBufferSubmitInfo, cmd_buffers.len);
        defer allocator.free(command_buffer_infos);

        @memset(submit_infos, .{});
        defer {
            for (submit_infos, 0..) |info, i| {
                if (info.p_wait_semaphore_infos) |wait_info| {
                    allocator.free(wait_info[0..(waits[i].len + signals[i].len)]);
                }
            }
        }

        for (submit_infos, command_buffer_infos, cmd_buffers, waits, signals) |*submit_info, *command_buffer_info, command_buffer, wait, signal| {
            command_buffer_info.* = vk.CommandBufferSubmitInfo{
                .command_buffer = command_buffer,
                .device_mask = 1,
            };

            const semaphore_infos = try allocator.alloc(vk.SemaphoreSubmitInfo, wait.len + signal.len);

            for (semaphore_infos[0..wait.len], wait) |*semaphore_info, sema| {
                semaphore_info.* = vk.SemaphoreSubmitInfo{
                    .semaphore = sema[0],
                    .value = sema[1],
                    .stage_mask = .{ .vertex_input = true },
                    .device_index = 1,
                };
            }

            for (semaphore_infos[wait.len..], signal) |*semaphore_info, sema| {
                semaphore_info.* = vk.SemaphoreSubmitInfo{
                    .semaphore = sema[0],
                    .value = sema[1],
                    .stage_mask = .{ .color_attachment_output = true },
                    .device_index = 1,
                };
            }

            submit_info.* = vk.SubmitInfo2{
                .wait_semaphore_info_count = @intCast(wait.len),
                .p_wait_semaphore_infos = semaphore_infos.ptr,
                .command_buffer_info_count = 1,
                .p_command_buffer_infos = @ptrCast(command_buffer_info),
                .signal_semaphore_info_count = @intCast(signal.len),
                .p_signal_semaphore_infos = semaphore_infos[wait.len..].ptr,
            };
        }

        try self.gc.submitGraphicsQueues(submit_infos, fence);
    }

    fn submitCompute(self: *const Self, command_buffer: vk.CommandBuffer, semaphore: vk.Semaphore, wait_value: u64, signal_value: u64) !void {
        const command_buffer_info = vk.CommandBufferSubmitInfo{
            .command_buffer = command_buffer,
            .device_mask = 1,
        };
        const wait_semaphore_info = vk.SemaphoreSubmitInfo{
            .semaphore = self.timeline_semaphore,
            .value = wait_value,
            .stage_mask = .{ .vertex_input = true },
            .device_index = 1,
        };
        const signal_semaphore_info = vk.SemaphoreSubmitInfo{
            .semaphore = semaphore,
            .value = signal_value,
            .stage_mask = .{ .color_attachment_output = true },
            .device_index = 1,
        };

        try self.gc.submitGraphicsQueue(
            command_buffer_info,
            &.{wait_semaphore_info},
            &.{signal_semaphore_info},
            .null,
        );
    }

    fn submitFrame(
        self: *const Self,
        command_buffer: vk.CommandBuffer,
        binary_semaphore: vk.Semaphore,
        timeline_semaphore: vk.Semaphore,
        wait_value: u64,
        signal_value: u64,
    ) !void {
        const command_buffer_info = vk.CommandBufferSubmitInfo{
            .command_buffer = command_buffer,
            .device_mask = 1,
        };
        const wait_semaphore_info = vk.SemaphoreSubmitInfo{
            .semaphore = self.timeline_semaphore,
            .value = wait_value,
            .stage_mask = .{ .vertex_input = true },
            .device_index = 1,
        };
        const signal_semaphore_infos = [_]vk.SemaphoreSubmitInfo{ .{
            .semaphore = timeline_semaphore,
            .value = signal_value,
            .stage_mask = .{ .color_attachment_output = true },
            .device_index = 1,
        }, .{
            .semaphore = binary_semaphore,
            .value = 1,
            .stage_mask = .{ .color_attachment_output = true },
            .device_index = 1,
        } };

        try self.gc.submitGraphicsQueue(
            command_buffer_info,
            &.{wait_semaphore_info},
            &signal_semaphore_infos,
            .null,
        );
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
