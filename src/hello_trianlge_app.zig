const std = @import("std");
const builtin = @import("builtin");

const vk = @import("vulkan");
const glfw = @import("glfw");

const util = @import("util.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const StructureChain = util.StructureChain;
const chain_structures = util.chain_structures;

const use_validation: bool = builtin.mode == .Debug;
const use_custom_proc: bool = builtin.os.tag == .linux;

pub const HelloTriangleApp = struct {
    const Self = @This();

    allocator: Allocator,

    window: *glfw.Window,

    vkb: vk.BaseWrapper,
    instance: vk.InstanceProxy,
    debug_messenger: if (use_validation) vk.DebugUtilsMessengerEXT else void,
    surface: vk.SurfaceKHR,

    physical_device: vk.PhysicalDevice,
    device: vk.DeviceProxy,

    graphics_queue: vk.QueueProxy,

    swapchain: vk.SwapchainKHR,
    swapchain_images: []vk.Image,
    swapchain_surface_format: vk.SurfaceFormatKHR,
    swapchain_extent: vk.Extent2D,
    swapchain_image_views: []vk.ImageView,

    pipeline_layout: vk.PipelineLayout,
    graphics_pipeline: vk.Pipeline,

    pub fn init(width: u16, height: u16, name: [:0]const u8, allocator: Allocator, io: Io) !Self {
        var self: Self = undefined;
        self.allocator = allocator;

        try self.initWindow(width, height, name);
        errdefer self.deinitWindow();

        try self.initVulkan(io);
        errdefer self.deinitVulkan();

        return self;
    }

    pub fn run(self: Self) void {
        std.log.info("Running app", .{});

        while (!self.window.shouldClose()) {
            glfw.pollEvents();
        }
    }

    pub fn deinit(self: Self) void {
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
        glfw.windowHint(.resizable, false);

        self.window = try glfw.Window.create(@intCast(width), @intCast(height), name, null, null);
        errdefer self.window.destroy();
    }

    fn initVulkan(self: *Self, io: Io) !void {
        if (use_custom_proc) {
            try vk_loader.init();
            errdefer vk_loader.deinit();
        }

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

        try self.createSwapchain();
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

        try self.createGraphicsPipeline(io);
        errdefer {
            self.device.destroyPipeline(self.graphics_pipeline, null);
            self.device.destroyPipelineLayout(self.pipeline_layout, null);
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
                .verbose_bit_ext = true,
                .info_bit_ext = false,
                .warning_bit_ext = true,
                .error_bit_ext = true,
            },
            .message_type = .{
                .general_bit_ext = true,
                .validation_bit_ext = true,
                .performance_bit_ext = true,
            },
            .pfn_user_callback = &debug_utils_messenger_callback,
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
            .flags = .{ .enumerate_portability_bit_khr = true },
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

        for (physical_devices) |pdev| {
            if (try self.isDeviceSuitable(pdev)) {
                self.physical_device = pdev;
                break;
            }
        } else {
            std.log.err("Found no suitable GPU", .{});
            return error.NoSuitableDevices;
        }
    }

    fn createLogicalDevice(self: *Self) !void {
        const queue_family_properties = try self.instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(self.physical_device, self.allocator);
        defer self.allocator.free(queue_family_properties);

        const graphics_queue_family = blk: {
            for (queue_family_properties, 0..) |properties, i| {
                const family_index: u32 = @intCast(i);

                const supports_surface = self.instance.getPhysicalDeviceSurfaceSupportKHR(self.physical_device, family_index, self.surface) catch .false;

                if (properties.queue_flags.graphics_bit and supports_surface == .true) {
                    break :blk family_index;
                }
            } else unreachable;
        };

        const queue_priority: f32 = 0.5;

        const device_queue_create_info = vk.DeviceQueueCreateInfo{
            .queue_family_index = graphics_queue_family,
            .queue_count = 1,
            .p_queue_priorities = @ptrCast(&queue_priority),
        };

        var feature_chain = struct {
            feature: vk.PhysicalDeviceFeatures2 = .{
                .features = .{},
            },
            vulkan_1_1: vk.PhysicalDeviceVulkan11Features = .{
                .shader_draw_parameters = .true,
            },
            vulkan_1_3: vk.PhysicalDeviceVulkan13Features = .{
                .dynamic_rendering = .true,
            },
            extended_dynamic_state: vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT = .{
                .extended_dynamic_state = .true,
            },
        }{};
        chain_structures(&feature_chain);

        const required_device_extensions = [_][:0]const u8{vk.extensions.khr_swapchain.name};

        const device_create_info: vk.DeviceCreateInfo = .{
            .p_next = &feature_chain.feature,
            .queue_create_info_count = 1,
            .p_queue_create_infos = @ptrCast(&device_queue_create_info),
            .enabled_extension_count = @intCast(required_device_extensions.len),
            .pp_enabled_extension_names = @ptrCast(&required_device_extensions),
        };

        const device = try self.instance.createDevice(self.physical_device, &device_create_info, null);

        const vkd = try self.allocator.create(vk.DeviceWrapper);
        errdefer self.allocator.destroy(vkd);
        vkd.* = .load(device, self.instance.wrapper.dispatch.vkGetDeviceProcAddr.?);
        self.device = .init(device, vkd);
        errdefer self.device.destroyDevice(null);

        const graphics_queue = self.device.getDeviceQueue(graphics_queue_family, 0);

        self.graphics_queue = .init(graphics_queue, self.device.wrapper);
    }

    fn createSwapchain(self: *Self) !void {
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
            .image_usage = .{ .color_attachment_bit = true },
            .image_sharing_mode = .exclusive,
            .pre_transform = surface_capabilities.current_transform,
            .composite_alpha = .{ .opaque_bit_khr = true },
            .present_mode = present_mode,
            .clipped = .true,
        };

        self.swapchain = try self.device.createSwapchainKHR(&swapchain_create_info, null);
        errdefer self.device.destroySwapchainKHR(self.swapchain, null);

        self.swapchain_images = try self.device.getSwapchainImagesAllocKHR(self.swapchain, self.allocator);
        errdefer self.allocator.free(self.swapchain_images);

        self.swapchain_surface_format = surface_format;
        self.swapchain_extent = extent;
    }

    fn createImageViews(self: *Self) !void {
        self.swapchain_image_views = try self.allocator.alloc(vk.ImageView, self.swapchain_images.len);
        errdefer {
            for (self.swapchain_image_views) |image_view| {
                if (image_view != .null_handle) {
                    self.device.destroyImageView(image_view, null);
                } else break;
            }
            self.allocator.free(self.swapchain_image_views);
        }
        @memset(self.swapchain_image_views, .null_handle);

        var image_view_create_info = vk.ImageViewCreateInfo{
            .view_type = .@"2d",
            .format = self.swapchain_surface_format.format,
            .subresource_range = .{
                .aspect_mask = .{ .color_bit = true },
                .base_mip_level = 0,
                .level_count = 1,
                .base_array_layer = 0,
                .layer_count = 1,
            },
            .components = .{
                .r = .identity,
                .g = .identity,
                .b = .identity,
                .a = .identity,
            },
            .image = .null_handle,
        };

        for (self.swapchain_images, 0..) |image, i| {
            image_view_create_info.image = image;
            self.swapchain_image_views[i] = try self.device.createImageView(&image_view_create_info, null);
        }
    }

    fn createGraphicsPipeline(self: *Self, io: Io) !void {
        const shader = try Io.Dir.readFileAlloc(Io.Dir.cwd(), io, "shaders/slang.spv", self.allocator, .unlimited);
        defer self.allocator.free(shader);

        const shader_module = try self.createShaderModule(shader);
        defer self.device.destroyShaderModule(shader_module, null);

        const shader_stages: []const vk.PipelineShaderStageCreateInfo = &.{
            .{
                .stage = .{ .vertex_bit = true },
                .module = shader_module,
                .p_name = "vertMain",
            },
            .{
                .stage = .{ .fragment_bit = true },
                .module = shader_module,
                .p_name = "fragMain",
            },
        };

        const dynamic_states = [_]vk.DynamicState{ .viewport, .scissor };
        const dynamic_state = vk.PipelineDynamicStateCreateInfo{
            .dynamic_state_count = @intCast(dynamic_states.len),
            .p_dynamic_states = @ptrCast(&dynamic_states),
        };

        const vertex_input_state = vk.PipelineVertexInputStateCreateInfo{};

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
            .cull_mode = .{ .back_bit = true },
            .front_face = .clockwise,
            .depth_bias_enable = .false,
            .depth_bias_constant_factor = 0,
            .depth_bias_clamp = 0,
            .depth_bias_slope_factor = 0,
            .line_width = 1.0,
        };

        const multisampling = vk.PipelineMultisampleStateCreateInfo{
            .rasterization_samples = .{ .@"1_bit" = true },
            .sample_shading_enable = .false,
            .min_sample_shading = 1,
            .alpha_to_coverage_enable = .false,
            .alpha_to_one_enable = .false,
        };

        const color_blend_attachment = vk.PipelineColorBlendAttachmentState{
            .blend_enable = .false,
            .src_color_blend_factor = .zero,
            .dst_color_blend_factor = .zero,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .zero,
            .dst_alpha_blend_factor = .zero,
            .alpha_blend_op = .add,
            .color_write_mask = .{ .r_bit = true, .g_bit = true, .b_bit = true, .a_bit = true },
        };

        const color_blending = vk.PipelineColorBlendStateCreateInfo{
            .logic_op_enable = .false,
            .logic_op = .copy,
            .attachment_count = 1,
            .p_attachments = @ptrCast(&color_blend_attachment),
            .blend_constants = [_]f32{ 0, 0, 0, 0 },
        };

        const pipeline_layout_info = vk.PipelineLayoutCreateInfo{
            .set_layout_count = 0,
            .push_constant_range_count = 0,
        };

        self.pipeline_layout = try self.device.createPipelineLayout(&pipeline_layout_info, null);
        errdefer self.device.destroyPipelineLayout(self.pipeline_layout, null);

        var pipeline_create_chain = .{
            .graphics_pipeline = vk.GraphicsPipelineCreateInfo{
                .stage_count = 2,
                .p_stages = shader_stages.ptr,
                .p_vertex_input_state = &vertex_input_state,
                .p_input_assembly_state = &input_assembly_state,
                .p_viewport_state = &viewport_state,
                .p_rasterization_state = &rasterizer,
                .p_multisample_state = &multisampling,
                .p_color_blend_state = &color_blending,
                .p_dynamic_state = &dynamic_state,
                .layout = self.pipeline_layout,
                .subpass = 0,
                .base_pipeline_handle = .null_handle,
                .base_pipeline_index = -1,
            },
            .rendering = vk.PipelineRenderingCreateInfo{
                .view_mask = 0,
                .color_attachment_count = 1,
                .p_color_attachment_formats = @ptrCast(&self.swapchain_surface_format.format),
                .depth_attachment_format = .undefined,
                .stencil_attachment_format = .undefined,
            },
        };
        chain_structures(&pipeline_create_chain);

        _ = try self.device.createGraphicsPipelines(.null_handle, @ptrCast(&pipeline_create_chain.graphics_pipeline), null, @ptrCast(&self.graphics_pipeline));
        errdefer self.device.destroyPipeline(self.graphics_pipeline, null);
    }

    fn createShaderModule(self: *const Self, code: []const u8) !vk.ShaderModule {
        const shader_create_info = vk.ShaderModuleCreateInfo{
            .code_size = @intCast(code.len),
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

    fn getRequiredInstanceExtensions(self: *const Self) !std.ArrayList([*:0]const u8) {
        var extensions: std.ArrayList([*:0]const u8) = .empty;
        errdefer extensions.deinit(self.allocator);

        if (use_validation) {
            try extensions.append(self.allocator, vk.extensions.ext_debug_utils.name);
        }

        try extensions.append(self.allocator, vk.extensions.khr_portability_enumeration.name);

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

    fn isDeviceSuitable(self: *const Self, physical_device: vk.PhysicalDevice) !bool {
        const properties = self.instance.getPhysicalDeviceProperties(physical_device);

        var feature_chain = struct {
            feature: vk.PhysicalDeviceFeatures2 = .{ .features = .{} },
            vulkan_1_1: vk.PhysicalDeviceVulkan11Features = .{},
            vulkan_1_3: vk.PhysicalDeviceVulkan13Features = .{},
            extended_dynamic_state: vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT = .{},
        }{};
        chain_structures(&feature_chain);

        self.instance.getPhysicalDeviceFeatures2(physical_device, &feature_chain.feature);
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

                const supports_surface = self.instance.getPhysicalDeviceSurfaceSupportKHR(physical_device, family_index, self.surface) catch .false;

                if (queue_family.queue_flags.graphics_bit and supports_surface == .true) {
                    break :blk true;
                }
            } else {
                break :blk false;
            }
        };

        const device_extensions = [_][*:0]const u8{vk.extensions.khr_swapchain.name};

        const device_extension_properties = try self.instance.enumerateDeviceExtensionPropertiesAlloc(physical_device, null, self.allocator);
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

        const supports_required_features = feature_chain.vulkan_1_1.shader_draw_parameters == .true and feature_chain.vulkan_1_3.dynamic_rendering == .true and feature_chain.extended_dynamic_state.extended_dynamic_state == .true;
        if (!supports_required_features) {
            std.log.debug("Device doesn't support the required features", .{});
            std.log.debug("Found features: {}", .{feature_chain});
        }

        if (supports_vulkan_1_4 and supports_graphics and supports_required_extensions and supports_required_features) {
            return true;
        }

        return false;
    }

    fn deinitWindow(self: Self) void {
        self.window.destroy();

        glfw.terminate();
    }

    fn deinitVulkan(self: Self) void {
        self.device.destroyPipeline(self.graphics_pipeline, null);
        self.device.destroyPipelineLayout(self.pipeline_layout, null);

        for (self.swapchain_image_views) |image_view| {
            self.device.destroyImageView(image_view, null);
        }
        self.allocator.free(self.swapchain_image_views);

        self.allocator.free(self.swapchain_images);
        self.device.destroySwapchainKHR(self.swapchain, null);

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

fn getInstanceProcAddress(instance: vk.Instance, procname: [*:0]const u8) vk.PfnVoidFunction {
    const procname_slice: []const u8 = std.mem.span(procname);

    if (std.mem.eql(u8, procname_slice, "vkGetInstanceProcAddr")) {
        return @ptrCast(vk_loader.getInstanceProcAddress);
    }

    const proc: vk.PfnVoidFunction = @ptrCast(vk_loader.getInstanceProcAddress.?(instance, procname));
    return proc orelse @ptrCast(std.c.dlsym(vk_loader.handle, procname));
}

fn debug_utils_messenger_callback(
    severity: vk.DebugUtilsMessageSeverityFlagsEXT,
    msg_type: vk.DebugUtilsMessageTypeFlagsEXT,
    callback_data: ?*const vk.DebugUtilsMessengerCallbackDataEXT,
    _: ?*anyopaque,
) callconv(vk.vulkan_call_conv) vk.Bool32 {
    const type_str = if (msg_type.general_bit_ext) "general" else if (msg_type.validation_bit_ext) "validation" else if (msg_type.performance_bit_ext) "performance" else if (msg_type.device_address_binding_bit_ext) "device addr" else "unknown";
    const message: [*c]const u8 = if (callback_data) |cb_data| cb_data.p_message else "NO MESSAGE";

    if (severity.verbose_bit_ext) {
        std.log.debug("[{s}] Message:\n{s}", .{ type_str, message });
    } else if (severity.warning_bit_ext) {
        std.log.warn("[{s}] Message:\n{s}", .{ type_str, message });
    } else if (severity.error_bit_ext) {
        std.log.err("[{s}] Message:\n{s}", .{ type_str, message });
    } else {
        std.log.info("[{s}] Message:\n{s}", .{ type_str, message });
    }

    return .false;
}
