const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");

const vk = @import("vulkan");
const glm = @import("glm").as(f32, .Vulkan);
const glfw = @import("glfw");
const stbi = @import("stb_image");
const obj = @import("obj");

const util = @import("util.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const StructureChain = util.StructureChain;
const chain_structures = util.chain_structures;

const use_validation: bool = builtin.mode == .debug;
const use_custom_proc: bool = builtin.target.os.tag == .linux;

const model_path: [:0]const u8 = "models/viking_room.obj";
const texture_path: [:0]const u8 = "textures/viking_room.png";
const max_frames_in_flight: comptime_int = 2;

const Index = u32;
const Vertex = struct {
    pos: float3,
    color: float3,
    tex_coord: float2,

    const float2 = struct { f32, f32 };
    const float3 = struct { f32, f32, f32 };

    const binding_description = vk.VertexInputBindingDescription{
        .binding = 0,
        .stride = @sizeOf(@This()),
        .input_rate = .vertex,
    };

    const attribute_description = [_]vk.VertexInputAttributeDescription{
        .{
            .binding = 0,
            .location = 0,
            .format = .r32g32b32_sfloat,
            .offset = @offsetOf(@This(), "pos"),
        },
        .{
            .binding = 0,
            .location = 1,
            .format = .r32g32b32_sfloat,
            .offset = @offsetOf(@This(), "color"),
        },
        .{
            .binding = 0,
            .location = 2,
            .format = .r32g32_sfloat,
            .offset = @offsetOf(@This(), "tex_coord"),
        },
    };
};

const UniformBufferObject = extern struct {
    model: glm.Mat4 align(16),
    view: glm.Mat4 align(16),
    proj: glm.Mat4 align(16),
};

const Buffer = struct {
    size: vk.DeviceSize = 0,
    handle: vk.Buffer = .null,
    owns_memory: bool = false,
    memory: vk.DeviceMemory = .null,
    data: ?*anyopaque = null,
    mapped_size: vk.DeviceSize = 0,

    fn init(
        size: u64,
        usage: vk.BufferUsageFlags,
        properties: vk.MemoryPropertyFlags,
        app: *const HelloTriangleApp,
    ) !@This() {
        const buffer = try app.device.createBuffer(&vk.BufferCreateInfo{
            .size = size,
            .usage = usage,
            .queue_family_index_count = 1,
            .p_queue_family_indices = &.{app.graphics_queue_index},
            .sharing_mode = .exclusive,
        }, null);
        errdefer app.device.destroyBuffer(buffer, null);

        const mem_requirments = app.device.getBufferMemoryRequirements(buffer);

        const memory = try app.allocate(mem_requirments, properties);

        try app.device.bindBufferMemory(buffer, memory, 0);

        return .{ .size = size, .handle = buffer, .owns_memory = true, .memory = memory };
    }

    fn initBackingBuffer(
        size: u64,
        usage: vk.BufferUsageFlags,
        properties: vk.MemoryPropertyFlags,
        map_memory: bool,
        app: *const HelloTriangleApp,
    ) !struct { vk.DeviceMemory, ?[*]u8 } {
        const buffer = try app.device.createBuffer(&vk.BufferCreateInfo{
            .size = size,
            .usage = usage,
            .queue_family_index_count = 1,
            .p_queue_family_indices = &.{app.graphics_queue_index},
            .sharing_mode = .exclusive,
        }, null);
        defer app.device.destroyBuffer(buffer, null);

        const mem_requirments = app.device.getBufferMemoryRequirements(buffer);

        const memory = try app.allocate(mem_requirments, properties);

        const data = if (map_memory) try app.device.mapMemory(memory, 0, size, .{}) else null;

        return .{ memory, @ptrCast(data) };
    }

    fn allocate(
        size: u64,
        usage: vk.BufferUsageFlags,
        memory: vk.DeviceMemory,
        offset: vk.DeviceSize,
        data_ptr: ?*anyopaque,
        app: *const HelloTriangleApp,
    ) !@This() {
        const buffer = try app.device.createBuffer(&vk.BufferCreateInfo{
            .size = size,
            .usage = usage,
            .queue_family_index_count = 1,
            .p_queue_family_indices = &.{app.graphics_queue_index},
            .sharing_mode = .exclusive,
        }, null);

        try app.device.bindBufferMemory(buffer, memory, offset);

        return .{ .size = size, .handle = buffer, .memory = memory, .data = data_ptr, .mapped_size = if (data_ptr != null) size else 0 };
    }

    fn deinit(self: *Buffer, device: vk.DeviceProxy) void {
        device.destroyBuffer(self.handle, null);
        if (self.owns_memory) {
            self.unmap(device);
            device.freeMemory(self.memory, null);
        }
    }

    fn copyTo(self: *Buffer, SourceType: type, source: []const SourceType) !void {
        if (self.data) |data| {
            if (self.mapped_size < @sizeOf(SourceType) * source.len) {
                return error.InsufficientMappedMemory;
            }

            const dest: [*]SourceType = @ptrCast(@alignCast(data));
            @memcpy(dest, source);
        } else {
            return error.NoMappedMemory;
        }
    }

    fn copyFrom(self: *Buffer, DestType: type, dest: []DestType) !void {
        if (self.data) |data| {
            if (self.mapped_size > @sizeOf(DestType) * dest.len) {
                return error.InsufficientMappedMemory;
            }

            const source: [*]DestType = @ptrCast(@alignCast(data));
            @memcpy(dest, source);
        } else {
            return error.NoMappedMemory;
        }
    }

    fn map(self: *Buffer, offset: u64, size: u64, flags: vk.MemoryMapFlags, device: vk.DeviceProxy) !void {
        std.debug.assert(self.owns_memory);

        if (self.data != null) {
            return error.IsStillMapped;
        }
        self.data = try device.mapMemory(self.memory, offset, size, flags);
        self.mapped_size = size;
    }

    fn unmap(self: *Buffer, device: vk.DeviceProxy) void {
        std.debug.assert(self.owns_memory);

        if (self.data != null) {
            device.unmapMemory(self.memory);
            self.data = null;
            self.mapped_size = 0;
        }
    }
};

const Image = struct {
    handle: vk.Image = .null,
    memory: vk.DeviceMemory = .null,
    memory_requirements: vk.MemoryRequirements = undefined,

    fn init(
        width: u32,
        height: u32,
        depth: u32,
        mip_levels: u32,
        num_samples: vk.SampleCountFlags,
        format: vk.Format,
        tiling: vk.ImageTiling,
        usage: vk.ImageUsageFlags,
        properties: vk.MemoryPropertyFlags,
        app: *const HelloTriangleApp,
    ) !@This() {
        const image = try app.device.createImage(&vk.ImageCreateInfo{
            .image_type = .@"2d",
            .format = format,
            .extent = .{ .width = width, .height = height, .depth = depth },
            .mip_levels = mip_levels,
            .array_layers = 1,
            .samples = num_samples,
            .tiling = tiling,
            .usage = usage,
            .sharing_mode = .exclusive,
            .initial_layout = .undefined,
        }, null);
        errdefer app.device.destroyImage(image, null);

        const mem_requirements = app.device.getImageMemoryRequirements(image);

        const memory = try app.allocate(mem_requirements, properties);

        try app.device.bindImageMemory(image, memory, 0);

        return .{
            .handle = image,
            .memory = memory,
            .memory_requirements = mem_requirements,
        };
    }

    fn recreate(
        self: *Image,
        width: u32,
        height: u32,
        depth: u32,
        mip_levels: u32,
        num_samples: vk.SampleCountFlags,
        format: vk.Format,
        tiling: vk.ImageTiling,
        usage: vk.ImageUsageFlags,
        properties: vk.MemoryPropertyFlags,
        app: *const HelloTriangleApp,
    ) !void {
        app.device.destroyImage(self.handle, null);

        self.handle = try app.device.createImage(&vk.ImageCreateInfo{
            .image_type = .@"2d",
            .format = format,
            .extent = .{ .width = width, .height = height, .depth = depth },
            .mip_levels = mip_levels,
            .array_layers = 1,
            .samples = num_samples,
            .tiling = tiling,
            .usage = usage,
            .sharing_mode = .exclusive,
            .initial_layout = .undefined,
        }, null);
        errdefer app.device.destroyImage(self.handle, null);

        const mem_requirements = app.device.getImageMemoryRequirements(self.handle);

        if (mem_requirements.size > self.memory_requirements.size) {
            app.device.freeMemory(self.memory, null);
            self.memory_requirements = mem_requirements;
            self.memory = try app.allocate(mem_requirements, properties);
        }
        try app.device.bindImageMemory(self.handle, self.memory, 0);
    }

    fn deinit(self: *const Image, device: vk.DeviceProxy) void {
        device.destroyImage(self.handle, null);
        device.freeMemory(self.memory, null);
    }
};

pub const HelloTriangleApp = struct {
    const Self = @This();

    allocator: Allocator,
    io: Io,

    start_time: Io.Clock.Timestamp,

    window: *glfw.Window = undefined,

    vkb: vk.BaseWrapper = undefined,
    instance: vk.InstanceProxy = undefined,
    debug_messenger: if (use_validation) vk.DebugUtilsMessengerEXT else void = undefined,
    surface: vk.SurfaceKHR = .null,

    supports_anisotropy: bool = false,
    supports_sample_shading: bool = false,

    physical_device: vk.PhysicalDevice = undefined,
    msaa_samples: vk.SampleCountFlags = .{ .@"1" = true },
    device: vk.DeviceProxy = undefined,

    staging_buffer: Buffer = .{},

    graphics_queue_index: u32 = std.math.maxInt(u32),
    graphics_queue: vk.QueueProxy = undefined,

    swapchain: vk.SwapchainKHR = .null,
    swapchain_images: []vk.Image = &.{},
    swapchain_surface_format: vk.SurfaceFormatKHR = .{ .format = undefined, .color_space = .srgb_nonlinear_khr },
    swapchain_extent: vk.Extent2D = .{ .width = 0, .height = 0 },
    swapchain_image_views: []vk.ImageView = &.{},

    descriptor_set_layout: vk.DescriptorSetLayout = .null,
    pipeline_layout: vk.PipelineLayout = .null,
    graphics_pipeline: vk.Pipeline = .null,

    color_image: Image = .{},
    color_image_view: vk.ImageView = .null,

    depth_format: vk.Format = .undefined,
    depth_image: Image = .{},
    depth_image_view: vk.ImageView = .null,

    mimpap_levels: u32 = 0,
    texture: Image = .{},
    texture_image_view: vk.ImageView = .null,
    texture_sampler: vk.Sampler = .null,

    vertex_count: u32 = 0,
    index_count: u32 = 0,
    mesh_memory: vk.DeviceMemory = .null,
    vertex_buffer: Buffer = .{},
    index_buffer: Buffer = .{},

    uniform_buffer_memory: vk.DeviceMemory = .null,
    uniform_buffers: [max_frames_in_flight]Buffer = @splat(.{}),

    descriptor_pool: vk.DescriptorPool = .null,
    descriptor_sets: [max_frames_in_flight]vk.DescriptorSet = @splat(.null),

    command_pool: vk.CommandPool = .null,
    command_buffers: [max_frames_in_flight]vk.CommandBuffer = @splat(undefined),
    command_buffer_proxies: [max_frames_in_flight]vk.CommandBufferProxy = @splat(undefined),

    present_complete_semas: [max_frames_in_flight]vk.Semaphore = @splat(.null),
    render_finished_semas: []vk.Semaphore = &.{},
    draw_fences: [max_frames_in_flight]vk.Fence = @splat(.null),
    frame_index: usize = 0,

    framebuffer_resized: bool = false,

    pub fn init(width: u16, height: u16, name: [:0]const u8, allocator: Allocator, io: Io) !Self {
        var self = Self{ .allocator = allocator, .io = io, .start_time = .now(io, .awake) };

        try self.initWindow(width, height, name);
        errdefer self.deinitWindow();

        try self.initVulkan();
        errdefer self.deinitVulkan();

        return self;
    }

    pub fn run(self: *Self) !void {
        std.log.info("Running app", .{});

        self.window.setUserPointer(self);

        self.start_time = .now(self.io, .cpu_process);

        while (!self.window.shouldClose()) {
            glfw.pollEvents();
            try self.drawFrame();
            if (self.framebuffer_resized) {
                try self.recreateSwapchain();
            }
        }
    }

    pub fn deinit(self: *Self) void {
        self.deinitVulkan();
        self.deinitWindow();
    }

    fn initWindow(self: *Self, width: u16, height: u16, name: [:0]const u8) !void {
        try glfw.init();
        errdefer glfw.terminate();

        if (!glfw.isVulkanSupported()) {
            std.log.err("GLFW could not find vulkan\n", .{});
            return error.NoVulkan;
        }

        glfw.windowHint(.client_api, .no_api);
        glfw.windowHint(.resizable, true);

        self.window = try glfw.Window.create(@intCast(width), @intCast(height), name, null, null);
        errdefer self.window.destroy();

        _ = self.window.setFramebufferSizeCallback(&framebuferResizeCallback);
    }

    fn framebuferResizeCallback(window: *glfw.Window, _: c_int, _: c_int) callconv(.c) void {
        const self = window.getUserPointer(Self).?;
        self.framebuffer_resized = true;
    }

    fn initVulkan(self: *Self) !void {
        if (use_custom_proc) {
            try vk_loader.init();
            errdefer vk_loader.deinit();
        }

        self.swapchain = .null;

        try self.createInstance();
        errdefer {
            if (use_validation) {
                self.instance.destroyDebugUtilsMessengerEXT(self.debug_messenger, null);
            }
            self.instance.destroyInstance(null);
            self.allocator.destroy(self.instance.wrapper);
        }

        try self.createSurface();
        errdefer self.instance.destroySurfaceKHR(self.surface, null);

        try self.pickPhysicalDevice();

        try self.createLogicalDevice();
        errdefer {
            self.device.destroyDevice(null);
            self.allocator.destroy(self.device.wrapper);
        }

        _ = try self.createSwapchain();
        errdefer {
            self.allocator.free(self.swapchain_images);
            self.device.destroySwapchainKHR(self.swapchain, null);
        }

        try self.createImageViews();
        errdefer {
            for (self.swapchain_image_views) |image_view| {
                self.device.destroyImageView(image_view, null);
            }
            self.allocator.free(self.swapchain_image_views);
        }

        try self.createDescriptorSetLayout();
        errdefer self.device.destroyDescriptorSetLayout(self.descriptor_set_layout, null);

        try self.createGraphicsPipeline();
        errdefer {
            self.device.destroyPipeline(self.graphics_pipeline, null);
            self.device.destroyPipelineLayout(self.pipeline_layout, null);
        }

        try self.createCommandPool();
        errdefer self.device.destroyCommandPool(self.command_pool, null);

        try self.createColorResources();
        errdefer self.deinitColorResources();

        try self.createDepthResources();
        errdefer self.deinitDepthResources();

        try self.createTextureImage();
        errdefer {
            self.staging_buffer.deinit(self.device);
            self.texture.deinit(self.device);
        }

        try self.createTextureImageView();
        errdefer self.device.destroyImageView(self.texture_image_view, null);

        try self.createTextureSampler();
        errdefer self.device.destroySampler(self.texture_sampler, null);

        var vertices, var indices = try self.loadModel();
        defer {
            vertices.deinit(self.allocator);
            indices.deinit(self.allocator);
        }

        try self.createDataBuffers(vertices.items, indices.items);
        errdefer {
            self.index_buffer.deinit(self.device);
            self.vertex_buffer.deinit(self.device);
            self.device.freeMemory(self.mesh_memory, null);
            for (&self.uniform_buffers) |*ubo| {
                ubo.deinit(self.device);
            }
            self.device.freeMemory(self.uniform_buffer_memory, null);
        }

        try self.createDescriptorPool();
        errdefer self.device.destroyDescriptorPool(self.descriptor_pool, null);

        try self.createDescriptorSets();

        try self.createCommandBuffers();
        errdefer self.device.freeCommandBuffers(self.command_pool, &self.command_buffers);

        try self.createSyncObjects();
        errdefer {
            for (self.render_finished_semas) |sema| {
                self.device.destroySemaphore(sema, null);
            }
            self.allocator.free(self.render_finished_semas);

            inline for (0..max_frames_in_flight) |i| {
                self.device.destroySemaphore(self.present_complete_semas[i], null);
                self.device.destroyFence(self.draw_fences[i], null);
            }
        }
    }

    fn createInstance(self: *Self) !void {
        self.vkb = .load(if (use_custom_proc) getInstanceProcAddress else glfw.getInstanceProcAddress);

        const version = try self.vkb.enumerateInstanceVersion();
        const supported_version: vk.Version = @bitCast(version);

        if (supported_version.minor != vk.API_VERSION_1_4.minor) {
            std.log.err("This application requires Vulkan 1.4, max supported version on this device is: {}.{}", .{
                supported_version.major,
                supported_version.minor,
            });
            return error.VulkanNotSupported;
        }

        std.log.debug("Max supported version: {}.{}", .{ supported_version.major, supported_version.minor });

        const debug_create_info = vk.DebugUtilsMessengerCreateInfoEXT{
            .message_severity = .{
                .verbose_ext = true,
                .info_ext = false,
                .warning_ext = true,
                .error_ext = true,
            },
            .message_type = .{
                .general_ext = true,
                .validation_ext = true,
                .performance_ext = true,
            },
            .pfn_user_callback = &debugUtilsMessengerCallback,
            .p_user_data = null,
        };

        const app_info = vk.ApplicationInfo{
            .p_application_name = "Hello Triangle",
            .application_version = vk.makeApiVersion(0, 1, 0, 0).toU32(),
            .p_engine_name = "No Engine",
            .engine_version = vk.makeApiVersion(0, 1, 0, 0).toU32(),
            .api_version = vk.API_VERSION_1_4.toU32(),
        };

        var extensions = try getRequiredInstanceExtensions(self);
        defer extensions.deinit(self.allocator);

        var layers: std.ArrayList([*:0]const u8) = getRequiredLayers(self) catch .empty;
        defer layers.deinit(self.allocator);

        const create_info = vk.InstanceCreateInfo{
            .p_next = if (use_validation) &debug_create_info else null,
            .flags = .{ .enumerate_portability_khr = true },
            .p_application_info = &app_info,
            .enabled_extension_count = @intCast(extensions.items.len),
            .pp_enabled_extension_names = extensions.items.ptr,
            .enabled_layer_count = @intCast(layers.items.len),
            .pp_enabled_layer_names = layers.items.ptr,
        };

        const instance = try self.vkb.createInstance(&create_info, null);

        const vki = try self.allocator.create(vk.InstanceWrapper);
        errdefer self.allocator.destroy(vki);
        vki.* = .load(instance, self.vkb.dispatch.vkGetInstanceProcAddr.?);
        self.instance = .init(instance, vki);
        errdefer self.instance.destroyInstance(null);

        if (use_validation) {
            self.debug_messenger = try self.instance.createDebugUtilsMessengerEXT(&debug_create_info, null);
            errdefer self.instance.destroyDebugUtilsMessengerEXT(self.debug_messenger, null);
        }
    }

    fn createSurface(self: *Self) !void {
        try glfw.createWindowSurface(self.instance.handle, self.window, null, &self.surface);
    }

    fn pickPhysicalDevice(self: *Self) !void {
        const physical_devices = try self.instance.enumeratePhysicalDevicesAlloc(self.allocator);
        defer self.allocator.free(physical_devices);

        if (physical_devices.len == 0) {
            std.log.err("Found no Vulkan capable GPUs", .{});
            return error.NoDevices;
        }

        const SuitablePhysicalDevice = struct {
            pdev: vk.PhysicalDevice,
            supports_anisotropy: bool,
            supports_sample_shading: bool,
        };

        var suitable_pdev: ?SuitablePhysicalDevice = null;

        for (physical_devices) |pdev| {
            const is_suitable, const supports_anisotropy, const supports_sample_shading =
                try self.isDeviceSuitable(pdev);
            if (is_suitable) {
                if (suitable_pdev) |s_pdev| {
                    if ((supports_anisotropy and supports_sample_shading) and
                        !(s_pdev.supports_anisotropy and s_pdev.supports_sample_shading))
                    {
                        suitable_pdev = .{
                            .pdev = pdev,
                            .supports_anisotropy = supports_anisotropy,
                            .supports_sample_shading = supports_sample_shading,
                        };
                    }
                } else {
                    suitable_pdev = .{
                        .pdev = pdev,
                        .supports_anisotropy = supports_anisotropy,
                        .supports_sample_shading = supports_sample_shading,
                    };
                }
            }
        }
        if (suitable_pdev) |s_pdev| {
            self.physical_device = s_pdev.pdev;
            self.supports_anisotropy = s_pdev.supports_anisotropy;
            self.supports_sample_shading = s_pdev.supports_sample_shading;

            std.log.debug(
                "PhysicalDevice found with: anisotropy: {}, sample rate shading: {}",
                .{ self.supports_anisotropy, self.supports_sample_shading },
            );
        } else {
            std.log.err("Found no suitable GPU", .{});
            return error.NoSuitableDevices;
        }

        self.msaa_samples = self.getMaxUsableSampleCount();
    }

    fn createLogicalDevice(self: *Self) !void {
        const queue_family_properties = try self.instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(
            self.physical_device,
            self.allocator,
        );
        defer self.allocator.free(queue_family_properties);

        self.graphics_queue_index = blk: {
            for (queue_family_properties, 0..) |properties, i| {
                const family_index: u32 = @intCast(i);

                const supports_surface = self.instance.getPhysicalDeviceSurfaceSupportKHR(
                    self.physical_device,
                    family_index,
                    self.surface,
                ) catch .false;

                if (properties.queue_flags.graphics and supports_surface == .true) {
                    break :blk family_index;
                }
            } else unreachable;
        };

        const queue_priority: f32 = 0.5;

        const device_queue_create_info = vk.DeviceQueueCreateInfo{
            .queue_family_index = self.graphics_queue_index,
            .queue_count = 1,
            .p_queue_priorities = &.{queue_priority},
        };

        const sample_rate_shading: vk.Bool32 = if (self.supports_sample_shading) .true else .false;
        const sampler_anisotropy: vk.Bool32 = if (self.supports_anisotropy) .true else .false;

        var feature_chain = struct {
            base: vk.PhysicalDeviceFeatures2 = .{ .features = .{} },
            vulkan_1_3: vk.PhysicalDeviceVulkan13Features = .{
                .synchronization_2 = .true,
                .dynamic_rendering = .true,
            },
            extended_dynamic_state: vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT = .{
                .extended_dynamic_state = .true,
            },
        }{};
        chain_structures(&feature_chain);
        feature_chain.base.features.sample_rate_shading = sample_rate_shading;
        feature_chain.base.features.sampler_anisotropy = sampler_anisotropy;

        const required_device_extensions = [_][:0]const u8{vk.device_extensions.khr_swapchain.name};

        const device_create_info: vk.DeviceCreateInfo = .{
            .p_next = &feature_chain.base,
            .queue_create_info_count = 1,
            .p_queue_create_infos = &.{device_queue_create_info},
            .enabled_extension_count = @intCast(required_device_extensions.len),
            .pp_enabled_extension_names = @ptrCast(&required_device_extensions),
        };

        const device = try self.instance.createDevice(self.physical_device, &device_create_info, null);

        const vkd = try self.allocator.create(vk.DeviceWrapper);
        errdefer self.allocator.destroy(vkd);
        vkd.* = .load(device, self.instance.wrapper.dispatch.vkGetDeviceProcAddr.?);
        self.device = .init(device, vkd);
        errdefer self.device.destroyDevice(null);

        const graphics_queue = self.device.getDeviceQueue(self.graphics_queue_index, 0);

        self.graphics_queue = .init(graphics_queue, self.device.wrapper);
    }

    fn createSwapchain(self: *Self) !vk.SwapchainKHR {
        const old_swapchain = self.swapchain;

        const surface_capabilities = try self.instance.getPhysicalDeviceSurfaceCapabilitiesKHR(self.physical_device, self.surface);
        const extent = self.chooswSwapExtent(surface_capabilities);
        const min_image_count = chooseSwapMinImageCount(surface_capabilities);

        const available_formats = try self.instance.getPhysicalDeviceSurfaceFormatsAllocKHR(self.physical_device, self.surface, self.allocator);
        defer self.allocator.free(available_formats);
        const surface_format = chooseSwapSurfaceFormat(available_formats);

        const available_present_modes = try self.instance.getPhysicalDeviceSurfacePresentModesAllocKHR(self.physical_device, self.surface, self.allocator);
        defer self.allocator.free(available_present_modes);
        const present_mode = chooseSwapPresentMode(available_present_modes);

        const swapchain_create_info = vk.SwapchainCreateInfoKHR{
            .surface = self.surface,
            .min_image_count = min_image_count,
            .image_format = surface_format.format,
            .image_color_space = surface_format.color_space,
            .image_extent = extent,
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment = true },
            .image_sharing_mode = .exclusive,
            .pre_transform = surface_capabilities.current_transform,
            .composite_alpha = .{ .opaque_khr = true },
            .present_mode = present_mode,
            .clipped = .true,
            .old_swapchain = old_swapchain,
        };

        self.swapchain = try self.device.createSwapchainKHR(&swapchain_create_info, null);
        errdefer self.device.destroySwapchainKHR(self.swapchain, null);

        self.swapchain_images = try self.device.getSwapchainImagesAllocKHR(self.swapchain, self.allocator);
        errdefer self.allocator.free(self.swapchain_images);

        self.swapchain_surface_format = surface_format;
        self.swapchain_extent = extent;

        return old_swapchain;
    }

    fn createImageView(self: *Self, image: vk.Image, format: vk.Format, aspect_flags: vk.ImageAspectFlags, mip_levels: u32) !vk.ImageView {
        return self.device.createImageView(&.{
            .image = image,
            .view_type = .@"2d",
            .format = format,
            .components = .{
                .r = .identity,
                .g = .identity,
                .b = .identity,
                .a = .identity,
            },
            .subresource_range = .{
                .aspect_mask = aspect_flags,
                .base_mip_level = 0,
                .level_count = mip_levels,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        }, null);
    }

    fn createImageViews(self: *Self) !void {
        self.swapchain_image_views = try self.allocator.alloc(vk.ImageView, self.swapchain_images.len);
        errdefer {
            for (self.swapchain_image_views) |image_view| {
                if (image_view != .null) {
                    self.device.destroyImageView(image_view, null);
                } else break;
            }
            self.allocator.free(self.swapchain_image_views);
        }
        @memset(self.swapchain_image_views, .null);

        const format = self.swapchain_surface_format.format;

        for (self.swapchain_images, 0..) |image, i| {
            self.swapchain_image_views[i] = try self.createImageView(image, format, .{ .color = true }, 1);
        }
    }

    fn createDescriptorSetLayout(self: *Self) !void {
        const bindings = [_]vk.DescriptorSetLayoutBinding{ vk.DescriptorSetLayoutBinding{
            .binding = 0,
            .descriptor_type = .uniform_buffer,
            .descriptor_count = 1,
            .stage_flags = .{ .vertex = true },
        }, vk.DescriptorSetLayoutBinding{
            .binding = 1,
            .descriptor_type = .combined_image_sampler,
            .descriptor_count = 1,
            .stage_flags = .{ .fragment = true },
        } };

        self.descriptor_set_layout = try self.device.createDescriptorSetLayout(&.{
            .binding_count = bindings.len,
            .p_bindings = (&bindings).ptr,
        }, null);
    }

    fn createGraphicsPipeline(self: *Self) !void {
        const shader_module = blk: {
            const shader_path = if (build_options.zig_shader)
                "shaders/zig.spv"
            else
                "shaders/slang.spv";

            const shader_file = try Io.Dir.openFile(Io.Dir.cwd(), self.io, shader_path, .{ .mode = .read_only, .allow_directory = false });
            defer shader_file.close(self.io);

            const shader_file_stat = try shader_file.stat(self.io);

            var shader_mmap = try shader_file.createMemoryMap(self.io, .{
                .len = shader_file_stat.size,
                .protection = .{ .read = true, .write = false },
            });
            defer shader_mmap.destroy(self.io);

            try shader_mmap.read(self.io);

            break :blk try self.createShaderModule(shader_mmap.memory);
        };
        defer self.device.destroyShaderModule(shader_module, null);

        const shader_stages: []const vk.PipelineShaderStageCreateInfo = &.{
            .{
                .stage = .{ .vertex = true },
                .module = shader_module,
                .p_name = "vertMain",
            },
            .{
                .stage = .{ .fragment = true },
                .module = shader_module,
                .p_name = "fragMain",
            },
        };

        const dynamic_states = [_]vk.DynamicState{ .viewport, .scissor };
        const dynamic_state = vk.PipelineDynamicStateCreateInfo{
            .dynamic_state_count = @intCast(dynamic_states.len),
            .p_dynamic_states = (&dynamic_states).ptr,
        };

        const vertex_input_state = vk.PipelineVertexInputStateCreateInfo{
            .vertex_binding_description_count = 1,
            .p_vertex_binding_descriptions = &.{Vertex.binding_description},
            .vertex_attribute_description_count = @intCast(Vertex.attribute_description.len),
            .p_vertex_attribute_descriptions = (&Vertex.attribute_description).ptr,
        };

        const input_assembly_state = vk.PipelineInputAssemblyStateCreateInfo{
            .topology = .triangle_list,
            .primitive_restart_enable = .false,
        };

        const viewport_state = vk.PipelineViewportStateCreateInfo{
            .viewport_count = 1,
            .scissor_count = 1,
        };

        const rasterizer = vk.PipelineRasterizationStateCreateInfo{
            .depth_clamp_enable = .false,
            .rasterizer_discard_enable = .false,
            .polygon_mode = .fill,
            .cull_mode = .{ .back = true },
            .front_face = .counter_clockwise,
            .depth_bias_enable = .false,
            .depth_bias_constant_factor = 0,
            .depth_bias_clamp = 0,
            .depth_bias_slope_factor = 0,
            .line_width = 1.0,
        };

        const multisampling = vk.PipelineMultisampleStateCreateInfo{
            .rasterization_samples = self.msaa_samples,
            .sample_shading_enable = if (self.supports_sample_shading) .true else .false,
            .min_sample_shading = 0.2,
            .alpha_to_coverage_enable = .false,
            .alpha_to_one_enable = .false,
        };

        const depth_stencil = vk.PipelineDepthStencilStateCreateInfo{
            .depth_test_enable = .true,
            .depth_write_enable = .true,
            .depth_compare_op = .less,
            .depth_bounds_test_enable = .false,
            .stencil_test_enable = .false,
            .front = .{
                .fail_op = .zero,
                .compare_mask = 0,
                .compare_op = .never,
                .depth_fail_op = .zero,
                .pass_op = .zero,
                .reference = 0,
                .write_mask = 0,
            },
            .back = .{
                .fail_op = .zero,
                .compare_mask = 0,
                .compare_op = .never,
                .depth_fail_op = .zero,
                .pass_op = .zero,
                .reference = 0,
                .write_mask = 0,
            },
            .min_depth_bounds = 0,
            .max_depth_bounds = 0,
        };

        const color_blend_attachment = vk.PipelineColorBlendAttachmentState{
            .blend_enable = .false,
            .src_color_blend_factor = .zero,
            .dst_color_blend_factor = .zero,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .zero,
            .dst_alpha_blend_factor = .zero,
            .alpha_blend_op = .add,
            .color_write_mask = .{ .r = true, .g = true, .b = true, .a = true },
        };

        const color_blending = vk.PipelineColorBlendStateCreateInfo{
            .logic_op_enable = .false,
            .logic_op = .copy,
            .attachment_count = 1,
            .p_attachments = &.{color_blend_attachment},
            .blend_constants = [_]f32{ 0, 0, 0, 0 },
        };

        const pipeline_layout_info = vk.PipelineLayoutCreateInfo{
            .set_layout_count = 1,
            .p_set_layouts = &.{self.descriptor_set_layout},
            .push_constant_range_count = 0,
        };

        self.pipeline_layout = try self.device.createPipelineLayout(&pipeline_layout_info, null);
        errdefer self.device.destroyPipelineLayout(self.pipeline_layout, null);

        const depth_format = try self.findDepthFormat();

        var pipeline_create_chain = .{
            .graphics_pipeline = vk.GraphicsPipelineCreateInfo{
                .stage_count = 2,
                .p_stages = shader_stages.ptr,
                .p_vertex_input_state = &vertex_input_state,
                .p_input_assembly_state = &input_assembly_state,
                .p_viewport_state = &viewport_state,
                .p_rasterization_state = &rasterizer,
                .p_multisample_state = &multisampling,
                .p_depth_stencil_state = &depth_stencil,
                .p_color_blend_state = &color_blending,
                .p_dynamic_state = &dynamic_state,
                .layout = self.pipeline_layout,
                .subpass = 0,
                .base_pipeline_handle = .null,
                .base_pipeline_index = -1,
            },
            .rendering = vk.PipelineRenderingCreateInfo{
                .view_mask = 0,
                .color_attachment_count = 1,
                .p_color_attachment_formats = &.{self.swapchain_surface_format.format},
                .depth_attachment_format = depth_format,
                .stencil_attachment_format = .undefined,
            },
        };
        chain_structures(&pipeline_create_chain);

        _ = try self.device.createGraphicsPipelines(
            .null,
            &.{pipeline_create_chain.graphics_pipeline},
            null,
            @ptrCast(&self.graphics_pipeline),
        );
        errdefer self.device.destroyPipeline(self.graphics_pipeline, null);
    }

    fn createCommandPool(self: *Self) !void {
        const pool_info = vk.CommandPoolCreateInfo{
            .flags = .{ .reset_command_buffer = true },
            .queue_family_index = self.graphics_queue_index,
        };

        self.command_pool = try self.device.createCommandPool(&pool_info, null);
    }

    fn createColorResources(self: *Self) !void {
        const format = self.swapchain_surface_format.format;
        const width = self.swapchain_extent.width;
        const height = self.swapchain_extent.height;

        self.color_image = try Image.init(
            width,
            height,
            1,
            1,
            self.msaa_samples,
            format,
            .optimal,
            .{ .transient_attachment = true, .color_attachment = true },
            .{ .device_local = true },
            self,
        );
        errdefer self.color_image.deinit(self.device);

        self.color_image_view = try self.createImageView(self.color_image.handle, format, .{ .color = true }, 1);
        errdefer self.device.destroyImageView(self.color_image_view, null);
    }

    fn recreateColorResources(self: *Self) !void {
        const format = self.swapchain_surface_format.format;
        const width = self.swapchain_extent.width;
        const height = self.swapchain_extent.height;

        try self.color_image.recreate(
            width,
            height,
            1,
            1,
            self.msaa_samples,
            format,
            .optimal,
            .{ .transient_attachment = true, .color_attachment = true },
            .{ .device_local = true },
            self,
        );
        errdefer self.color_image.deinit(self.device);

        if (self.color_image_view != .null) {
            self.device.destroyImageView(self.color_image_view, null);
        }
        self.color_image_view = try self.createImageView(self.color_image.handle, format, .{ .color = true }, 1);
    }

    fn createDepthResources(self: *Self) !void {
        const format = try self.findDepthFormat();
        const width = self.swapchain_extent.width;
        const height = self.swapchain_extent.height;

        self.depth_format = format;

        self.depth_image = try Image.init(
            width,
            height,
            1,
            1,
            self.msaa_samples,
            format,
            .optimal,
            .{ .depth_stencil_attachment = true },
            .{ .device_local = true },
            self,
        );
        errdefer self.depth_image.deinit(self.device);

        self.depth_image_view = try self.createImageView(self.depth_image.handle, format, .{ .depth = true }, 1);
        errdefer self.device.destroyImageView(self.depth_image_view, null);
    }

    fn recreateDepthResources(self: *Self) !void {
        const format = self.depth_format;
        const width = self.swapchain_extent.width;
        const height = self.swapchain_extent.height;

        try self.depth_image.recreate(
            width,
            height,
            1,
            1,
            self.msaa_samples,
            format,
            .optimal,
            .{ .depth_stencil_attachment = true },
            .{ .device_local = true },
            self,
        );
        errdefer self.depth_image.deinit(self.device);

        if (self.depth_image_view != .null) {
            self.device.destroyImageView(self.depth_image_view, null);
        }
        self.depth_image_view = try self.createImageView(self.depth_image.handle, format, .{ .depth = true }, 1);
    }

    fn findDepthFormat(self: *const Self) !vk.Format {
        return self.findSupportedFormat(&.{
            .d32_sfloat, .d32_sfloat_s8_uint, .d24_unorm_s8_uint,
        }, .optimal, .{ .depth_stencil_attachment = true }) catch |err| {
            std.log.err("No supported depth format", .{});
            return err;
        };
    }

    fn findSupportedFormat(
        self: *const Self,
        cannidates: []const vk.Format,
        tiling: vk.ImageTiling,
        features: vk.FormatFeatureFlags,
    ) !vk.Format {
        for (cannidates) |format| {
            const props = self.instance.getPhysicalDeviceFormatProperties(self.physical_device, format);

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

    fn createTextureImage(self: *Self) !void {
        var tex_width: c_int = undefined;
        var tex_height: c_int = undefined;
        var tex_channels: c_int = undefined;

        const pixels: ?[*]stbi.stbi_uc = stbi.stbi_load(texture_path, &tex_width, &tex_height, &tex_channels, stbi.STBI_rgb_alpha);
        defer (stbi.stbi_image_free(pixels));
        if (pixels == null) {
            return error.ImageLoadFailed;
        }

        const img_width: u32 = @intCast(tex_width);
        const img_height: u32 = @intCast(tex_height);

        const image_size: vk.DeviceSize = img_width * img_height * stbi.STBI_rgb_alpha;

        self.staging_buffer = try Buffer.init(
            image_size,
            .{ .transfer_src = true },
            .{ .host_visible = true, .host_coherent = true },
            self,
        );

        {
            try self.staging_buffer.map(0, image_size, .{}, self.device);
            defer self.staging_buffer.unmap(self.device);

            try self.staging_buffer.copyTo(stbi.stbi_uc, pixels.?[0..image_size]);
        }

        self.mimpap_levels = @as(u32, @intFromFloat(@floor(@log2(@as(f32, @floatFromInt(@max(tex_width, tex_height))))))) + 1;

        const format = vk.Format.r8g8b8a8_srgb;
        self.texture = try Image.init(
            img_width,
            img_height,
            1,
            self.mimpap_levels,
            .{ .@"1" = true },
            format,
            .optimal,
            .{ .transfer_dst = true, .transfer_src = true, .sampled = true },
            .{ .device_local = true },
            self,
        );
        errdefer self.texture.deinit(self.device);

        const command_buffer = try self.beginSingleTimeCommand();
        self.transitionImageLayout(
            command_buffer,
            self.texture.handle,
            .undefined,
            .transfer_dst_optimal,
            .{ .all_commands = true },
            .{},
            .{ .copy = true },
            .{ .transfer_write = true },
            .{ .color = true },
            self.mimpap_levels,
            0,
        );
        self.copyBufferToImage(command_buffer, self.staging_buffer.handle, self.texture.handle, img_width, img_height);
        try self.generateMipmaps(
            command_buffer,
            self.texture.handle,
            format,
            @intCast(img_width),
            @intCast(img_height),
            self.mimpap_levels,
        );
        const fence = try self.endSingleTimeCommand(command_buffer);
        self.awaitSingleTimeCommand(command_buffer, fence);
    }

    fn generateMipmaps(
        self: *const Self,
        command_buffer: vk.CommandBufferProxy,
        image: vk.Image,
        format: vk.Format,
        tex_width: i32,
        tex_height: i32,
        mimpap_levels: u32,
    ) !void {
        const format_properties = self.instance.getPhysicalDeviceFormatProperties(self.physical_device, format);

        const optimal_tiling_flags: vk.Flags = @bitCast(format_properties.optimal_tiling_features);
        const sample_linear_flag: vk.Flags = @bitCast(vk.FormatFeatureFlags{ .sampled_image_filter_linear = true });

        if (optimal_tiling_flags & sample_linear_flag == 0) {
            return error.LinearSamplingNotSupported;
        }

        var mip_width = tex_width;
        var mip_height = tex_height;

        const log = std.log.scoped(.mipmap_gen);

        self.transitionImageLayout(
            command_buffer,
            image,
            .transfer_dst_optimal,
            .transfer_dst_optimal,
            .{ .copy = true },
            .{ .transfer_write = true },
            .{ .blit = true },
            .{ .transfer_write = true },
            .{ .color = true },
            mimpap_levels,
            0,
        );

        for (1..mimpap_levels) |i| {
            log.debug("generating mipmap level {}", .{i});
            self.transitionImageLayout(
                command_buffer,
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
            );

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

            self.transitionImageLayout(
                command_buffer,
                image,
                .transfer_src_optimal,
                .shader_read_only_optimal,
                .{ .blit = true },
                .{ .transfer_read = true },
                .{ .fragment_shader = true },
                .{ .shader_read = true },
                .{ .color = true },
                1,
                @intCast(i - 1),
            );

            if (1 < mip_width) {
                mip_width = @divFloor(mip_width, 2);
            }
            if (1 < mip_height) {
                mip_height = @divFloor(mip_height, 2);
            }
        }

        self.transitionImageLayout(
            command_buffer,
            image,
            .transfer_dst_optimal,
            .shader_read_only_optimal,
            .{ .blit = true },
            .{ .transfer_write = true },
            .{ .fragment_shader = true },
            .{ .shader_read = true },
            .{ .color = true },
            1,
            mimpap_levels - 1,
        );
    }

    fn createTextureImageView(self: *Self) !void {
        self.texture_image_view = try self.createImageView(self.texture.handle, .r8g8b8a8_srgb, .{ .color = true }, self.mimpap_levels);
    }

    fn createTextureSampler(self: *Self) !void {
        self.texture_sampler = try self.device.createSampler(&vk.SamplerCreateInfo{
            .mag_filter = .linear,
            .min_filter = .linear,
            .mipmap_mode = .linear,
            .address_mode_u = .repeat,
            .address_mode_v = .repeat,
            .address_mode_w = .repeat,
            .mip_lod_bias = 0,
            .anisotropy_enable = if (self.supports_anisotropy) .true else .false,
            .max_anisotropy = if (self.supports_anisotropy) self.instance.getPhysicalDeviceProperties(
                self.physical_device,
            ).limits.max_sampler_anisotropy else 1,
            .compare_enable = .false,
            .compare_op = .never,
            .min_lod = 0,
            .max_lod = vk.LOD_CLAMP_NONE,
            .border_color = .int_opaque_black,
            .unnormalized_coordinates = .false,
        }, null);
    }

    fn loadModel(self: *Self) !struct { std.ArrayListUnmanaged(Vertex), std.ArrayListUnmanaged(Index) } {
        var model = blk: {
            const model_file = try Io.Dir.openFile(Io.Dir.cwd(), self.io, model_path, .{ .mode = .read_only, .allow_directory = false });
            defer model_file.close(self.io);

            const model_file_stat = try model_file.stat(self.io);

            var model_mmap = try model_file.createMemoryMap(self.io, .{
                .len = model_file_stat.size,
                .protection = .{ .read = true, .write = false },
            });
            defer model_mmap.destroy(self.io);

            try model_mmap.read(self.io);

            break :blk try obj.parseObj(self.allocator, model_mmap.memory);
        };
        defer model.deinit(self.allocator);

        var unique_vertices = std.ArrayHashMapUnmanaged(Vertex, Index, HashVertexContex, true).empty;
        defer unique_vertices.deinit(self.allocator);

        try unique_vertices.ensureTotalCapacity(self.allocator, model.vertices.len >> 2);

        var indices = std.ArrayListUnmanaged(Index).empty;
        errdefer indices.deinit(self.allocator);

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
                try indices.append(self.allocator, result.value_ptr.*);
            }
        }

        var vertices = std.ArrayListUnmanaged(Vertex).empty;
        errdefer vertices.deinit(self.allocator);

        try vertices.appendSlice(self.allocator, unique_vertices.keys());

        return .{ vertices, indices };
    }

    fn createDataBuffers(self: *Self, vertices: []const Vertex, indices: []const Index) !void {
        const vertices_size: u64 = @sizeOf(Vertex) * vertices.len;
        const indices_size: u64 = @sizeOf(Index) * indices.len;
        const buffer_size = vertices_size + indices_size;

        std.log.debug("creating vertex buffer of size {} for {} vertices", .{ vertices_size, vertices.len });
        std.log.debug("creating index buffer of size {} for {} indices", .{ indices_size, indices.len });

        if (self.staging_buffer.size < buffer_size) {
            self.staging_buffer.deinit(self.device);
            self.staging_buffer = try Buffer.init(
                buffer_size,
                .{ .transfer_src = true },
                .{ .host_visible = true, .host_coherent = true },
                self,
            );
        }

        {
            try self.staging_buffer.map(0, vertices_size, .{}, self.device);
            defer self.staging_buffer.unmap(self.device);

            try self.staging_buffer.copyTo(Vertex, vertices);
        }

        {
            try self.staging_buffer.map(vertices_size, indices_size, .{}, self.device);
            defer self.staging_buffer.unmap(self.device);

            try self.staging_buffer.copyTo(Index, indices);
        }

        self.mesh_memory, _ = try Buffer.initBackingBuffer(
            buffer_size,
            .{ .vertex_buffer = true, .index_buffer = true, .transfer_dst = true },
            .{ .device_local = true },
            false,
            self,
        );
        errdefer self.device.freeMemory(self.mesh_memory, null);

        self.vertex_buffer = try .allocate(vertices_size, .{
            .vertex_buffer = true,
            .transfer_dst = true,
        }, self.mesh_memory, 0, null, self);
        errdefer self.vertex_buffer.deinit(self.device);

        const command_buffer = try self.beginSingleTimeCommand();

        command_buffer.copyBuffer(self.staging_buffer.handle, self.vertex_buffer.handle, &.{.{
            .src_offset = 0,
            .dst_offset = 0,
            .size = vertices_size,
        }});

        self.index_buffer = try .allocate(indices_size, .{
            .index_buffer = true,
            .transfer_dst = true,
        }, self.mesh_memory, vertices_size, null, self);
        errdefer self.index_buffer.deinit(self.device);

        command_buffer.copyBuffer(self.staging_buffer.handle, self.index_buffer.handle, &.{.{
            .src_offset = vertices_size,
            .dst_offset = 0,
            .size = indices_size,
        }});

        const fence = try self.endSingleTimeCommand(command_buffer);
        defer self.awaitSingleTimeCommand(command_buffer, fence);

        self.vertex_count = @intCast(vertices.len);
        self.index_count = @intCast(indices.len);

        try self.createUniformBuffer();
    }

    fn createUniformBuffer(self: *Self) !void {
        const size: vk.DeviceSize = @sizeOf(UniformBufferObject);
        errdefer {
            for (&self.uniform_buffers) |*ubo| {
                if (ubo.handle != .null) {
                    ubo.deinit(self.device);
                }
            }
        }

        self.uniform_buffer_memory, const data_ptr = try Buffer.initBackingBuffer(
            size * self.uniform_buffers.len,
            .{ .uniform_buffer = true },
            .{ .host_visible = true, .host_coherent = true },
            true,
            self,
        );
        errdefer self.device.freeMemory(self.uniform_buffer_memory, null);

        inline for (&self.uniform_buffers, 0..) |*ubo, i| {
            const offset = size * i;
            ubo.* = try .allocate(
                size,
                .{ .uniform_buffer = true },
                self.uniform_buffer_memory,
                offset,
                data_ptr.? + offset,
                self,
            );
        }
    }

    fn copyBuffer(self: *const Self, src: Buffer, dst: Buffer) !struct { vk.Fence, vk.CommandBuffer } {
        return self.copyBufferOffset(src, 0, dst, 0);
    }

    fn copyBufferOffset(self: *const Self, src: Buffer, src_offset: vk.DeviceSize, dst: Buffer, dst_offset: vk.DeviceSize) !struct { vk.Fence, vk.CommandBuffer } {
        const command_buffer = try self.beginSingleTimeCommand();

        self.device.cmdCopyBuffer(command_buffer, src.handle, dst.handle, &.{.{
            .src_offset = src_offset,
            .dst_offset = dst_offset,
            .size = src.size,
        }});

        const submit_fence = try self.endSingleTimeCommand(command_buffer);

        return .{ submit_fence, command_buffer };
    }

    fn copyBufferToImage(_: *const Self, command_buffer: vk.CommandBufferProxy, buffer: vk.Buffer, image: vk.Image, width: u32, height: u32) void {
        command_buffer.copyBufferToImage2(&vk.CopyBufferToImageInfo2{
            .src_buffer = buffer,
            .dst_image = image,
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
                .image_extent = .{ .width = width, .height = height, .depth = 1 },
            }},
        });
    }

    fn allocate(self: *const Self, requirements: vk.MemoryRequirements, properties: vk.MemoryPropertyFlags) !vk.DeviceMemory {
        return try self.device.allocateMemory(&vk.MemoryAllocateInfo{
            .allocation_size = requirements.size,
            .memory_type_index = try self.findMemoryType(requirements.memory_type_bits, properties),
        }, null);
    }

    fn findMemoryType(self: *const Self, type_filter: u32, properties: vk.MemoryPropertyFlags) !u32 {
        const mem_properties = self.instance.getPhysicalDeviceMemoryProperties(self.physical_device);

        for (mem_properties.memory_types[0..mem_properties.memory_type_count], 0..mem_properties.memory_type_count) |mem_type, i| {
            if (type_filter & @as(u32, 1) << @truncate(i) != 0 and mem_type.property_flags.contains(properties)) {
                return @truncate(i);
            }
        }

        return error.NoSuitableMemoryType;
    }

    fn createDescriptorPool(self: *Self) !void {
        const pool_sizes = [_]vk.DescriptorPoolSize{ vk.DescriptorPoolSize{
            .type = .uniform_buffer,
            .descriptor_count = max_frames_in_flight,
        }, vk.DescriptorPoolSize{
            .type = .combined_image_sampler,
            .descriptor_count = max_frames_in_flight,
        } };

        const pool_info = vk.DescriptorPoolCreateInfo{
            .flags = .{ .free_descriptor_set = true },
            .max_sets = max_frames_in_flight,
            .pool_size_count = pool_sizes.len,
            .p_pool_sizes = (&pool_sizes).ptr,
        };

        self.descriptor_pool = try self.device.createDescriptorPool(&pool_info, null);
    }

    fn createDescriptorSets(self: *Self) !void {
        const layouts: [max_frames_in_flight]vk.DescriptorSetLayout = @splat(self.descriptor_set_layout);
        const alloc_info = vk.DescriptorSetAllocateInfo{
            .descriptor_pool = self.descriptor_pool,
            .descriptor_set_count = layouts.len,
            .p_set_layouts = &layouts,
        };

        try self.device.allocateDescriptorSets(&alloc_info, &self.descriptor_sets);

        const image_info = vk.DescriptorImageInfo{
            .sampler = self.texture_sampler,
            .image_view = self.texture_image_view,
            .image_layout = .shader_read_only_optimal,
        };

        inline for (0..max_frames_in_flight) |i| {
            const buffer_info = vk.DescriptorBufferInfo{
                .buffer = self.uniform_buffers[i].handle,
                .offset = 0,
                .range = @sizeOf(UniformBufferObject),
            };
            const descriptor_write = [2]vk.WriteDescriptorSet{ .{
                .dst_set = self.descriptor_sets[i],
                .dst_binding = 0,
                .dst_array_element = 0,
                .descriptor_count = 1,
                .descriptor_type = .uniform_buffer,
                .p_buffer_info = &.{buffer_info},
                .p_image_info = &.{},
                .p_texel_buffer_view = &.{},
            }, .{
                .dst_set = self.descriptor_sets[i],
                .dst_binding = 1,
                .dst_array_element = 0,
                .descriptor_count = 1,
                .descriptor_type = .combined_image_sampler,
                .p_buffer_info = &.{},
                .p_image_info = &.{image_info},
                .p_texel_buffer_view = &.{},
            } };
            self.device.updateDescriptorSets(&descriptor_write, null);
        }
    }

    fn beginSingleTimeCommand(self: *const Self) !vk.CommandBufferProxy {
        const alloc_info = vk.CommandBufferAllocateInfo{
            .command_pool = self.command_pool,
            .level = .primary,
            .command_buffer_count = 1,
        };

        var command_buffer: vk.CommandBuffer = undefined;

        try self.device.allocateCommandBuffers(&alloc_info, @ptrCast(&command_buffer));

        const proxy = vk.CommandBufferProxy.init(command_buffer, self.device.wrapper);

        try proxy.beginCommandBuffer(&.{
            .flags = .{ .one_time_submit = true },
        });

        return proxy;
    }

    fn endSingleTimeCommand(self: *const Self, command_buffer: vk.CommandBufferProxy) !vk.Fence {
        try command_buffer.endCommandBuffer();

        const submit_fence = try self.device.createFence(&vk.FenceCreateInfo{
            .flags = .{ .signaled = false },
        }, null);

        try self.graphics_queue.submit(&.{vk.SubmitInfo{
            .command_buffer_count = 1,
            .p_command_buffers = &.{command_buffer.handle},
        }}, submit_fence);

        return submit_fence;
    }

    fn awaitSingleTimeCommand(self: *const Self, command_buffer: vk.CommandBufferProxy, fence: vk.Fence) void {
        _ = self.device.waitForFences(&.{fence}, .true, std.math.maxInt(u64)) catch {};
        self.device.freeCommandBuffers(self.command_pool, &.{command_buffer.handle});
        self.device.destroyFence(fence, null);
    }

    fn createCommandBuffers(self: *Self) !void {
        const alloc_info = vk.CommandBufferAllocateInfo{
            .command_pool = self.command_pool,
            .level = .primary,
            .command_buffer_count = max_frames_in_flight,
        };

        try self.device.allocateCommandBuffers(&alloc_info, (&self.command_buffers).ptr);

        inline for (self.command_buffers, &self.command_buffer_proxies) |cmd_buf, *cmd_proxy| {
            cmd_proxy.* = .init(cmd_buf, self.device.wrapper);
        }
    }

    fn createSyncObjects(self: *Self) !void {
        errdefer for (&self.present_complete_semas) |*sema| {
            if (sema.* != .null) {
                self.device.destroySemaphore(sema.*, null);
                sema.* = .null;
            }
        };
        self.render_finished_semas = try self.allocator.alloc(vk.Semaphore, self.swapchain_images.len);
        @memset(self.render_finished_semas, .null);
        errdefer {
            for (self.render_finished_semas) |*sema| {
                if (sema.* != .null) {
                    self.device.destroySemaphore(sema.*, null);
                    sema.* = .null;
                }
            }
            self.allocator.free(self.render_finished_semas);
        }
        errdefer for (&self.draw_fences) |*fence| {
            if (fence.* != .null) {
                self.device.destroyFence(fence.*, null);
                fence.* = .null;
            }
        };

        for (self.render_finished_semas) |*sema| {
            sema.* = try self.device.createSemaphore(&.{}, null);
        }

        inline for (0..max_frames_in_flight) |i| {
            self.present_complete_semas[i] = try self.device.createSemaphore(&.{}, null);
            self.draw_fences[i] = try self.device.createFence(&.{ .flags = .{ .signaled = true } }, null);
        }
    }

    fn recordCommandBuffer(self: *const Self, image_index: u32) !void {
        const command_buffer = self.command_buffer_proxies[self.frame_index];

        try command_buffer.beginCommandBuffer(&vk.CommandBufferBeginInfo{
            .flags = .{ .one_time_submit = true },
        });

        self.transitionImageLayout(
            command_buffer,
            self.swapchain_images[image_index],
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

        self.transitionImageLayout(
            command_buffer,
            self.color_image.handle,
            .undefined,
            .color_attachment_optimal,
            .{ .color_attachment_output = true },
            .{ .color_attachment_write = true },
            .{ .color_attachment_output = true },
            .{ .color_attachment_write = true },
            .{ .color = true },
            1,
            0,
        );

        self.transitionImageLayout(
            command_buffer,
            self.depth_image.handle,
            .undefined,
            .depth_attachment_optimal,
            .{ .early_fragment_tests = true, .late_fragment_tests = true },
            .{ .depth_stencil_attachment_write = true },
            .{ .early_fragment_tests = true, .late_fragment_tests = true },
            .{ .depth_stencil_attachment_write = true },
            .{ .depth = true },
            1,
            0,
        );

        const clear_color = vk.ClearColorValue{ .float_32 = .{ 0, 0, 0, 0 } };
        const clear_depth = vk.ClearDepthStencilValue{ .depth = 1, .stencil = 0 };

        const color_attachment_info = vk.RenderingAttachmentInfo{
            .image_view = self.color_image_view,
            .image_layout = .color_attachment_optimal,
            .load_op = .clear,
            .store_op = .dont_care,
            .clear_value = .{ .color = clear_color },
            .resolve_mode = .{ .average = true },
            .resolve_image_view = self.swapchain_image_views[image_index],
            .resolve_image_layout = .color_attachment_optimal,
        };

        const depth_attachment_info = vk.RenderingAttachmentInfo{
            .image_view = self.depth_image_view,
            .image_layout = .depth_attachment_optimal,
            .load_op = .clear,
            .store_op = .dont_care,
            .clear_value = .{ .depth_stencil = clear_depth },
            .resolve_mode = .{},
            .resolve_image_layout = .undefined,
        };

        const rendering_info = vk.RenderingInfo{
            .render_area = .{ .offset = .{ .x = 0, .y = 0 }, .extent = self.swapchain_extent },
            .layer_count = 1,
            .color_attachment_count = 1,
            .p_color_attachments = &.{color_attachment_info},
            .p_depth_attachment = &depth_attachment_info,
            .view_mask = 0,
        };

        {
            command_buffer.beginRendering(&rendering_info);
            defer command_buffer.endRendering();

            command_buffer.bindPipeline(.graphics, self.graphics_pipeline);

            command_buffer.bindVertexBuffers(0, &.{self.vertex_buffer.handle}, &.{0});
            command_buffer.bindIndexBuffer(self.index_buffer.handle, 0, .uint32);

            command_buffer.bindDescriptorSets(
                .graphics,
                self.pipeline_layout,
                0,
                &.{self.descriptor_sets[self.frame_index]},
                null,
            );

            command_buffer.setViewport(0, &.{.{
                .x = 0,
                .y = 0,
                .width = @floatFromInt(self.swapchain_extent.width),
                .height = @floatFromInt(self.swapchain_extent.height),
                .min_depth = 0,
                .max_depth = 1,
            }});
            command_buffer.setScissor(0, &.{.{
                .offset = .{ .x = 0, .y = 0 },
                .extent = self.swapchain_extent,
            }});

            command_buffer.drawIndexed(self.index_count, 1, 0, 0, 0);
        }

        self.transitionImageLayout(
            command_buffer,
            self.swapchain_images[image_index],
            .color_attachment_optimal,
            .present_src_khr,
            .{ .color_attachment_output = true },
            .{ .color_attachment_write = true },
            .{ .bottom_of_pipe = true },
            .{},
            .{ .color = true },
            1,
            0,
        );

        try command_buffer.endCommandBuffer();
    }

    fn transitionImageLayout(
        _: *const Self,
        command_buffer: vk.CommandBufferProxy,
        image: vk.Image,
        old_layout: vk.ImageLayout,
        new_layout: vk.ImageLayout,
        src_stage_mask: vk.PipelineStageFlags2,
        src_access_mask: vk.AccessFlags2,
        dst_stage_mask: vk.PipelineStageFlags2,
        dst_access_mask: vk.AccessFlags2,
        aspect_flags: vk.ImageAspectFlags,
        mip_levels: u32,
        mip_base: u32,
    ) void {
        const barrier = vk.ImageMemoryBarrier2{
            .src_stage_mask = src_stage_mask,
            .src_access_mask = src_access_mask,
            .dst_stage_mask = dst_stage_mask,
            .dst_access_mask = dst_access_mask,
            .old_layout = old_layout,
            .new_layout = new_layout,
            .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
            .image = image,
            .subresource_range = .{
                .aspect_mask = aspect_flags,
                .base_mip_level = mip_base,
                .level_count = mip_levels,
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

    fn drawFrame(self: *Self) !void {
        _ = try self.device.waitForFences(&.{self.draw_fences[self.frame_index]}, .true, std.math.maxInt(u64));

        const aquire_result = self.device.acquireNextImageKHR(
            self.swapchain,
            std.math.maxInt(u64),
            self.present_complete_semas[self.frame_index],
            .null,
        ) catch |err| {
            if (err == error.OutOfDateKHR) {
                self.framebuffer_resized = true;
                return;
            } else {
                std.log.err("Failed to aquire the next swapchain image", .{});
                return err;
            }
        };
        if (aquire_result.result == .suboptimal_khr) {
            self.framebuffer_resized = true;
        }

        try self.device.resetFences(&.{self.draw_fences[self.frame_index]});

        defer self.frame_index = (self.frame_index + 1) % max_frames_in_flight;

        try self.recordCommandBuffer(aquire_result.image_index);

        try self.updateUniformBuffer(self.frame_index);

        const wait_destination_stage_mask = vk.PipelineStageFlags{ .color_attachment_output = true };

        const submit_info = vk.SubmitInfo{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = &.{self.present_complete_semas[self.frame_index]},
            .p_wait_dst_stage_mask = &.{wait_destination_stage_mask},
            .command_buffer_count = 1,
            .p_command_buffers = &.{self.command_buffer_proxies[self.frame_index].handle},
            .signal_semaphore_count = 1,
            .p_signal_semaphores = &.{self.render_finished_semas[aquire_result.image_index]},
        };

        try self.graphics_queue.submit(&.{submit_info}, self.draw_fences[self.frame_index]);

        const present_info_khr = vk.PresentInfoKHR{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = &.{self.render_finished_semas[aquire_result.image_index]},
            .swapchain_count = 1,
            .p_swapchains = &.{self.swapchain},
            .p_image_indices = &.{aquire_result.image_index},
        };

        const result = self.graphics_queue.presentKHR(&present_info_khr) catch |err| {
            if (err == error.OutOfDateKHR) {
                self.framebuffer_resized = true;
                return;
            } else {
                std.log.err("Failed to aquire the next swapchain image", .{});
                return err;
            }
        };
        if (result == .suboptimal_khr) {
            self.framebuffer_resized = true;
        }
    }

    fn updateUniformBuffer(self: *Self, current_image: usize) !void {
        const time = self.start_time.untilNow(self.io);
        const time_seconds: f64 = @as(f64, @floatFromInt(time.raw.toNanoseconds())) / std.time.ns_per_s;

        const width: f32, const height: f32 = blk: {
            break :blk .{
                @floatFromInt(self.swapchain_extent.width),
                @floatFromInt(self.swapchain_extent.height),
            };
        };

        const ubo = UniformBufferObject{
            .model = glm.Mat4.createAngleAxis(glm.Vec3.unitZ, @floatCast(std.math.degreesToRadians(90.0) * time_seconds)),
            .view = glm.Mat4.createLookAt(glm.Vec3.all(2), glm.Vec3.zero, glm.Vec3.unitZ),
            .proj = glm.Mat4.createPerspective(std.math.degreesToRadians(45), width / height, 0.1, 10),
        };

        try self.uniform_buffers[current_image].copyTo(UniformBufferObject, &.{ubo});
    }

    fn recreateSwapchain(self: *Self) !void {
        defer self.framebuffer_resized = false;

        try self.graphics_queue.waitIdle();

        self.deinitSwapchain(true);

        const old_swapchain = try self.createSwapchain();
        self.device.destroySwapchainKHR(old_swapchain, null);
        try self.createImageViews();
        try self.recreateColorResources();
        try self.recreateDepthResources();
    }

    fn createShaderModule(self: *const Self, code: []const u8) !vk.ShaderModule {
        const shader_create_info = vk.ShaderModuleCreateInfo{
            .code_size = code.len,
            .p_code = @ptrCast(@alignCast(code.ptr)),
        };

        return self.device.createShaderModule(&shader_create_info, null);
    }

    fn chooswSwapExtent(self: *const Self, capabilities: vk.SurfaceCapabilitiesKHR) vk.Extent2D {
        if (capabilities.current_extent.width != std.math.maxInt(u32)) {
            return capabilities.current_extent;
        }

        return blk: {
            const framebuffer_size = self.window.getFramebufferSize();
            const extent = vk.Extent2D{ .width = @intCast(framebuffer_size[0]), .height = @intCast(framebuffer_size[1]) };

            break :blk vk.Extent2D{
                .width = std.math.clamp(extent.width, capabilities.min_image_extent.width, capabilities.max_image_extent.width),
                .height = std.math.clamp(extent.height, capabilities.min_image_extent.height, capabilities.max_image_extent.height),
            };
        };
    }

    fn chooseSwapMinImageCount(capabilities: vk.SurfaceCapabilitiesKHR) u32 {
        if (0 < capabilities.max_image_count and capabilities.max_image_count < capabilities.min_image_count) {
            return capabilities.max_image_count;
        } else {
            return @max(3, capabilities.min_image_count);
        }
    }

    fn chooseSwapSurfaceFormat(available_formats: []const vk.SurfaceFormatKHR) vk.SurfaceFormatKHR {
        std.debug.assert(available_formats.len > 0);

        const found_format = blk: {
            for (available_formats) |format| {
                if (format.format == .b8g8r8a8_srgb and format.color_space == .srgb_nonlinear_khr) {
                    break :blk format;
                }
            } else {
                break :blk available_formats[0];
            }
        };

        return found_format;
    }

    fn chooseSwapPresentMode(available_present_modes: []vk.PresentModeKHR) vk.PresentModeKHR {
        std.debug.assert(available_present_modes.len > 0);

        const found_present_mode: vk.PresentModeKHR = blk: {
            for (available_present_modes) |present_mode| {
                if (present_mode == .mailbox_khr) {
                    break :blk present_mode;
                }
            } else {
                break :blk .fifo_khr;
            }
        };

        return found_present_mode;
    }

    fn getMaxUsableSampleCount(self: *const Self) vk.SampleCountFlags {
        const properties = self.instance.getPhysicalDeviceProperties(self.physical_device);
        const counts: vk.SampleCountFlags = @fromBackingInt(@backingInt(properties.limits.framebuffer_color_sample_counts) &
            @backingInt(properties.limits.framebuffer_depth_sample_counts));

        if (counts.@"64") return .{ .@"64" = true };
        if (counts.@"32") return .{ .@"32" = true };
        if (counts.@"16") return .{ .@"16" = true };
        if (counts.@"8") return .{ .@"8" = true };
        if (counts.@"4") return .{ .@"4" = true };
        if (counts.@"2") return .{ .@"2" = true };
        return .{ .@"1" = true };
    }

    fn getRequiredInstanceExtensions(self: *const Self) !std.ArrayList([*:0]const u8) {
        var extensions: std.ArrayList([*:0]const u8) = .empty;
        errdefer extensions.deinit(self.allocator);

        if (use_validation) {
            try extensions.append(self.allocator, vk.instance_extensions.ext_debug_utils.name);
        }

        try extensions.append(self.allocator, vk.instance_extensions.khr_portability_enumeration.name);

        const glfw_extentions = try glfw.getRequiredInstanceExtensions();
        try extensions.appendSlice(self.allocator, glfw_extentions);

        const extension_properties = try self.vkb.enumerateInstanceExtensionPropertiesAlloc(null, self.allocator);
        defer self.allocator.free(extension_properties);

        std.log.debug("Supported extensions:", .{});
        for (extension_properties) |props| {
            std.log.debug("Extension: '{s}', version: {d}", .{ std.mem.sliceTo(&props.extension_name, 0), props.spec_version });
        }

        std.log.debug("Required extensions count: {d}", .{extensions.items.len});
        for (extensions.items) |extension| {
            std.log.debug("Extension: '{s}'", .{extension});
        }

        for (extensions.items) |extension| {
            const ext_span: []const u8 = std.mem.span(extension);
            for (extension_properties) |prop| {
                const prop_name: []const u8 = std.mem.sliceTo(&prop.extension_name, 0);

                if (std.mem.eql(u8, ext_span, prop_name)) {
                    break;
                }
            } else {
                std.log.err("Extension {s} is not supported", .{ext_span});
                return error.ExtensionNotSupported;
            }
        }

        return extensions;
    }

    fn getRequiredLayers(self: *const Self) !std.ArrayList([*:0]const u8) {
        var layers: std.ArrayList([*:0]const u8) = .empty;
        errdefer layers.deinit(self.allocator);

        if (use_validation) {
            try layers.append(self.allocator, "VK_LAYER_KHRONOS_validation");
        }

        const layer_properties = try self.vkb.enumerateInstanceLayerPropertiesAlloc(self.allocator);
        defer self.allocator.free(layer_properties);

        std.log.debug("Supported layers:", .{});
        for (layer_properties) |props| {
            const version: vk.Version = @bitCast(props.spec_version);
            std.log.debug("Layer: '{s}', version: {d}.{d}.{d}", .{ std.mem.sliceTo(&props.layer_name, 0), version.major, version.minor, version.patch });
        }

        std.log.debug("Required layers count: {d}", .{layers.items.len});
        for (layers.items) |layer| {
            std.log.debug("Layer: '{s}'", .{layer});
        }

        for (layers.items) |layer| {
            const layer_span: []const u8 = std.mem.span(layer);

            for (layer_properties) |prop| {
                const prop_name: []const u8 = std.mem.sliceTo(&prop.layer_name, 0);

                if (std.mem.eql(u8, layer_span, prop_name)) {
                    break;
                }
            } else {
                std.log.warn("Layer {s} is not supported", .{layer_span});
                return error.LayerNotSupported;
            }
        }

        return layers;
    }

    fn isDeviceSuitable(self: *const Self, physical_device: vk.PhysicalDevice) !struct { bool, bool, bool } {
        const properties = self.instance.getPhysicalDeviceProperties(physical_device);

        var feature_chain = struct {
            base: vk.PhysicalDeviceFeatures2 = .{ .features = .{} },
            vulkan_1_3: vk.PhysicalDeviceVulkan13Features = .{},
            extended_dynamic_state: vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT = .{},
        }{};
        chain_structures(&feature_chain);

        self.instance.getPhysicalDeviceFeatures2(physical_device, &feature_chain.base);
        const queue_families = try self.instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(physical_device, self.allocator);
        defer self.allocator.free(queue_families);

        const supports_vulkan_1_4 = properties.api_version >= vk.API_VERSION_1_4.toU32();
        const api_version: vk.Version = @bitCast(properties.api_version);
        if (!supports_vulkan_1_4) {
            std.log.debug("Device doesn't support Vulkan 1.4, max supported is: {d}.{d}", .{ api_version.major, api_version.minor });
        }

        const supports_graphics = blk: {
            for (queue_families, 0..) |queue_family, i| {
                const family_index: u32 = @intCast(i);

                const supports_surface = self.instance.getPhysicalDeviceSurfaceSupportKHR(
                    physical_device,
                    family_index,
                    self.surface,
                ) catch .false;

                if (queue_family.queue_flags.graphics and supports_surface == .true) {
                    break :blk true;
                }
            } else {
                break :blk false;
            }
        };

        const device_extensions = [_][*:0]const u8{vk.device_extensions.khr_swapchain.name};

        const device_extension_properties = try self.instance.enumerateDeviceExtensionPropertiesAlloc(
            physical_device,
            null,
            self.allocator,
        );
        defer self.allocator.free(device_extension_properties);

        const supports_required_extensions = blk: {
            for (device_extensions) |extension| {
                const ext_span: []const u8 = std.mem.span(extension);
                for (device_extension_properties) |prop| {
                    const prop_name: []const u8 = std.mem.sliceTo(&prop.extension_name, 0);

                    if (std.mem.eql(u8, ext_span, prop_name)) {
                        break;
                    }
                } else {
                    break :blk false;
                }
            }

            break :blk true;
        };

        if (!supports_required_extensions) {
            std.log.debug("Device doesn't support the required extensions: ", .{});
            for (device_extensions) |extension| {
                std.log.debug("Device Extension: {s}", .{extension});
            }
        }

        const supports_required_features =
            feature_chain.vulkan_1_3.dynamic_rendering == .true and
            feature_chain.vulkan_1_3.synchronization_2 == .true and
            feature_chain.extended_dynamic_state.extended_dynamic_state == .true;
        if (!supports_required_features) {
            std.log.debug("Device doesn't support the required features", .{});
            std.log.debug("Found features: {}", .{feature_chain});
        }

        const supports_anisotropy = feature_chain.base.features.sampler_anisotropy == .true;
        const supports_sample_shading = feature_chain.base.features.sample_rate_shading == .true;

        if (supports_vulkan_1_4 and supports_graphics and supports_required_extensions and supports_required_features) {
            return .{ true, supports_anisotropy, supports_sample_shading };
        }

        return .{ false, false, false };
    }

    fn deinitWindow(self: *const Self) void {
        self.window.destroy();

        glfw.terminate();
    }

    fn deinitColorResources(self: *const Self) void {
        self.device.destroyImageView(self.color_image_view, null);
        self.color_image.deinit(self.device);
    }

    fn deinitDepthResources(self: *const Self) void {
        self.device.destroyImageView(self.depth_image_view, null);
        self.depth_image.deinit(self.device);
    }

    fn deinitSwapchain(self: *const Self, recreate: bool) void {
        for (self.swapchain_image_views) |image_view| {
            self.device.destroyImageView(image_view, null);
        }
        self.allocator.free(self.swapchain_image_views);

        self.allocator.free(self.swapchain_images);
        if (!recreate) {
            self.device.destroySwapchainKHR(self.swapchain, null);
        }
    }

    fn deinitVulkan(self: *Self) void {
        self.graphics_queue.waitIdle() catch {};
        self.device.deviceWaitIdle() catch {};

        self.staging_buffer.deinit(self.device);

        for (self.render_finished_semas) |sema| {
            self.device.destroySemaphore(sema, null);
        }
        self.allocator.free(self.render_finished_semas);

        inline for (0..max_frames_in_flight) |i| {
            self.device.destroySemaphore(self.present_complete_semas[i], null);
            self.device.destroyFence(self.draw_fences[i], null);
        }

        self.device.freeCommandBuffers(self.command_pool, &self.command_buffers);

        self.device.destroyDescriptorPool(self.descriptor_pool, null);

        for (&self.uniform_buffers) |*ubo| {
            ubo.deinit(self.device);
        }
        self.device.freeMemory(self.uniform_buffer_memory, null);
        self.index_buffer.deinit(self.device);
        self.vertex_buffer.deinit(self.device);
        self.device.freeMemory(self.mesh_memory, null);

        self.device.destroySampler(self.texture_sampler, null);
        self.device.destroyImageView(self.texture_image_view, null);
        self.texture.deinit(self.device);

        self.deinitDepthResources();

        self.deinitColorResources();

        self.device.destroyCommandPool(self.command_pool, null);

        self.device.destroyPipeline(self.graphics_pipeline, null);
        self.device.destroyPipelineLayout(self.pipeline_layout, null);

        self.device.destroyDescriptorSetLayout(self.descriptor_set_layout, null);

        self.deinitSwapchain(false);

        self.device.destroyDevice(null);
        self.allocator.destroy(self.device.wrapper);

        self.instance.destroySurfaceKHR(self.surface, null);

        if (use_validation) {
            self.instance.destroyDebugUtilsMessengerEXT(self.debug_messenger, null);
        }

        self.instance.destroyInstance(null);
        self.allocator.destroy(self.instance.wrapper);

        if (use_custom_proc) {
            vk_loader.deinit();
        }
    }
};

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

const VulkanLoaderState = struct {
    const Self = @This();

    available: bool = false,
    handle: ?*anyopaque = null,
    getInstanceProcAddress: ?vk.PfnGetInstanceProcAddr = null,

    fn init(self: *Self) !void {
        self.handle = std.c.dlopen("libvulkan.so.1", .{
            .LAZY = true,
        });

        self.getInstanceProcAddress = @ptrCast(std.c.dlsym(self.handle, "vkGetInstanceProcAddr"));

        if (self.getInstanceProcAddress != null) {
            self.available = true;
        } else {
            return error.NoVulkan;
        }
    }

    fn deinit(self: *Self) void {
        self.available = false;
        self.getInstanceProcAddress = null;

        _ = std.c.dlclose(self.handle.?);

        self.handle = null;
    }
};
var vk_loader: VulkanLoaderState = .{};

fn getInstanceProcAddress(instance: ?vk.Instance, procname: [*:0]const u8) vk.PfnVoidFunction {
    const procname_slice: []const u8 = std.mem.span(procname);

    if (std.mem.eql(u8, procname_slice, "vkGetInstanceProcAddr")) {
        return @ptrCast(vk_loader.getInstanceProcAddress.?);
    }

    const proc: vk.PfnVoidFunction = vk_loader.getInstanceProcAddress.?(instance, procname);
    return proc orelse @ptrCast(std.c.dlsym(vk_loader.handle, procname));
}

fn debugUtilsMessengerCallback(
    severity: vk.DebugUtilsMessageSeverityFlagsEXT,
    msg_type: vk.DebugUtilsMessageTypeFlagsEXT,
    callback_data: ?*const vk.DebugUtilsMessengerCallbackDataEXT,
    _: ?*anyopaque,
) callconv(vk.vulkan_call_conv) vk.Bool32 {
    const default: [*:0]const u8 = "Unrecognized validation layer message";
    const msg = (if (callback_data) |cb| cb.p_message else null) orelse default;
    const id_name = (if (callback_data) |cb| cb.p_message_id_name else null) orelse default;
    const type_str = if (msg_type.general_ext) "general" else if (msg_type.validation_ext) "validation" else if (msg_type.performance_ext) "performance" else if (msg_type.device_address_binding_ext) "device addr" else "unknown";
    const log = std.log.scoped(.vulkan);
    switch (severity) {
        .{ .error_ext = true } => log.err("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
        .{ .warning_ext = true } => log.warn("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
        .{ .info_ext = true } => log.info("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
        .{ .verbose_ext = true } => log.debug("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
        else => log.info("[{s}, {s}] Message \n{s}", .{ type_str, id_name, msg }),
    }

    if (callback_data) |data| {
        if (data.object_count != 0 and data.p_objects != null) {
            const objects = data.p_objects.?[0..data.object_count];
            for (objects) |objc| {
                const name = if (objc.p_object_name) |ptr| std.mem.span(ptr) else "Unnamed";
                std.debug.print("    | {s} 0x{x} {s}\n", .{ @tagName(objc.object_type), objc.object_handle, name });
            }
        }
    }

    if (severity.error_ext and !std.mem.eql(u8, std.mem.span(id_name), "Loader Message")) {
        @panic("vulkan error");
    }

    return .false;
}
