const std = @import("std");
const builtin = @import("builtin");
const debug = std.debug;

const vk = @import("vulkan");
const glfw = @import("glfw");

const util = @import("util.zig");

const Allocator = std.mem.Allocator;
const StructureChain = util.StructureChain;

const use_validation: bool = builtin.mode == .Debug;
const use_custom_proc: bool = builtin.os.tag == .linux;

pub const HelloTriangleApp = struct {
    const Self = @This();

    allocator: Allocator,

    window: *glfw.Window,
    vkb: vk.BaseWrapper,

    instance: vk.InstanceProxy,
    debug_messenger: if (use_validation) vk.DebugUtilsMessengerEXT else void,
    physical_device: vk.PhysicalDevice,

    device: vk.DeviceProxy,
    graphics_queue: vk.Queue,

    pub fn init(width: u16, height: u16, name: [:0]const u8, allocator: Allocator) !Self {
        var self: Self = undefined;
        self.allocator = allocator;

        try self.initWindow(width, height, name);
        errdefer self.deinitWindow();

        try self.initVulkan();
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

    fn initVulkan(self: *Self) !void {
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

        try self.pickPhysicalDevice();

        try self.createLogicalDevice();
        errdefer {
            self.device.destroyDevice(null);
            self.allocator.destroy(self.device.wrapper);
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
                const family: u32 = @intCast(i);
                if (properties.queue_flags.graphics_bit) {
                    break :blk family;
                }
            } else unreachable;
        };

        const queue_priority: f32 = 0.5;

        const device_queue_create_info = vk.DeviceQueueCreateInfo{
            .queue_family_index = graphics_queue_family,
            .queue_count = 1,
            .p_queue_priorities = @ptrCast(&queue_priority),
        };

        const required_device_extensions = [_][:0]const u8{vk.extensions.khr_swapchain.name};

        const StructureFields = struct {
            device_create_info: vk.DeviceCreateInfo = .{
                .queue_create_info_count = 1,
                .enabled_extension_count = @intCast(required_device_extensions.len),
                .pp_enabled_extension_names = @ptrCast(&required_device_extensions),
            },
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
        };
        var feature_chain = StructureChain(StructureFields){};
        feature_chain.fields.device_create_info.p_queue_create_infos = @ptrCast(&device_queue_create_info);
        feature_chain.init_pointers();

        const device = try self.instance.createDevice(self.physical_device, feature_chain.head(), null);

        const vkd = try self.allocator.create(vk.DeviceWrapper);
        errdefer self.allocator.destroy(vkd);
        vkd.* = .load(device, self.instance.wrapper.dispatch.vkGetDeviceProcAddr.?);
        self.device = .init(device, vkd);
        errdefer self.device.destroyDevice(null);

        self.graphics_queue = self.device.getDeviceQueue(graphics_queue_family, 0);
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

        const StructureFields = struct {
            feature: vk.PhysicalDeviceFeatures2 = .{ .features = .{} },
            vulkan_1_1: vk.PhysicalDeviceVulkan11Features = .{},
            vulkan_1_3: vk.PhysicalDeviceVulkan13Features = .{},
            extended_dynamic_state: vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT = .{},
        };
        var feature_chain = StructureChain(StructureFields){};
        feature_chain.init_pointers();

        self.instance.getPhysicalDeviceFeatures2(physical_device, feature_chain.head());
        const queue_families = try self.instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(physical_device, self.allocator);
        defer self.allocator.free(queue_families);

        const supports_vulkan_1_4 = properties.api_version >= vk.API_VERSION_1_4.toU32();
        const api_version: vk.Version = @bitCast(properties.api_version);
        if (!supports_vulkan_1_4) {
            std.log.debug("Device doesn't support Vulkan 1.4, max supported is: {d}.{d}", .{ api_version.major, api_version.minor });
        }

        const supports_graphics = blk: {
            for (queue_families) |queue_family| {
                if (queue_family.queue_flags.graphics_bit) {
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

        const supports_required_features = feature_chain.fields.vulkan_1_1.shader_draw_parameters == .true and feature_chain.fields.vulkan_1_3.dynamic_rendering == .true and feature_chain.fields.extended_dynamic_state.extended_dynamic_state == .true;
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
        if (use_validation) {
            self.instance.destroyDebugUtilsMessengerEXT(self.debug_messenger, null);
        }

        self.device.destroyDevice(null);
        self.allocator.destroy(self.device.wrapper);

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
