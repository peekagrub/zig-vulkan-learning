const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");

const glfw = @import("glfw.zig");
const util = @import("util.zig");
const mesh = @import("mesh.zig");
const buffer = @import("buffer.zig");
const img = @import("image.zig");
const swapchain = @import("swapchain.zig");

const debug = builtin.mode == .debug;

const log = std.log.scoped(.graphics_context);

const Io = std.Io;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

pub const GraphicsContext = struct {
    const Self = @This();

    gpa: Allocator,
    heap: *ArenaAllocator,
    io: Io,

    vkb: vk.BaseWrapper = undefined,

    instance: vk.InstanceProxy = undefined,
    debug_Messenger: if (debug) vk.DebugUtilsMessengerEXT else void = undefined,
    surface: vk.SurfaceKHR = .null,

    physical_device: vk.PhysicalDevice = undefined,
    has_anisotropy: bool = false,
    has_fifo_latest_ready: bool = false,

    device: vk.DeviceProxy = undefined,

    queue_allocation: QueueAllocation = undefined,

    present_queue: vk.QueueProxy = undefined,
    graphics_queue: vk.QueueProxy = undefined,
    transfer_queue: vk.QueueProxy = undefined,

    descriptor_set_layout: vk.DescriptorSetLayout = .null,
    descriptor_pool: vk.DescriptorPool = .null,
    descriptor_sets: []vk.DescriptorSet = undefined,

    pipeline: vk.Pipeline = .null,
    pipeline_layout: vk.PipelineLayout = .null,

    graphics_command_pool: vk.CommandPool = .null,
    transfer_command_pool: vk.CommandPool = .null,

    staging_buffer: ?buffer.Buffer = null,

    pub fn init(window: *glfw.Window, gpa: Allocator, temp: Allocator, io: Io) !Self {
        const heap = try gpa.create(ArenaAllocator);
        errdefer gpa.destroy(heap);

        heap.* = .init(temp);
        errdefer heap.deinit();

        var self = Self{
            .gpa = gpa,
            .heap = heap,
            .io = io,
        };

        try self.initVulkan(window);
        errdefer self.deinitVulkan();

        return self;
    }

    pub fn deinit(self: *const Self) void {
        self.deinitVulkan();

        self.heap.deinit();
        self.gpa.destroy(self.heap);
    }

    pub fn allocDescriptorSets(self: *Self, count: comptime_int) !void {
        try self.createDescriptorPool(count);
        errdefer self.device.destroyDescriptorPool(self.descriptor_pool, null);

        try self.createDescriptorSets(count);
    }

    pub fn updateDescriptorsTuple(self: *const Self, infos: anytype, count: comptime_int) void {
        validateUpdateDescriptors(infos);

        var writes: [infos.len * count]vk.WriteDescriptorSet = undefined;

        inline for (infos, 0..) |info, j| {
            const binding, const desc_type, const write_info = extractWriteInfo(&info);

            for (self.descriptor_sets, 0..) |set, idx| {
                var write = vk.WriteDescriptorSet{
                    .dst_set = set,
                    .dst_binding = binding,
                    .dst_array_element = 0,
                    .descriptor_count = 1,
                    .descriptor_type = desc_type,
                    .p_buffer_info = &.{undefined},
                    .p_image_info = &.{undefined},
                    .p_texel_buffer_view = &.{},
                };

                switch (write_info) {
                    .buffer => |b| {
                        write.p_buffer_info = @ptrCast(&b[idx % b.len]);
                    },
                    .image => |i| {
                        write.p_image_info = @ptrCast(&i[idx % i.len]);
                    },
                }

                writes[j * count + idx] = write;
            }
        }

        self.device.updateDescriptorSets(&writes, null);
    }

    pub fn updateDescriptors(self: *const Self, infos: []const UpdateDescriptorInfo) void {
        var writes: [10]vk.WriteDescriptorSet = undefined;
        var count: usize = 0;

        for (infos) |info| {
            for (self.descriptor_sets, 0..) |set, idx| {
                var write = vk.WriteDescriptorSet{
                    .dst_set = set,
                    .dst_binding = info.binding,
                    .dst_array_element = 0,
                    .descriptor_count = 1,
                    .descriptor_type = info.type,
                    .p_buffer_info = &.{undefined},
                    .p_image_info = &.{undefined},
                    .p_texel_buffer_view = &.{},
                };

                switch (info.info) {
                    .buffer => |b| {
                        write.p_buffer_info = @ptrCast(&b[idx % b.len]);
                    },
                    .image => |i| {
                        write.p_image_info = @ptrCast(&i[idx % i.len]);
                    },
                }

                writes[count] = write;

                count += 1;
                if (count == writes.len) {
                    count = 0;
                    self.device.updateDescriptorSets(&writes, null);
                }
            }
        }

        if (count != 0) {
            self.device.updateDescriptorSets(writes[0..count], null);
        }
    }

    pub fn updateUniformDescriptors(self: *const Self, buffers: []const buffer.Buffer, binding: u32) void {
        for (buffers, 0..) |buf, i| {
            self.device.updateDescriptorSets(
                &.{vk.WriteDescriptorSet{
                    .dst_set = self.descriptor_sets[i],
                    .dst_binding = binding,
                    .dst_array_element = 0,
                    .descriptor_count = 1,
                    .descriptor_type = .uniform_buffer,
                    .p_buffer_info = &.{.{
                        .buffer = buf.handle,
                        .offset = 0,
                        .range = buf.size,
                    }},
                    .p_image_info = &.{},
                    .p_texel_buffer_view = &.{},
                }},
                null,
            );
        }
    }

    pub fn updateSamplerDescriptors(
        self: *const Self,
        samplers: []const vk.Sampler,
        image_views: []const vk.ImageView,
        descriptor_type: vk.DescriptorType,
        binding: u32,
    ) void {
        std.debug.assert(samplers.len == image_views.len);

        for (samplers, image_views, 0..) |sampler, image_view, i| {
            self.device.updateDescriptorSets(
                &.{vk.WriteDescriptorSet{
                    .dst_set = self.descriptor_sets[i],
                    .dst_binding = binding,
                    .dst_array_element = 0,
                    .descriptor_count = 1,
                    .descriptor_type = descriptor_type,
                    .p_buffer_info = &.{},
                    .p_image_info = &.{vk.DescriptorImageInfo{
                        .sampler = sampler,
                        .image_view = image_view,
                        .image_layout = .shader_read_only_optimal,
                    }},
                    .p_texel_buffer_view = &.{},
                }},
                null,
            );
        }
    }

    pub fn allocGraphicsCommandBuffers(self: *const Self, count: u32) ![]vk.CommandBuffer {
        const command_buffers = try self.gpa.alloc(vk.CommandBuffer, count);
        errdefer self.gpa.free(command_buffers);

        try self.device.allocateCommandBuffers(&vk.CommandBufferAllocateInfo{
            .command_pool = self.graphics_command_pool,
            .level = .primary,
            .command_buffer_count = count,
        }, command_buffers.ptr);

        return command_buffers;
    }

    pub fn freeGraphicsCommandBuffers(self: *const Self, command_buffers: []vk.CommandBuffer) void {
        self.device.freeCommandBuffers(self.graphics_command_pool, command_buffers);
        self.gpa.free(command_buffers);
    }

    pub fn submitGraphicsQueue(
        self: *const Self,
        command_buffer_info: vk.CommandBufferSubmitInfo,
        wait_semaphore_info: vk.SemaphoreSubmitInfo,
        signal_semaphore_info: vk.SemaphoreSubmitInfo,
        fence: vk.Fence,
    ) !void {
        const submit_info = vk.SubmitInfo2{
            .wait_semaphore_info_count = 1,
            .p_wait_semaphore_infos = &.{wait_semaphore_info},
            .command_buffer_info_count = 1,
            .p_command_buffer_infos = &.{command_buffer_info},
            .signal_semaphore_info_count = 1,
            .p_signal_semaphore_infos = &.{signal_semaphore_info},
        };

        try self.graphics_queue.submit2(&.{submit_info}, fence);
    }

    pub fn obtainTransportCommand(self: *const Self) !vk.CommandBufferProxy {
        var command_buffer: vk.CommandBuffer = undefined;

        try self.device.allocateCommandBuffers(&vk.CommandBufferAllocateInfo{
            .command_pool = self.transfer_command_pool,
            .level = .primary,
            .command_buffer_count = 1,
        }, @ptrCast(&command_buffer));

        return vk.CommandBufferProxy.init(command_buffer, self.device.wrapper);
    }

    pub fn releaseTransportCommand(self: *const Self, command_buffer: vk.CommandBuffer, fence: vk.Fence) !void {
        _ = try self.device.waitForFences(&.{fence}, .true, std.math.maxInt(u64));
        self.device.destroyFence(fence, null);
        self.device.freeCommandBuffers(self.transfer_command_pool, &.{command_buffer});
    }

    pub fn submitTransportCommand(self: *const Self, command_buffer: vk.CommandBuffer) !vk.Fence {
        const submit_fence = try self.device.createFence(&vk.FenceCreateInfo{}, null);

        try self.transfer_queue.submit(&.{vk.SubmitInfo{
            .command_buffer_count = 1,
            .p_command_buffers = &.{command_buffer},
        }}, submit_fence);

        return submit_fence;
    }

    pub fn transitionImageLayouts(
        _: *const Self,
        command_buffer: vk.CommandBufferProxy,
        infos: anytype,
    ) void {
        validateTransitionImageLayouts(infos);

        var barriers: [infos.len]vk.ImageMemoryBarrier2 = undefined;

        var idx: u32 = 0;

        inline for (infos) |info| {
            if (info[0] != .null) {
                barriers[idx] = vk.ImageMemoryBarrier2{
                    .src_stage_mask = info[3],
                    .src_access_mask = info[4],
                    .dst_stage_mask = info[5],
                    .dst_access_mask = info[6],
                    .old_layout = info[1],
                    .new_layout = info[2],
                    .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
                    .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
                    .image = info[0],
                    .subresource_range = .{
                        .aspect_mask = info[7],
                        .base_mip_level = info[9],
                        .level_count = info[8],
                        .base_array_layer = 0,
                        .layer_count = 1,
                    },
                };
                idx += 1;
            }
        }

        command_buffer.pipelineBarrier2(&vk.DependencyInfo{
            .image_memory_barrier_count = idx,
            .p_image_memory_barriers = &barriers,
        });
    }

    pub fn transitionImageLayout(
        _: *const Self,
        command_buffer: vk.CommandBufferProxy,
        info: LayoutTransitionInfo,
    ) void {
        const barrier = vk.ImageMemoryBarrier2{
            .src_stage_mask = info[3],
            .src_access_mask = info[4],
            .dst_stage_mask = info[5],
            .dst_access_mask = info[6],
            .old_layout = info[1],
            .new_layout = info[2],
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .image = info[0],
            .subresource_range = .{
                .aspect_mask = info[7],
                .base_mip_level = info[9],
                .level_count = info[8],
                .base_array_layer = 0,
                .layer_count = 1,
            },
        };

        const dependency_info = vk.DependencyInfo{
            .image_memory_barrier_count = 1,
            .p_image_memory_barriers = &.{barrier},
        };

        command_buffer.pipelineBarrier2(&dependency_info);
    }

    pub fn bufferInitMultiple(
        self: *Self,
        infos: anytype,
        properties: vk.MemoryPropertyFlags,
    ) !struct {
        [infos.len]vk.DeviceSize,
        [infos.len]buffer.Buffer,
        vk.DeviceMemory,
    } {
        validateBufferInitTuple(infos);

        const allocator = self.heap.allocator();
        defer _ = self.heap.reset(.retain_capacity);

        var sizes: [infos.len]vk.DeviceSize = @splat(0);

        var total_size: vk.DeviceSize = 0;
        var total_usage = vk.BufferUsageFlags{ .transfer_dst = true };

        inline for (infos, &sizes) |field, *size| {
            total_usage = total_usage.merge(field[1]);
            size.* = field[0];
            total_size += size.*;
        }

        const buffer_familes = try self.queue_allocation.getBufferFamiles(allocator);

        const memory = try buffer.Buffer.allocateMemory(
            &sizes,
            total_usage,
            properties,
            buffer_familes,
            self.instance,
            self.physical_device,
            self.device,
        );

        var buffers: [infos.len]buffer.Buffer = @splat(.{});
        errdefer {
            for (buffers) |dest_buffer| {
                if (dest_buffer.handle != .null) {
                    dest_buffer.deinit(self.device);
                }
            }
        }

        var offset: vk.DeviceSize = 0;

        inline for (infos, sizes, &buffers) |field, size, *buf| {
            buf.* = try buffer.Buffer.initAllocated(
                field[0],
                field[1].merge(.{ .transfer_dst = true }),
                memory,
                offset,
                buffer_familes,
                self.device,
            );
            offset += size;
        }

        return .{ sizes, buffers, memory };
    }

    pub fn stagingBufferInitCopyMultiple(
        self: *Self,
        infos: anytype,
        properties: vk.MemoryPropertyFlags,
        cmd_buf: vk.CommandBufferProxy,
    ) !struct { [infos.len]buffer.Buffer, vk.DeviceMemory } {
        validateStagingBufferCopyTuple(infos);

        const allocator = self.heap.allocator();
        defer _ = self.heap.reset(.retain_capacity);

        var sizes: [infos.len]vk.DeviceSize = @splat(0);

        var total_usage = vk.BufferUsageFlags{ .transfer_dst = true };

        inline for (infos, &sizes) |field, *size| {
            total_usage = total_usage.merge(field[2]);
            size.* = @sizeOf(field[0]) * field[1].len;
        }

        const buffer_familes = try self.queue_allocation.getBufferFamiles(allocator);

        const memory = try buffer.Buffer.allocateMemory(
            &sizes,
            total_usage,
            properties,
            buffer_familes,
            self.instance,
            self.physical_device,
            self.device,
        );

        var total_size: vk.DeviceSize = 0;
        inline for (sizes) |size| {
            total_size += size;
        }

        if (self.staging_buffer == null) {
            const buf_block_size = 1024;
            self.staging_buffer = try buffer.Buffer.init(
                total_size + buf_block_size - (total_size % buf_block_size),
                .{ .transfer_src = true },
                .{ .host_visible = true, .host_coherent = true },
                &.{self.queue_allocation.transfer_queue.family},
                self.instance,
                self.physical_device,
                self.device,
            );
        }

        const staging_buffer = &(self.staging_buffer.?);

        if (staging_buffer.size < total_size) {
            return error.InsuffiecientMemory;
        }

        var dest_buffers: [infos.len]buffer.Buffer = @splat(.{});
        errdefer {
            for (dest_buffers) |dest_buffer| {
                if (dest_buffer.handle != .null) {
                    dest_buffer.deinit(self.device);
                }
            }
        }

        var offset: vk.DeviceSize = 0;

        inline for (infos, sizes, &dest_buffers) |field, size, *dest_buffer| {
            {
                try staging_buffer.map(offset, size, self.device);
                defer staging_buffer.unmap(self.device);
                try staging_buffer.copyTo(field[0], field[1]);
            }

            dest_buffer.* = try buffer.Buffer.initAllocated(
                size,
                field[2].merge(.{ .transfer_dst = true }),
                memory,
                offset,
                buffer_familes,
                self.device,
            );

            cmd_buf.copyBuffer2(&vk.CopyBufferInfo2{
                .src_buffer = staging_buffer.handle,
                .dst_buffer = dest_buffer.handle,
                .region_count = 1,
                .p_regions = &.{vk.BufferCopy2{
                    .src_offset = offset,
                    .dst_offset = 0,
                    .size = size,
                }},
            });
            offset += size;
        }

        return .{ dest_buffers, memory };
    }

    pub fn stagingImageInit(
        self: *Self,
        pixels: []const u8,
        image_extent: vk.Extent3D,
        mip_levels: u32,
        format: vk.Format,
        tiling: vk.ImageTiling,
        usage: vk.ImageUsageFlags,
        properties: vk.MemoryPropertyFlags,
        cmd_buf: vk.CommandBufferProxy,
    ) !img.Image {
        if (self.staging_buffer == null) {
            const buf_block_size = 1024;
            self.staging_buffer = try buffer.Buffer.init(
                pixels.len + buf_block_size - (pixels.len % buf_block_size),
                .{ .transfer_src = true },
                .{ .host_visible = true, .host_coherent = true },
                &.{self.queue_allocation.transfer_queue.family},
                self.instance,
                self.physical_device,
                self.device,
            );
        }

        const staging_buffer = &(self.staging_buffer.?);

        if (staging_buffer.size < pixels.len) {
            return error.InsuffiecientMemory;
        }

        {
            try staging_buffer.map(0, pixels.len, self.device);
            defer staging_buffer.unmap(self.device);

            try staging_buffer.copyTo(u8, pixels);
        }

        const image = try img.Image.init(
            image_extent,
            mip_levels,
            .{ .@"1" = true },
            format,
            tiling,
            usage,
            properties,
            self.instance,
            self.physical_device,
            self.device,
        );
        errdefer image.deinit(self.device);

        self.transitionImageLayout(cmd_buf, .{
            image.handle,
            .undefined,
            .transfer_dst_optimal,
            .{},
            .{},
            .{ .copy = true },
            .{ .transfer_write = true },
            .{ .color = true },
            mip_levels,
            0,
        });
        cmd_buf.copyBufferToImage2(&vk.CopyBufferToImageInfo2{
            .src_buffer = staging_buffer.handle,
            .dst_image = image.handle,
            .dst_image_layout = .transfer_dst_optimal,
            .region_count = 1,
            .p_regions = &.{vk.BufferImageCopy2{
                .buffer_offset = 0,
                .buffer_row_length = 0,
                .buffer_image_height = 0,
                .image_subresource = .{
                    .aspect_mask = .{ .color = true },
                    .mip_level = 0,
                    .base_array_layer = 0,
                    .layer_count = 1,
                },
                .image_offset = .{ .x = 0, .y = 0, .z = 0 },
                .image_extent = image_extent,
            }},
        });

        return image;
    }

    pub fn generateMipmaps(
        self: *const Self,
        command_buffer: vk.CommandBufferProxy,
        image: vk.Image,
        format: vk.Format,
        img_width: i32,
        img_height: i32,
        mimpap_levels: u32,
    ) !void {
        const format_properties = self.instance.getPhysicalDeviceFormatProperties(self.physical_device, format);

        const optimal_tiling_flags: vk.Flags = @bitCast(format_properties.optimal_tiling_features);
        const sample_linear_flag: vk.Flags = @bitCast(vk.FormatFeatureFlags{ .sampled_image_filter_linear = true });

        if (optimal_tiling_flags & sample_linear_flag == 0) {
            return error.LinearSamplingNotSupported;
        }

        var mip_width = img_width;
        var mip_height = img_height;

        for (1..mimpap_levels) |i| {
            log.debug("generating mipmap level {}", .{i});
            self.transitionImageLayout(command_buffer, .{
                image,
                .transfer_dst_optimal,
                .transfer_src_optimal,
                .{ .blit = true },
                .{ .transfer_write = true },
                .{ .blit = true },
                .{ .transfer_read = true },
                .{ .color = true },
                1,
                @intCast(i - 1),
            });

            command_buffer.blitImage2(&vk.BlitImageInfo2{
                .src_image = image,
                .src_image_layout = .transfer_src_optimal,
                .dst_image = image,
                .dst_image_layout = .transfer_dst_optimal,
                .region_count = 1,
                .p_regions = &.{vk.ImageBlit2{
                    .src_subresource = .{
                        .aspect_mask = .{ .color = true },
                        .mip_level = @intCast(i - 1),
                        .base_array_layer = 0,
                        .layer_count = 1,
                    },
                    .src_offsets = [2]vk.Offset3D{
                        vk.Offset3D{ .x = 0, .y = 0, .z = 0 },
                        vk.Offset3D{ .x = mip_width, .y = mip_height, .z = 1 },
                    },
                    .dst_subresource = .{
                        .aspect_mask = .{ .color = true },
                        .mip_level = @intCast(i),
                        .base_array_layer = 0,
                        .layer_count = 1,
                    },
                    .dst_offsets = [2]vk.Offset3D{
                        vk.Offset3D{ .x = 0, .y = 0, .z = 0 },
                        vk.Offset3D{
                            .x = if (1 < mip_width) @divFloor(mip_width, 2) else 1,
                            .y = if (1 < mip_height) @divFloor(mip_height, 2) else 1,
                            .z = 1,
                        },
                    },
                }},
                .filter = .linear,
            });

            if (1 < mip_width) {
                mip_width = @divFloor(mip_width, 2);
            }
            if (1 < mip_height) {
                mip_height = @divFloor(mip_height, 2);
            }
        }
    }

    fn initVulkan(self: *Self, window: *glfw.Window) !void {
        const allocator = self.gpa;

        try self.createInstance();
        errdefer {
            if (debug)
                self.instance.destroyDebugUtilsMessengerEXT(self.debug_Messenger, null);
            self.instance.destroyInstance(null);
            allocator.destroy(self.instance.wrapper);
        }

        try self.createSurface(window);
        errdefer self.instance.destroySurfaceKHR(self.surface, null);

        var device_extensions = try self.pickPhysicalDevice();

        try self.createLogicalDevice(&device_extensions);
        errdefer {
            self.device.destroyDevice(null);
            allocator.destroy(self.device.wrapper);
        }

        try self.createDescriptorSetLayout();
        errdefer self.device.destroyDescriptorSetLayout(self.descriptor_set_layout, null);

        try self.createGraphicsPipeline();
        errdefer {
            self.device.destroyPipeline(self.pipeline, null);
            self.device.destroyPipelineLayout(self.pipeline_layout, null);
        }

        try self.createCommandPools();
        errdefer {
            self.device.destroyCommandPool(self.graphics_command_pool, null);
            self.device.destroyCommandPool(self.transfer_command_pool, null);
        }
    }

    fn createInstance(self: *Self) !void {
        defer _ = self.heap.reset(.retain_capacity);
        const allocator = self.gpa;

        self.vkb = .load(&glfw.getInstanceProcAddress);

        const version: vk.Version = @fromBackingInt(try self.vkb.enumerateInstanceVersion());

        if (version.minor < vk.API_VERSION_1_3.minor) {
            log.err("This app requires Vulkan 1.3 or newer. Got version: {d}.{d}", .{
                version.major,
                version.minor,
            });

            return error.UnsupportedVulkanVersion;
        }

        log.debug("Vulkan version: {d}.{d}", .{ version.major, version.minor });

        const app_info = vk.ApplicationInfo{
            .p_application_name = "TutorialApp",
            .application_version = @backingInt(vk.makeApiVersion(0, 0, 1, 0)),
            .p_engine_name = "No Engine",
            .engine_version = 0,
            .api_version = @backingInt(version),
        };

        const extensions, const wanted = try self.getRequiredInstanceExtensions(self.heap.allocator());
        const layers = self.getRecommendedLayers(self.heap.allocator()) catch &.{};

        const InstanceCreateChain = struct { vk.InstanceCreateInfo, ?vk.DebugUtilsMessengerCreateInfoEXT };
        var create_info = InstanceCreateChain{
            .{
                .flags = .{ .enumerate_portability_khr = wanted.portability },
                .p_application_info = &app_info,
                .enabled_layer_count = @intCast(layers.len),
                .pp_enabled_layer_names = layers.ptr,
                .enabled_extension_count = @intCast(extensions.len),
                .pp_enabled_extension_names = extensions.ptr,
            },
            if (debug) .{
                .message_severity = .{
                    .verbose_ext = false,
                    .info_ext = false,
                    .warning_ext = true,
                    .error_ext = true,
                },
                .message_type = .{
                    .general_ext = true,
                    .validation_ext = true,
                    .performance_ext = true,
                },
                .pfn_user_callback = debugMessageCallBack,
            } else null,
        };
        util.chain_tuple(&create_info);

        if (debug) {
            const p_next = @intFromPtr(create_info[0].p_next.?);
            const p_debug = @intFromPtr(&create_info[1].?);
            std.debug.assert(p_next == p_debug);
        }

        const instance = try self.vkb.createInstance(&create_info[0], null);
        const vki = try allocator.create(vk.InstanceWrapper);
        errdefer allocator.destroy(vki);

        vki.* = .load(instance, self.vkb.dispatch.vkGetInstanceProcAddr.?);
        self.instance = .init(instance, vki);
        errdefer self.instance.destroyInstance(null);

        if (debug) {
            self.debug_Messenger = try self.instance.createDebugUtilsMessengerEXT(
                &create_info[1].?,
                null,
            );
        }
    }

    const WantedExtensions = struct {
        portability: bool = false,
    };

    fn getRequiredInstanceExtensions(self: *const Self, allocator: Allocator) !struct { [][*:0]const u8, WantedExtensions } {
        var required_extensions: std.ArrayList([*:0]const u8) = .empty;
        errdefer required_extensions.deinit(allocator);

        var wanted_extensions: std.ArrayList([*:0]const u8) = .empty;
        errdefer wanted_extensions.deinit(allocator);

        try wanted_extensions.append(allocator, vk.instance_extensions.khr_portability_enumeration.name);
        try required_extensions.append(allocator, vk.instance_extensions.khr_get_surface_capabilities_2.name);
        try required_extensions.append(allocator, vk.instance_extensions.khr_surface_maintenance_1.name);

        if (debug) {
            try wanted_extensions.append(allocator, vk.instance_extensions.ext_debug_utils.name);
        }

        const glfw_extensions = try glfw.getRequiredInstanceExtensions();
        try required_extensions.appendSlice(allocator, glfw_extensions);

        const extension_properties = try self.vkb.enumerateInstanceExtensionPropertiesAlloc(null, allocator);

        for (required_extensions.items) |ext| {
            const ext_span = std.mem.span(ext);
            for (extension_properties) |ext_prop| {
                const ext_prop_name = std.mem.sliceTo(&ext_prop.extension_name, 0);

                if (std.mem.eql(u8, ext_span, ext_prop_name)) {
                    break;
                }
            } else {
                log.err("Extension {s} is not supported", .{ext_span});
                return error.ExtensionNotSupported;
            }
        }

        var wanted: WantedExtensions = .{};

        for (wanted_extensions.items) |ext| {
            const ext_span = std.mem.span(ext);
            for (extension_properties) |ext_prop| {
                const ext_prop_name = std.mem.sliceTo(&ext_prop.extension_name, 0);

                if (std.mem.eql(u8, ext_span, ext_prop_name)) {
                    if (std.mem.eql(u8, ext_span, vk.instance_extensions.khr_portability_enumeration.name)) {
                        wanted.portability = true;
                    }
                    try required_extensions.append(allocator, ext);
                    break;
                }
            } else {
                log.info("Extension {s} is not supported", .{ext_span});
            }
        }

        return .{ required_extensions.items, wanted };
    }

    fn createSurface(self: *Self, window: *glfw.Window) !void {
        try glfw.createWindowSurface(self.instance.handle, window, null, &self.surface);
    }

    fn pickPhysicalDevice(self: *Self) !std.ArrayList([*:0]const u8) {
        const allocator = self.heap.allocator();

        const physical_devices = try self.instance.enumeratePhysicalDevicesAlloc(allocator);

        if (physical_devices.len == 0) {
            log.err("No Vulkan devices detected", .{});
            return error.NoDevices;
        }

        var best_canidate: ?DeviceCanidate = null;

        for (physical_devices) |pdev| {
            const canidate = self.isDeviceSuitable(pdev, self.gpa) catch continue;
            if (best_canidate) |*bc| {
                if (canidate.score() > bc.score()) {
                    bc.extensions.deinit(self.gpa);
                    best_canidate = canidate;
                }
            } else {
                best_canidate = canidate;
            }
        }

        if (best_canidate) |canidate| {
            self.physical_device = canidate.pdev;
            self.has_anisotropy = canidate.has_anisotropy;
            self.has_fifo_latest_ready = canidate.has_fifo_latest_ready;
            self.queue_allocation = canidate.queues;

            log.debug("Device found with {}", .{canidate});

            return canidate.extensions;
        } else {
            log.err("No suitable device found", .{});
            return error.NoSuitableDevice;
        }
    }

    fn createLogicalDevice(self: *Self, device_extensions: *std.ArrayList([*:0]const u8)) !void {
        defer device_extensions.deinit(self.gpa);

        const queues_create_info = try self.queue_allocation.getCreateInfo(self.heap.allocator());
        defer _ = self.heap.reset(.retain_capacity);

        const DeviceCreationChain = struct {
            vk.DeviceCreateInfo,
            vk.PhysicalDeviceFeatures2,
            vk.PhysicalDeviceVulkan13Features,
            vk.PhysicalDevicePresentModeFifoLatestReadyFeaturesKHR,
            vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT,
        };

        var device_creation_chain: DeviceCreationChain = .{
            .{
                .queue_create_info_count = @intCast(queues_create_info.len),
                .p_queue_create_infos = queues_create_info.ptr,
                .enabled_extension_count = @intCast(device_extensions.items.len),
                .pp_enabled_extension_names = device_extensions.items.ptr,
            },
            .{
                .features = .{
                    .sampler_anisotropy = .fromBool(self.has_anisotropy),
                },
            },
            .{
                .synchronization_2 = .true,
                .dynamic_rendering = .true,
            },
            .{
                .present_mode_fifo_latest_ready = .fromBool(self.has_fifo_latest_ready),
            },
            .{
                .extended_dynamic_state = .true,
            },
        };
        util.chain_tuple(&device_creation_chain);

        const device = try self.instance.createDevice(self.physical_device, &device_creation_chain[0], null);

        const vkd = try self.gpa.create(vk.DeviceWrapper);
        errdefer self.gpa.destroy(vkd);

        vkd.* = vk.DeviceWrapper.load(device, self.instance.wrapper.dispatch.vkGetDeviceProcAddr.?);
        self.device = .init(device, vkd);
        errdefer self.device.destroyDevice(null);

        const present_queue = self.device.getDeviceQueue(
            self.queue_allocation.present_queue.family,
            self.queue_allocation.present_queue.index,
        );
        self.present_queue = .init(present_queue, self.device.wrapper);

        const graphics_queue = self.device.getDeviceQueue(
            self.queue_allocation.graphics_queue.family,
            self.queue_allocation.graphics_queue.index,
        );
        self.graphics_queue = .init(graphics_queue, self.device.wrapper);

        const transfer_queue = self.device.getDeviceQueue(
            self.queue_allocation.transfer_queue.family,
            self.queue_allocation.transfer_queue.index,
        );
        self.transfer_queue = .init(transfer_queue, self.device.wrapper);
    }

    fn createDescriptorSetLayout(self: *Self) !void {
        const bindings = [_]vk.DescriptorSetLayoutBinding{ vk.DescriptorSetLayoutBinding{
            .binding = 0,
            .descriptor_type = .uniform_buffer,
            .descriptor_count = 1,
            .stage_flags = .{ .vertex = true },
        }, vk.DescriptorSetLayoutBinding{
            .binding = 1,
            .descriptor_type = .uniform_buffer,
            .descriptor_count = 1,
            .stage_flags = .{ .vertex = true },
        }, vk.DescriptorSetLayoutBinding{
            .binding = 2,
            .descriptor_type = .combined_image_sampler,
            .descriptor_count = 1,
            .stage_flags = .{ .fragment = true },
        } };

        self.descriptor_set_layout = try self.device.createDescriptorSetLayout(&vk.DescriptorSetLayoutCreateInfo{
            .binding_count = @intCast(bindings.len),
            .p_bindings = &bindings,
        }, null);
    }

    fn createDescriptorPool(self: *Self, comptime count: u32) !void {
        const pool_sizes = [_]vk.DescriptorPoolSize{ vk.DescriptorPoolSize{
            .type = .uniform_buffer,
            .descriptor_count = count,
        }, vk.DescriptorPoolSize{
            .type = .uniform_buffer,
            .descriptor_count = count,
        }, vk.DescriptorPoolSize{
            .type = .combined_image_sampler,
            .descriptor_count = count,
        } };

        self.descriptor_pool = try self.device.createDescriptorPool(&vk.DescriptorPoolCreateInfo{
            .max_sets = count,
            .pool_size_count = @intCast(pool_sizes.len),
            .p_pool_sizes = &pool_sizes,
        }, null);
    }

    fn createDescriptorSets(self: *Self, comptime count: u32) !void {
        const layouts: [count]vk.DescriptorSetLayout = @splat(self.descriptor_set_layout);

        self.descriptor_sets = try self.gpa.alloc(vk.DescriptorSet, count);
        errdefer self.gpa.free(self.descriptor_sets);

        try self.device.allocateDescriptorSets(&vk.DescriptorSetAllocateInfo{
            .descriptor_pool = self.descriptor_pool,
            .descriptor_set_count = count,
            .p_set_layouts = &layouts,
        }, self.descriptor_sets.ptr);
    }

    fn createGraphicsPipeline(self: *Self) !void {
        const allocator = self.heap.allocator();
        defer _ = self.heap.reset(.retain_capacity);

        const shader_bytes: []align(@alignOf(u32)) const u8 =
            if (debug) blk: {
                const dir_path = try std.process.executableDirPathAlloc(self.io, allocator);
                const executable_dir = try Io.Dir.openDirAbsolute(self.io, dir_path, .{ .access_sub_paths = true });

                break :blk try Io.Dir.readFileAllocOptions(
                    executable_dir,
                    self.io,
                    "shaders/slang.spv",
                    allocator,
                    .unlimited,
                    .of(u32),
                    null,
                );
            } else @alignCast(@embedFile("shader"));

        const shader_module = try self.device.createShaderModule(&vk.ShaderModuleCreateInfo{
            .code_size = shader_bytes.len,
            .p_code = @ptrCast(shader_bytes.ptr),
        }, null);
        defer self.device.destroyShaderModule(shader_module, null);

        const shader_stages: []const vk.PipelineShaderStageCreateInfo = &.{ .{
            .stage = .{ .vertex = true },
            .module = shader_module,
            .p_name = "vertMain",
        }, .{
            .stage = .{ .fragment = true },
            .module = shader_module,
            .p_name = "fragMain",
        } };

        const bindings = [_]vk.VertexInputBindingDescription{
            mesh.Vertex.binding_description,
            mesh.Instance.binding_description,
        };
        const attributes = mesh.Vertex.attribute_description ++ mesh.Instance.attribute_description;

        const vertex_input_state = vk.PipelineVertexInputStateCreateInfo{
            .vertex_binding_description_count = bindings.len,
            .p_vertex_binding_descriptions = &bindings,
            .vertex_attribute_description_count = attributes.len,
            .p_vertex_attribute_descriptions = &attributes,
        };

        const input_assembly_state = vk.PipelineInputAssemblyStateCreateInfo{
            .topology = .triangle_list,
            .primitive_restart_enable = .false,
        };

        const viewport_state = vk.PipelineViewportStateCreateInfo{
            .viewport_count = 1,
            .scissor_count = 1,
        };

        const rasterization_state = vk.PipelineRasterizationStateCreateInfo{
            .depth_clamp_enable = .false,
            .rasterizer_discard_enable = .false,
            .polygon_mode = .fill,
            .cull_mode = .{ .back = true },
            .front_face = .counter_clockwise,
            .depth_bias_enable = .false,
            .depth_bias_constant_factor = 0,
            .depth_bias_clamp = 0,
            .depth_bias_slope_factor = 0,
            .line_width = 1,
        };

        const multisampling_state = vk.PipelineMultisampleStateCreateInfo{
            .rasterization_samples = findSampleCount(self.instance, self.physical_device),
            .sample_shading_enable = .false,
            .min_sample_shading = 0,
            .p_sample_mask = null,
            .alpha_to_coverage_enable = .false,
            .alpha_to_one_enable = .false,
        };

        const depth_stencil_state = vk.PipelineDepthStencilStateCreateInfo{
            .depth_test_enable = .true,
            .depth_write_enable = .true,
            .depth_compare_op = .less,
            .depth_bounds_test_enable = .false,
            .stencil_test_enable = .false,
            .front = .{
                .fail_op = .zero,
                .pass_op = .zero,
                .depth_fail_op = .zero,
                .compare_op = .never,
                .compare_mask = 0,
                .write_mask = 0,
                .reference = 0,
            },
            .back = .{
                .fail_op = .zero,
                .pass_op = .zero,
                .depth_fail_op = .zero,
                .compare_op = .never,
                .compare_mask = 0,
                .write_mask = 0,
                .reference = 0,
            },
            .min_depth_bounds = 0,
            .max_depth_bounds = 0,
        };

        const color_attachments: []const vk.PipelineColorBlendAttachmentState = &.{.{
            .blend_enable = .false,
            .src_color_blend_factor = .zero,
            .dst_color_blend_factor = .zero,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .zero,
            .dst_alpha_blend_factor = .zero,
            .alpha_blend_op = .add,
            .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
        }};

        const color_blend_state = vk.PipelineColorBlendStateCreateInfo{
            .logic_op_enable = .false,
            .logic_op = .no_op,
            .attachment_count = @intCast(color_attachments.len),
            .p_attachments = color_attachments.ptr,
            .blend_constants = [_]f32{ 0, 0, 0, 0 },
        };

        const dynamic_states: []const vk.DynamicState = &.{
            .viewport, .scissor,
        };
        const dynamic_state = vk.PipelineDynamicStateCreateInfo{
            .dynamic_state_count = @intCast(dynamic_states.len),
            .p_dynamic_states = dynamic_states.ptr,
        };

        self.pipeline_layout = try self.device.createPipelineLayout(&vk.PipelineLayoutCreateInfo{
            .set_layout_count = 1,
            .p_set_layouts = &.{self.descriptor_set_layout},
        }, null);

        const GraphicsPipelineCreateChain = struct {
            vk.GraphicsPipelineCreateInfo,
            vk.PipelineRenderingCreateInfo,
        };

        const surface_format = try swapchain.findSurfaceFormat(
            self.instance,
            self.physical_device,
            self.surface,
            allocator,
        );

        const depth_format = try findDepthFormat(self.instance, self.physical_device);

        var graphics_pipeline_create_info = GraphicsPipelineCreateChain{
            vk.GraphicsPipelineCreateInfo{
                .stage_count = @intCast(shader_stages.len),
                .p_stages = shader_stages.ptr,
                .p_vertex_input_state = &vertex_input_state,
                .p_input_assembly_state = &input_assembly_state,
                .p_viewport_state = &viewport_state,
                .p_rasterization_state = &rasterization_state,
                .p_multisample_state = &multisampling_state,
                .p_depth_stencil_state = &depth_stencil_state,
                .p_color_blend_state = &color_blend_state,
                .p_dynamic_state = &dynamic_state,
                .layout = self.pipeline_layout,
                .subpass = 0,
                .base_pipeline_index = -1,
            },
            vk.PipelineRenderingCreateInfo{
                .view_mask = 0,
                .color_attachment_count = 1,
                .p_color_attachment_formats = &.{surface_format.format},
                .depth_attachment_format = depth_format,
                .stencil_attachment_format = .undefined,
            },
        };
        util.chain_tuple(&graphics_pipeline_create_info);

        _ = try self.device.createGraphicsPipelines(
            .null,
            &.{graphics_pipeline_create_info[0]},
            null,
            @ptrCast(&self.pipeline),
        );
    }

    fn createCommandPools(self: *Self) !void {
        self.graphics_command_pool = try self.device.createCommandPool(&vk.CommandPoolCreateInfo{
            .flags = .{ .reset_command_buffer = true },
            .queue_family_index = self.queue_allocation.graphics_queue.family,
        }, null);
        errdefer self.device.destroyCommandPool(self.graphics_command_pool, null);

        self.transfer_command_pool = try self.device.createCommandPool(&vk.CommandPoolCreateInfo{
            .flags = .{ .transient = true, .reset_command_buffer = true },
            .queue_family_index = self.queue_allocation.transfer_queue.family,
        }, null);
        errdefer self.device.destroyCommandPool(self.transfer_command_pool, null);
    }

    fn getRecommendedLayers(self: *const Self, allocator: Allocator) ![][*:0]const u8 {
        var layers: std.ArrayList([*:0]const u8) = .empty;

        if (debug) {
            try layers.append(allocator, "VK_LAYER_KHRONOS_validation");
        }

        const layer_properties = try self.vkb.enumerateInstanceLayerPropertiesAlloc(allocator);

        if (debug) {
            log.debug("Supported instance layers:", .{});
            for (layer_properties) |layer| {
                const version: vk.Version = @fromBackingInt(layer.spec_version);
                log.debug(
                    "Instance layer: '{s}', version: {d}.{d}.{d}",
                    .{ std.mem.sliceTo(&layer.layer_name, 0), version.major, version.minor, version.patch },
                );
            }

            log.debug("Wanted instance layers:", .{});
            for (layers.items) |layer| {
                log.debug("Instance layer: '{s}'", .{layer});
            }
        }

        var supported_layers: std.ArrayList([*:0]const u8) = .empty;

        for (layers.items) |layer| {
            const layer_span = std.mem.span(layer);

            for (layer_properties) |layer_prop| {
                const layer_prop_name = std.mem.sliceTo(&layer_prop.layer_name, 0);

                if (std.mem.eql(u8, layer_span, layer_prop_name)) {
                    try supported_layers.append(allocator, layer);
                    break;
                }
            } else {
                log.debug("Layer {s} is not supported", .{layer_span});
            }
        }

        return supported_layers.items;
    }

    const DeviceCanidate = struct {
        pdev: vk.PhysicalDevice,
        type: vk.PhysicalDeviceType,
        has_anisotropy: bool,
        has_fifo_latest_ready: bool,
        extensions: std.ArrayList([*:0]const u8),
        queues: QueueAllocation,

        fn score(self: *const DeviceCanidate) u32 {
            var running_score: u32 = 0;

            if (self.type == .discrete_gpu) running_score += 100;
            if (self.has_anisotropy) running_score += 75;
            if (self.has_fifo_latest_ready) running_score += 60;

            running_score += self.queues.score();

            return running_score;
        }
    };

    pub const QueueAllocation = struct {
        const Queue = struct {
            family: u32,
            index: u32,
        };

        present_queue: Queue,
        graphics_queue: Queue,
        transfer_queue: Queue,

        fn score(self: *const QueueAllocation) u32 {
            _ = self; // autofix
            return 120;
        }

        fn getCreateInfo(self: *const QueueAllocation, allocator: Allocator) ![]vk.DeviceQueueCreateInfo {
            var queues_creation_info: std.AutoArrayHashMapUnmanaged(u32, vk.DeviceQueueCreateInfo) = .empty;
            try queues_creation_info.ensureTotalCapacity(allocator, 3);

            {
                const priorities = try allocator.alloc(f32, self.transfer_queue.index + 1);
                priorities[self.transfer_queue.index] = 0;

                queues_creation_info.putAssumeCapacity(self.transfer_queue.family, vk.DeviceQueueCreateInfo{
                    .queue_family_index = self.transfer_queue.family,
                    .queue_count = self.transfer_queue.index + 1,
                    .p_queue_priorities = priorities.ptr,
                });
            }
            const graphics_put = queues_creation_info.getOrPutAssumeCapacity(self.graphics_queue.family);
            if (graphics_put.found_existing) {
                @constCast(graphics_put.value_ptr.p_queue_priorities)[self.graphics_queue.index] = 1;
            } else {
                const priorities = try allocator.alloc(f32, self.graphics_queue.index + 1);
                priorities[self.graphics_queue.index] = 1;

                graphics_put.value_ptr.* = vk.DeviceQueueCreateInfo{
                    .queue_family_index = self.graphics_queue.family,
                    .queue_count = self.graphics_queue.index + 1,
                    .p_queue_priorities = priorities.ptr,
                };
            }

            const present_put = queues_creation_info.getOrPutAssumeCapacity(self.present_queue.family);
            if (present_put.found_existing) {
                @constCast(present_put.value_ptr.p_queue_priorities)[self.present_queue.index] = 1;
            } else {
                const priorities = try allocator.alloc(f32, self.present_queue.index + 1);
                priorities[self.present_queue.index] = 1;

                present_put.value_ptr.* = vk.DeviceQueueCreateInfo{
                    .queue_family_index = self.present_queue.family,
                    .queue_count = self.present_queue.index + 1,
                    .p_queue_priorities = priorities.ptr,
                };
            }

            return queues_creation_info.values();
        }

        pub fn getSwapchainFamilies(self: *const QueueAllocation, allocator: Allocator) ![]u32 {
            const len: u2 = if (self.present_queue.family == self.graphics_queue.family) 1 else 2;

            const queue_families = try allocator.alloc(u32, len);

            queue_families[0] = self.present_queue.family;
            // if len = 1 then 1 % 1 = 0, if len = 2 then 1 % 2 = 1
            // so in both cases it sets the correct index to the graphics_queue family
            queue_families[1 % len] = self.graphics_queue.family;

            return queue_families;
        }

        pub fn getBufferFamiles(self: *const QueueAllocation, allocator: Allocator) ![]u32 {
            const len: u2 = if (self.graphics_queue.family == self.transfer_queue.family) 1 else 2;

            const queue_families = try allocator.alloc(u32, len);

            queue_families[0] = self.graphics_queue.family;
            // if len = 1 then 1 % 1 = 0, if len = 2 then 1 % 2 = 1
            // so in both cases it sets the correct index to the graphics_queue family
            queue_families[1 % len] = self.transfer_queue.family;

            return queue_families;
        }
    };

    fn isDeviceSuitable(self: *const Self, physical_device: vk.PhysicalDevice, allocator: Allocator) !DeviceCanidate {
        var properties2: vk.PhysicalDeviceProperties2 = .{ .properties = undefined };
        self.instance.getPhysicalDeviceProperties2(physical_device, &properties2);
        const properties = properties2.properties;

        log.debug("Trying device: {s}", .{std.mem.sliceTo(&properties.device_name, 0)});

        const supports_vulkan_1_3 = properties.api_version >= @backingInt(vk.API_VERSION_1_3);
        if (!supports_vulkan_1_3) {
            log.debug("Does not support Vulkan 1.3", .{});
            return error.UnsupportedVulkanVersion;
        }

        var supported_extensions = self.checkDeviceExtensions(physical_device, allocator) catch |err| {
            log.debug("Does not support required extensions", .{});
            return err;
        };
        errdefer supported_extensions.deinit(allocator);

        const PhysicalDeviceFeatureChain = struct {
            vk.PhysicalDeviceFeatures2,
            vk.PhysicalDeviceVulkan13Features,
            vk.PhysicalDevicePresentModeFifoLatestReadyFeaturesKHR,
            vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT,
        };

        var feature_chain = PhysicalDeviceFeatureChain{
            .{ .features = undefined },
            .{},
            .{},
            .{},
        };
        util.chain_tuple(&feature_chain);

        self.instance.getPhysicalDeviceFeatures2(physical_device, &feature_chain[0]);
        // zig fmt: off
        const base, 
        const vulkan_13, 
        const present_mode,
        const dynamic_state =
            feature_chain;
        // zig fmt: on

        const supports_required_features =
            vulkan_13.dynamic_rendering == .true and
            vulkan_13.synchronization_2 == .true and
            dynamic_state.extended_dynamic_state == .true;
        if (!supports_required_features) {
            log.debug("Does not support required features", .{});
            return error.DeviceFeaturesNotSupported;
        }

        if (try self.findQueueFamilies(physical_device)) |queues| {
            log.debug("Found possible physical device", .{});
            return DeviceCanidate{
                .pdev = physical_device,
                .type = properties.device_type,
                .has_anisotropy = base.features.sampler_anisotropy == .true,
                .has_fifo_latest_ready = present_mode.present_mode_fifo_latest_ready == .true,
                .extensions = supported_extensions,
                .queues = queues,
            };
        } else {
            log.debug("Does not have the right queue families", .{});
            return error.QueuesNotSupported;
        }
    }

    fn checkDeviceExtensions(
        self: *const Self,
        physical_device: vk.PhysicalDevice,
        allocator: Allocator,
    ) !std.ArrayList([*:0]const u8) {
        var required_extensions: std.ArrayList([*:0]const u8) = .empty;
        errdefer required_extensions.deinit(allocator);

        var wanted_extensions: std.ArrayList([*:0]const u8) = .empty;
        defer wanted_extensions.deinit(allocator);

        try required_extensions.append(allocator, vk.device_extensions.khr_swapchain.name);
        try wanted_extensions.append(allocator, vk.device_extensions.khr_present_mode_fifo_latest_ready.name);

        const extension_properties = try self.instance.enumerateDeviceExtensionPropertiesAlloc(
            physical_device,
            null,
            allocator,
        );
        defer allocator.free(extension_properties);

        for (required_extensions.items) |ext| {
            const ext_span = std.mem.span(ext);
            for (extension_properties) |ext_prop| {
                const ext_prop_name = std.mem.sliceTo(&ext_prop.extension_name, 0);

                if (std.mem.eql(u8, ext_span, ext_prop_name)) {
                    break;
                }
            } else {
                log.err("Extension {s} is not supported", .{ext_span});
                return error.ExtensionNotSupported;
            }
        }

        for (wanted_extensions.items) |ext| {
            const ext_span = std.mem.span(ext);
            for (extension_properties) |ext_prop| {
                const ext_prop_name = std.mem.sliceTo(&ext_prop.extension_name, 0);

                if (std.mem.eql(u8, ext_span, ext_prop_name)) {
                    try required_extensions.append(allocator, ext);
                    break;
                }
            } else {
                log.debug("Extension {s} is not supported", .{ext_span});
            }
        }

        return required_extensions;
    }

    fn findQueueFamilies(self: *const Self, physical_device: vk.PhysicalDevice) !?QueueAllocation {
        const allocator = self.heap.allocator();
        defer _ = self.heap.reset(.retain_capacity);

        const queue_families = try self.instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(physical_device, allocator);

        var present_queue: ?QueueAllocation.Queue = null;
        var graphics_queue: ?QueueAllocation.Queue = null;
        var transfer_queue: ?QueueAllocation.Queue = null;

        for (queue_families, 0..) |family, i| {
            const family_index: u32 = @intCast(i);
            var family_usage_count: u2 = 0;

            const supports_surface = self.instance.getPhysicalDeviceSurfaceSupportKHR(
                physical_device,
                family_index,
                self.surface,
            ) catch .false;

            if (graphics_queue == null and family.queue_flags.graphics) {
                graphics_queue = .{
                    .family = family_index,
                    .index = family_usage_count,
                };
                family_usage_count += 1;
            }

            if (present_queue == null and supports_surface == .true and family.queue_count > family_usage_count) {
                present_queue = .{
                    .family = family_index,
                    .index = family_usage_count,
                };
                family_usage_count += 1;
            }

            if (transfer_queue == null and family.queue_flags.graphics and
                family.queue_flags.transfer and family.queue_count > family_usage_count)
            {
                transfer_queue = .{
                    .family = family_index,
                    .index = family_usage_count,
                };
            }
        }

        if (present_queue != null and graphics_queue != null and transfer_queue != null) {
            return QueueAllocation{
                .present_queue = present_queue.?,
                .graphics_queue = graphics_queue.?,
                .transfer_queue = transfer_queue.?,
            };
        }

        return null;
    }

    fn deinitVulkan(self: *const Self) void {
        if (self.staging_buffer) |staging_buffer| {
            staging_buffer.deinit(self.device);
        }

        self.device.destroyCommandPool(self.transfer_command_pool, null);
        self.device.destroyCommandPool(self.graphics_command_pool, null);

        self.device.destroyPipeline(self.pipeline, null);
        self.device.destroyPipelineLayout(self.pipeline_layout, null);

        self.gpa.free(self.descriptor_sets);
        self.device.destroyDescriptorPool(self.descriptor_pool, null);
        self.device.destroyDescriptorSetLayout(self.descriptor_set_layout, null);

        self.device.destroyDevice(null);
        self.gpa.destroy(self.device.wrapper);

        self.instance.destroySurfaceKHR(self.surface, null);

        if (debug)
            self.instance.destroyDebugUtilsMessengerEXT(self.debug_Messenger, null);
        self.instance.destroyInstance(null);
        self.gpa.destroy(self.instance.wrapper);
    }
};

pub const UpdateDescriptorInfo = struct {
    const TypeInfo = union(enum) {
        buffer: []const vk.DescriptorBufferInfo,
        image: []const vk.DescriptorImageInfo,
    };

    binding: u32,
    type: vk.DescriptorType,
    info: TypeInfo,
};

pub const BufferInitMultipleInfo = struct {
    vk.DeviceSize,
    vk.BufferUsageFlags,
};

pub fn StagingBufferCopyMultipleInfo(SliceElements: type) type {
    return struct {
        comptime type = SliceElements,
        []SliceElements,
        vk.BufferUsageFlags,
    };
}

pub const LayoutTransitionInfo = struct {
    vk.Image,
    vk.ImageLayout,
    vk.ImageLayout,
    vk.PipelineStageFlags2,
    vk.AccessFlags2,
    vk.PipelineStageFlags2,
    vk.AccessFlags2,
    vk.ImageAspectFlags,
    u32,
    u32,
};

pub fn findSampleCount(
    instance: vk.InstanceProxy,
    physical_device: vk.PhysicalDevice,
) vk.SampleCountFlags {
    const properties = instance.getPhysicalDeviceProperties(physical_device);
    const counts: vk.SampleCountFlags = @fromBackingInt(@backingInt(properties.limits.framebuffer_color_sample_counts) &
        @backingInt(properties.limits.framebuffer_depth_sample_counts));

    if (counts.@"4") return .{ .@"4" = true };
    if (counts.@"2") return .{ .@"2" = true };
    return .{ .@"1" = true };
}

pub fn findDepthFormat(instance: vk.InstanceProxy, physical_device: vk.PhysicalDevice) !vk.Format {
    return findSupportedFormat(instance, physical_device, &.{
        .d16_unorm,
        .d16_unorm_s8_uint,
        .d24_unorm_s8_uint,
        .d32_sfloat,
        .d32_sfloat_s8_uint,
    }, .optimal, .{ .depth_stencil_attachment = true }) catch |err| {
        std.log.err("No supported depth format", .{});
        return err;
    };
}

fn findSupportedFormat(
    instance: vk.InstanceProxy,
    physical_device: vk.PhysicalDevice,
    cannidates: []const vk.Format,
    tiling: vk.ImageTiling,
    features: vk.FormatFeatureFlags,
) !vk.Format {
    for (cannidates) |format| {
        const props = instance.getPhysicalDeviceFormatProperties(physical_device, format);

        const linear_features: vk.Flags = @bitCast(props.linear_tiling_features);
        const optimal_features: vk.Flags = @bitCast(props.optimal_tiling_features);
        const features_flags: vk.Flags = @bitCast(features);

        if ((tiling == .linear and (linear_features & features_flags) == features_flags) or
            tiling == .optimal and (optimal_features & features_flags) == features_flags)
        {
            return format;
        }
    } else {
        return error.NoSupportedFormat;
    }
}

pub fn allocateDeviceMemory(
    requirments: vk.MemoryRequirements,
    properties: vk.MemoryPropertyFlags,
    instance: vk.InstanceProxy,
    physical_device: vk.PhysicalDevice,
    device: vk.DeviceProxy,
) !vk.DeviceMemory {
    return try device.allocateMemory(&vk.MemoryAllocateInfo{
        .allocation_size = requirments.size,
        .memory_type_index = try findMemoryType(
            requirments.memory_type_bits,
            properties,
            instance,
            physical_device,
        ),
    }, null);
}

fn findMemoryType(
    type_filter: u32,
    properties: vk.MemoryPropertyFlags,
    instance: vk.InstanceProxy,
    physical_device: vk.PhysicalDevice,
) !u32 {
    const memory_props = instance.getPhysicalDeviceMemoryProperties(physical_device);

    for (memory_props.memory_types[0..memory_props.memory_type_count], 0..) |mem_type, i| {
        if (type_filter & (@as(u32, 1) << @truncate(i)) != 0 and
            mem_type.property_flags.contains(properties))
        {
            return @truncate(i);
        }
    } else {
        return error.NoSuitableMemory;
    }
}

fn debugMessageCallBack(
    message_severity: vk.DebugUtilsMessageSeverityFlagsEXT,
    message_types: vk.DebugUtilsMessageTypeFlagsEXT,
    p_callback_data: ?*const vk.DebugUtilsMessengerCallbackDataEXT,
    _: ?*anyopaque,
) callconv(vk.vulkan_call_conv) vk.Bool32 {
    const default: [*:0]const u8 = "Unrecognized validation layer message";
    const msg = (if (p_callback_data) |cb| cb.p_message else null) orelse default;
    const id_name = (if (p_callback_data) |cb| cb.p_message_id_name else null) orelse default;
    const type_str = if (message_types.general_ext) "general" else if (message_types.validation_ext) "validation" else if (message_types.performance_ext) "performance" else if (message_types.device_address_binding_ext) "device addr" else "unknown";
    const log_callback = std.log.scoped(.vulkan_callback);

    switch (message_severity) {
        .{ .error_ext = true } => log_callback.err("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
        .{ .warning_ext = true } => log_callback.warn("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
        .{ .info_ext = true } => log_callback.info("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
        .{ .verbose_ext = true } => log_callback.debug("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
        else => log_callback.info("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
    }

    if (p_callback_data) |data| {
        if (data.object_count != 0 and data.p_objects != null) {
            const objects = data.p_objects.?[0..data.object_count];
            for (objects) |objc| {
                const name = if (objc.p_object_name) |ptr| std.mem.span(ptr) else "Unnamed";
                std.debug.print("    | {s} 0x{x} {s}\n", .{ @tagName(objc.object_type), objc.object_handle, name });
            }
        }
    }

    if (message_severity.error_ext and !std.mem.eql(u8, std.mem.span(id_name), "Loader Message")) {
        @panic("vulkan error");
    }

    return .false;
}

fn intToString(int: u32, buf: []u8) ![]const u8 {
    return try std.fmt.bufPrint(buf, "{}", .{int});
}

fn extractWriteInfo(info: anytype) struct { u32, vk.DescriptorType, UpdateDescriptorInfo.TypeInfo } {
    const ptr_info = @typeInfo(@TypeOf(info));

    const info_info = @typeInfo(ptr_info.pointer.child);

    if (info_info.@"struct".is_tuple) {
        const third_info = @typeInfo(@TypeOf(info[2]));

        return .{ info[0], info[1], switch (third_info) {
            .@"union" => info[2],
            .array => |array| blk: {
                if (array.child == vk.DescriptorBufferInfo) {
                    break :blk .{ .buffer = &info[2] };
                } else if (array.child == vk.DescriptorImageInfo) {
                    break :blk .{ .image = &info[2] };
                } else unreachable;
            },
            .pointer => |ptr| blk: {
                switch (ptr.size) {
                    .slice => {
                        if (ptr.child == vk.DescriptorBufferInfo) {
                            break :blk .{ .buffer = info[2] };
                        } else if (ptr.child == vk.DescriptorImageInfo) {
                            break :blk .{ .image = info[2] };
                        } else unreachable;
                    },
                    .one => {
                        const child_info = @typeInfo(ptr.child);

                        if (child_info.array.child == vk.DescriptorBufferInfo) {
                            break :blk .{ .buffer = info[2] };
                        } else if (child_info.array.child == vk.DescriptorImageInfo) {
                            break :blk .{ .image = info[2] };
                        } else unreachable;
                    },
                    else => unreachable,
                }
            },
            else => unreachable,
        } };
    } else {
        const casted_info = @as(*const UpdateDescriptorInfo, info);
        return .{
            casted_info.binding,
            casted_info.type,
            casted_info.info,
        };
    }
}

fn validateUpdateDescriptors(infos: anytype) void {
    const tuple_info = @typeInfo(@TypeOf(infos));

    switch (tuple_info) {
        .@"struct" => |info| {
            if (info.is_tuple)
                validateUpdateDescriptorsTuple(infos);
        },
        .array => |arr| {
            if (arr.child != UpdateDescriptorInfo)
                @compileError(@typeName(@TypeOf(infos)) ++ " has to be an array of " ++
                    @typeName(UpdateDescriptorInfo) ++ ", got an array of " ++ @typeName(arr.child));
        },
        else => @compileError(@typeName(@TypeOf(infos)) ++
            " has to be a tuple of tuples or an array of " ++ @typeName(UpdateDescriptorInfo) ++
            ", got a " ++ @tagName(tuple_info)),
    }
}

fn validateUpdateDescriptorsTuple(tuple: anytype) void {
    const tuple_info = @typeInfo(@TypeOf(tuple));

    if (tuple_info != .@"struct") {
        @compileError(@typeName(@TypeOf(tuple)) ++ " has to be a tuple of tuples, got a " ++ @tagName(tuple_info));
    }

    if (!tuple_info.@"struct".is_tuple) {
        @compileError(@typeName(@TypeOf(tuple)) ++ " has to be a tuple of tuples, got a " ++ @tagName(tuple_info));
    }

    comptime var buf: [32]u8 = undefined;

    inline for (tuple_info.@"struct".field_types, 0..) |field_type, i| {
        if (field_type == UpdateDescriptorInfo) continue;

        const field_info = @typeInfo(field_type);
        if (field_info != .@"struct" and field_info.@"struct".is_tuple) {
            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]: " ++
                @typeName(field_type) ++ " has to be a tuple, got a " ++ @tagName(field_info));
        }

        if (field_info.@"struct".field_types.len != 3) {
            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]: " ++
                @typeName(field_type) ++ " has to be a tuple with 3 fields, got a tuple with " ++
                try intToString(field_info.@"struct".field_types.len, &buf) ++ " fields");
        }

        inline for (field_info.@"struct".field_types, 0..) |tuple_field_type, j| {
            switch (j) {
                0 => {
                    const tuple_field_info = @typeInfo(tuple_field_type);
                    switch (tuple_field_info) {
                        .int => |int| {
                            if (int.signedness == .signed) {
                                @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++ @typeName(tuple_field_type) ++
                                    " has to be an u32 or smaller, got a signed " ++ @tagName(tuple_field_info));
                            } else if (int.bits > 32) {
                                @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++
                                    @typeName(tuple_field_type) ++
                                    " has to be an u32 or smaller, got a u" ++
                                    try intToString(tuple_field_info.int.bits, &buf));
                            }
                        },
                        .comptime_int => {},
                        else => {
                            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                "[" ++ try intToString(j, &buf) ++ "]: " ++
                                @typeName(tuple_field_type) ++
                                " has to be an u64 or smaller, got a " ++ @tagName(tuple_field_info));
                        },
                    }
                },
                1 => {
                    const ExpectedType = vk.DescriptorType;
                    if (tuple_field_type != ExpectedType) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be an " ++ @typeName(ExpectedType));
                    }
                },
                2 => {
                    const tuple_field_info = @typeInfo(tuple_field_type);
                    switch (tuple_field_info) {
                        .array => |array| {
                            if (array.child != vk.DescriptorBufferInfo and array.child != vk.DescriptorImageInfo) {
                                @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++
                                    @typeName(tuple_field_type) ++ " has to be an array or slice of " ++
                                    @typeName(vk.DescriptorBufferInfo) ++ " or " ++ @typeName(vk.DescriptorImageInfo));
                            }
                        },
                        .pointer => |ptr| {
                            switch (ptr.size) {
                                .slice => {
                                    if (ptr.child != vk.DescriptorBufferInfo and ptr.child != vk.DescriptorImageInfo) {
                                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                                            @typeName(tuple_field_type) ++ " has to be an array or slice of " ++
                                            @typeName(vk.DescriptorBufferInfo) ++ " or " ++ @typeName(vk.DescriptorImageInfo));
                                    }
                                },
                                .one => {
                                    const child_info = @typeInfo(ptr.child);

                                    if (child_info != .array) {
                                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                                            @typeName(tuple_field_type) ++ " has to be an array or slice of " ++
                                            @typeName(vk.DescriptorBufferInfo) ++ " or " ++ @typeName(vk.DescriptorImageInfo));
                                    }

                                    const array_info = child_info.array;

                                    if (array_info.child != vk.DescriptorBufferInfo and array_info.child != vk.DescriptorImageInfo) {
                                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                                            @typeName(tuple_field_type) ++ " has to be an array or slice of " ++
                                            @typeName(vk.DescriptorBufferInfo) ++ " or " ++ @typeName(vk.DescriptorImageInfo));
                                    }
                                },
                                else => @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++
                                    @typeName(tuple_field_type) ++ " has to be an array or slice of " ++
                                    @typeName(vk.DescriptorBufferInfo) ++ " or " ++ @typeName(vk.DescriptorImageInfo)),
                            }
                        },
                        else => {
                            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                "[" ++ try intToString(j, &buf) ++ "]: " ++
                                @typeName(tuple_field_type) ++ " has to be an array or slice of " ++
                                @typeName(vk.DescriptorBufferInfo) ++ " or " ++ @typeName(vk.DescriptorImageInfo));
                        },
                    }
                },
                else => unreachable,
            }
        }
    }
}

fn validateTransitionImageLayouts(infos: anytype) void {
    const tuple_info = @typeInfo(@TypeOf(infos));

    switch (tuple_info) {
        .@"struct" => |info| {
            if (info.is_tuple)
                validateTransitionImageLayoutsTuple(infos);
        },
        .array => |arr| {
            if (arr.child != LayoutTransitionInfo)
                @compileError(@typeName(@TypeOf(infos)) ++ " has to be an array of " ++
                    @typeName(LayoutTransitionInfo) ++ ", got an array of " ++ @typeName(arr.child));
        },
        else => @compileError(@typeName(@TypeOf(infos)) ++
            " has to be a tuple of tuples or an array of " ++ @typeName(LayoutTransitionInfo) ++
            ", got a " ++ @tagName(tuple_info)),
    }
}

fn validateTransitionImageLayoutsTuple(tuple: anytype) void {
    const tuple_info = @typeInfo(@TypeOf(tuple));

    if (tuple_info != .@"struct") {
        @compileError(@typeName(@TypeOf(tuple)) ++ " has to be a tuple of tuples, got a " ++ @tagName(tuple_info));
    }

    if (!tuple_info.@"struct".is_tuple) {
        @compileError(@typeName(@TypeOf(tuple)) ++ " has to be a tuple of tuples, got a " ++ @tagName(tuple_info));
    }

    comptime var buf: [32]u8 = undefined;

    inline for (tuple_info.@"struct".field_types, 0..) |field_type, i| {
        if (field_type == LayoutTransitionInfo) continue;

        const field_info = @typeInfo(field_type);
        if (field_info != .@"struct" and field_info.@"struct".is_tuple) {
            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]: " ++
                @typeName(field_type) ++ " has to be a tuple, got a " ++ @tagName(field_info));
        }

        if (field_info.@"struct".field_types.len != 10) {
            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]: " ++
                @typeName(field_type) ++ " has to be a tuple with 10 fields, got a tuple with " ++
                try intToString(field_info.@"struct".field_types.len, &buf) ++ " fields");
        }

        inline for (field_info.@"struct".field_types, 0..) |tuple_field_type, j| {
            switch (j) {
                0 => {
                    const ExpectedType = vk.Image;
                    if (tuple_field_type != ExpectedType) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be an " ++ @typeName(ExpectedType));
                    }
                },
                1, 2 => {
                    const ExpectedType = vk.ImageLayout;
                    if (tuple_field_type != ExpectedType) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be an " ++ @typeName(ExpectedType));
                    }
                },
                3, 5 => {
                    const ExpectedType = vk.PipelineStageFlags2;
                    if (tuple_field_type != ExpectedType) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be an " ++ @typeName(ExpectedType));
                    }
                },
                4, 6 => {
                    const ExpectedType = vk.AccessFlags2;
                    if (tuple_field_type != ExpectedType) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be an " ++ @typeName(ExpectedType));
                    }
                },
                7 => {
                    const ExpectedType = vk.ImageAspectFlags;
                    if (tuple_field_type != ExpectedType) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be an " ++ @typeName(ExpectedType));
                    }
                },
                8, 9 => {
                    const tuple_field_info = @typeInfo(tuple_field_type);
                    switch (tuple_field_info) {
                        .int => |int| {
                            if (int.signedness == .signed) {
                                @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++ @typeName(tuple_field_type) ++
                                    " has to be an u64 or smaller, got a signed " ++ @tagName(tuple_field_info));
                            } else if (int.bits > 64) {
                                @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++
                                    @typeName(tuple_field_type) ++
                                    " has to be an u64 or smaller, got a u" ++
                                    try intToString(tuple_field_info.int.bits, &buf));
                            }
                        },
                        .comptime_int => {},
                        else => {
                            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                "[" ++ try intToString(j, &buf) ++ "]: " ++
                                @typeName(tuple_field_type) ++
                                " has to be an u64 or smaller, got a " ++ @tagName(tuple_field_info));
                        },
                    }
                },
                else => unreachable,
            }
        }
    }
}

fn validateBufferInitTuple(tuple: anytype) void {
    const tuple_info = @typeInfo(@TypeOf(tuple));

    if (tuple_info != .@"struct") {
        @compileError(@typeName(@TypeOf(tuple)) ++ " has to be a tuple of tuples, got a " ++ @tagName(tuple_info));
    }

    if (!tuple_info.@"struct".is_tuple) {
        @compileError(@typeName(@TypeOf(tuple)) ++ " has to be a tuple of tuples, got a " ++ @tagName(tuple_info));
    }

    comptime var buf: [32]u8 = undefined;

    inline for (tuple_info.@"struct".field_types, 0..) |field_type, i| {
        if (field_type == BufferInitMultipleInfo) continue;

        const field_info = @typeInfo(field_type);
        if (field_info != .@"struct" and field_info.@"struct".is_tuple) {
            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]: " ++
                @typeName(field_type) ++ " has to be a tuple, got a " ++ @tagName(field_info));
        }

        if (field_info.@"struct".field_types.len != 2) {
            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]: " ++
                @typeName(field_type) ++ " has to be a tuple with 2 fields, got a tuple with " ++
                try intToString(field_info.@"struct".field_types.len, &buf) ++ " fields");
        }

        inline for (field_info.@"struct".field_types, 0..) |tuple_field_type, j| {
            switch (j) {
                0 => {
                    const tuple_field_info = @typeInfo(tuple_field_type);
                    switch (tuple_field_info) {
                        .int => |int| {
                            if (int.signedness == .signed) {
                                @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++ @typeName(tuple_field_type) ++
                                    " has to be an u64 or smaller, got a signed " ++ @tagName(tuple_field_info));
                            } else if (int.bits > 64) {
                                @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++
                                    @typeName(tuple_field_type) ++
                                    " has to be an u64 or smaller, got a u" ++
                                    try intToString(tuple_field_info.int.bits, &buf));
                            }
                        },
                        .comptime_int => {},
                        else => {
                            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                "[" ++ try intToString(j, &buf) ++ "]: " ++
                                @typeName(tuple_field_type) ++
                                " has to be an u64 or smaller, got a " ++ @tagName(tuple_field_info));
                        },
                    }
                },
                1 => {
                    if (tuple_field_type != vk.BufferUsageFlags) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be an " ++ @typeName(vk.BufferUsageFlags));
                    }
                },
                else => unreachable,
            }
        }
    }
}

fn validateStagingBufferCopyTuple(tuple: anytype) void {
    const tuple_info = @typeInfo(@TypeOf(tuple));

    if (tuple_info != .@"struct") {
        @compileError(@typeName(@TypeOf(tuple)) ++ " has to be a tuple of tuples, got a " ++ @tagName(tuple_info));
    }

    if (!tuple_info.@"struct".is_tuple) {
        @compileError(@typeName(@TypeOf(tuple)) ++ " has to be a tuple of tuples, got a " ++ @tagName(tuple_info));
    }

    comptime var buf: [32]u8 = undefined;

    inline for (tuple_info.@"struct".field_types, 0..) |field_type, i| {
        const field_info = @typeInfo(field_type);
        if (field_info != .@"struct" and field_info.@"struct".is_tuple) {
            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]: " ++
                @typeName(field_type) ++ " has to be a tuple, got a " ++ @tagName(field_info));
        }

        if (field_info.@"struct".field_types.len != 3) {
            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]: " ++
                @typeName(field_type) ++ " has to be a tuple with 3 fields, got a tuple with " ++
                try intToString(field_info.@"struct".field_types.len, &buf) ++ " fields");
        }

        const SliceElement = tuple[i][0];
        if (field_type == StagingBufferCopyMultipleInfo(SliceElement)) continue;

        inline for (field_info.@"struct".field_types, 0..) |tuple_field_type, j| {
            const tuple_field_info = @typeInfo(tuple_field_type);
            switch (j) {
                0 => {
                    if (tuple_field_info != .type) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be a type, got a " ++
                            @tagName(tuple_field_info));
                    }
                },
                1 => {
                    switch (tuple_field_info) {
                        .pointer => |ptr| {
                            const Child = switch (ptr.size) {
                                .one => blk: {
                                    const child_info = @typeInfo(ptr.child);
                                    if (child_info != .array) {
                                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                                            @typeName(tuple_field_type) ++
                                            " has to be an slice, got a " ++
                                            @tagName(tuple_field_info));
                                    }
                                    break :blk child_info.array.child;
                                },
                                .slice => ptr.child,
                                else => {
                                    @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                        "[" ++ try intToString(j, &buf) ++ "]: " ++
                                        @typeName(tuple_field_type) ++
                                        " has to be an slice, got a " ++
                                        @tagName(tuple_field_info));
                                },
                            };
                            if (Child != SliceElement) {
                                @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                    "[" ++ try intToString(j, &buf) ++ "]: " ++
                                    @typeName(tuple_field_type) ++
                                    " has to be an slice of " ++
                                    @typeName(SliceElement) ++
                                    ", got a slice of " ++ @typeName(ptr.child));
                            }
                        },
                        else => {
                            @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                                "[" ++ try intToString(j, &buf) ++ "]: " ++
                                @typeName(tuple_field_type) ++
                                " has to be a slice, got a " ++
                                @tagName(tuple_field_info));
                        },
                    }
                },
                2 => {
                    if (tuple_field_type != vk.BufferUsageFlags) {
                        @compileError("tuple[" ++ try intToString(i, &buf) ++ "]" ++
                            "[" ++ try intToString(j, &buf) ++ "]: " ++
                            @typeName(tuple_field_type) ++
                            " has to be an " ++ @typeName(vk.BufferUsageFlags));
                    }
                },
                else => unreachable,
            }
        }
    }
}
