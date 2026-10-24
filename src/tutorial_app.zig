const std = @import("std");
const builtin = @import("builtin");
const vk = @import("vulkan");

const glfw = @import("glfw.zig");
const util = @import("util.zig");

const debug = builtin.mode == .debug;
const use_validation = debug;

const log = std.log.scoped(.vulkan);
const chain_structures = util.chain_structures;

const Allocator = std.mem.Allocator;

pub const TutorialApp = struct {
    const Self = @This();

    gpa: Allocator,
    heap: *std.heap.ArenaAllocator,
    io: std.Io,

    window: *glfw.Window = undefined,

    vkb: vk.BaseWrapper = undefined,

    instance: vk.InstanceProxy = undefined,
    debug_Messenger: if (use_validation) vk.DebugUtilsMessengerEXT else void = undefined,
    surface: vk.SurfaceKHR = .null,

    physical_device: vk.PhysicalDevice = undefined,
    has_anisotropy: bool = false,
    has_sample_rate_shading: bool = false,

    device: vk.DeviceProxy = undefined,

    pub fn init(gpa: Allocator, heap: *std.heap.ArenaAllocator, io: std.Io) !Self {
        var self = Self{
            .gpa = gpa,
            .heap = heap,
            .io = io,
        };
        defer _ = self.heap.reset(.retain_capacity);

        try self.initGlfw();
        errdefer self.deinitGlfw();

        try self.initVulkan();
        errdefer self.deinitVulkan();

        return self;
    }

    pub fn run(self: *Self) !void {
        _ = self; // autofix
        return error.NotImplemented;
    }

    pub fn deinit(self: *const Self) void {
        self.deinitVulkan();
        self.deinitGlfw();
    }

    fn initGlfw(self: *Self) glfw.Error!void {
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

        self.window = glfw.Window.create(800, 600, "Vulkan App", null, null) catch |err| {
            glfwErrorLog(err, true, "glfwCreateWindow error: {s} with description: {s}");
            return err;
        };
        errdefer self.window.destroy();
    }

    fn deinitGlfw(self: *const Self) void {
        self.window.destroy();
        glfw.terminate();
    }

    fn initVulkan(self: *Self) !void {
        const allocator = self.gpa;

        try self.createInstance();
        errdefer {
            if (use_validation)
                self.instance.destroyDebugUtilsMessengerEXT(self.debug_Messenger, null);
            self.instance.destroyInstance(null);
            allocator.destroy(self.instance.wrapper);
        }

        try self.createSurface();
        errdefer self.instance.destroySurfaceKHR(self.surface, null);

        const queues = try self.pickPhysicalDevice();

        try self.createLogicalDevice(queues);
        errdefer {
            self.device.destroyDevice(null);
            allocator.destroy(self.device.wrapper);
        }
    }

    fn createInstance(self: *Self) !void {
        const allocator = self.gpa;

        self.vkb = .load(glfw.getInstanceProcAddress);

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

        const debug_create_info: ?*const vk.DebugUtilsMessengerCreateInfoEXT = if (use_validation) &.{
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
        } else null;

        const extensions = try self.getRequiredInstanceExtensions();
        const layers = self.getRequiredLayers() catch &.{};

        const create_info = vk.InstanceCreateInfo{
            .p_next = debug_create_info,
            .flags = .{ .enumerate_portability_khr = true },
            .p_application_info = &app_info,
            .enabled_layer_count = @intCast(layers.len),
            .pp_enabled_layer_names = layers.ptr,
            .enabled_extension_count = @intCast(extensions.len),
            .pp_enabled_extension_names = extensions.ptr,
        };

        const instance = try self.vkb.createInstance(&create_info, null);
        const vki = try allocator.create(vk.InstanceWrapper);
        errdefer allocator.destroy(vki);

        vki.* = .load(instance, self.vkb.dispatch.vkGetInstanceProcAddr.?);
        self.instance = .init(instance, vki);
        errdefer self.instance.destroyInstance(null);

        if (use_validation) {
            self.debug_Messenger = try self.instance.createDebugUtilsMessengerEXT(
                debug_create_info.?,
                null,
            );
        }
    }

    fn getRequiredInstanceExtensions(self: *const Self) ![][*:0]const u8 {
        const allocator = self.heap.allocator();

        var extensions: std.ArrayList([*:0]const u8) = .empty;

        if (use_validation) {
            try extensions.append(allocator, vk.instance_extensions.ext_debug_utils.name);
        }

        try extensions.append(allocator, vk.instance_extensions.khr_portability_enumeration.name);

        const glfw_extensions = try glfw.getRequiredInstanceExtensions();
        try extensions.appendSlice(allocator, glfw_extensions);

        const extension_properties = try self.vkb.enumerateInstanceExtensionPropertiesAlloc(null, allocator);

        if (debug) {
            log.debug("Supported instance extensions:", .{});
            for (extension_properties) |ext| {
                const version: vk.Version = @fromBackingInt(ext.spec_version);
                log.debug(
                    "Instance extension: '{s}', version: {d}.{d}.{d}",
                    .{ ext.extension_name, version.major, version.minor, version.patch },
                );
            }

            log.debug("Required instance extensions:", .{});
            for (extensions.items) |ext| {
                log.debug("Instance extension: '{s}'", .{ext});
            }
        }

        for (extensions.items) |ext| {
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

        return extensions.items;
    }

    fn createSurface(self: *Self) !void {
        try glfw.createWindowSurface(self.instance.handle, self.window, null, &self.surface);
    }

    fn pickPhysicalDevice(self: *Self) !QueueAllocation {
        const allocator = self.heap.allocator();
        const physical_devices = try self.instance.enumeratePhysicalDevicesAlloc(allocator);

        if (physical_devices.len == 0) {
            log.err("No Vulkan devices detected", .{});
            return error.NoDevices;
        }

        var best_canidate: ?DeviceCanidate = null;

        for (physical_devices) |pdev| {
            if (try self.isDeviceSuitable(pdev)) |canidate| {
                if (best_canidate) |bc| {
                    if (canidate.score() > bc.score()) {
                        best_canidate = canidate;
                    }
                } else if (best_canidate == null) {
                    best_canidate = canidate;
                }
            }
        }

        if (best_canidate) |canidate| {
            self.physical_device = canidate.pdev;
            self.has_anisotropy = canidate.has_anisotropy;
            self.has_sample_rate_shading = canidate.has_sample_rate_shading;

            log.debug("Device found with {}", .{canidate});

            return canidate.queues;
        } else {
            log.err("No suitable device found", .{});
            return error.NoSuitableDevice;
        }
    }

    fn createLogicalDevice(self: *Self, queues: QueueAllocation) !void {
        const allocator = self.heap.allocator();
        const queues_create_info = try queues.getCreateInfo(allocator);
        _ = queues_create_info; // autofix

        const PhysicalDeviceFeatureChain = struct {
            base: vk.PhysicalDeviceFeatures2 = .{ .features = .{} },
            vulkan_1_3: vk.PhysicalDeviceVulkan13Features = .{
                .synchronization_2 = .true,
                .dynamic_rendering = .true,
            },
            extended_dynamic_state: vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT = .{
                .extended_dynamic_state = .true,
            },
        };

        var feature_chain: PhysicalDeviceFeatureChain = .{ .base = .{ .features = .{
            .sample_rate_shading = if (self.has_sample_rate_shading) .true else .false,
            .sampler_anisotropy = if (self.has_anisotropy) .true else .false,
        } } };
        chain_structures(&feature_chain);
    }

    fn getRequiredLayers(self: *const Self) ![][*:0]const u8 {
        const allocator = self.heap.allocator();

        var layers: std.ArrayList([*:0]const u8) = .empty;

        if (use_validation) {
            try layers.append(allocator, "VK_LAYER_KHRONOS_validation");
        }

        const layer_properties = try self.vkb.enumerateInstanceLayerPropertiesAlloc(allocator);

        if (debug) {
            log.debug("Supported instance layers:", .{});
            for (layer_properties) |layer| {
                const version: vk.Version = @fromBackingInt(layer.spec_version);
                log.debug(
                    "Instance layer: '{s}', version: {d}.{d}.{d}",
                    .{ layer.layer_name, version.major, version.minor, version.patch },
                );
            }

            log.debug("Required instance layers:", .{});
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
                log.warn("Layer {s} is not supported", .{layer_span});
            }
        }

        return supported_layers.items;
    }

    const DeviceCanidate = struct {
        pdev: vk.PhysicalDevice,
        type: vk.PhysicalDeviceType,
        has_anisotropy: bool,
        has_sample_rate_shading: bool,
        queues: QueueAllocation,

        pub fn score(self: *const DeviceCanidate) u32 {
            var running_score: u32 = 0;

            if (self.type == .discrete_gpu) running_score += 100;
            if (self.has_anisotropy) running_score += 75;
            if (self.has_sample_rate_shading) running_score += 50;

            running_score += self.queues.score();

            return running_score;
        }
    };

    const QueueAllocation = struct {
        present_family: u32,
        graphics_family: u32,
        transfer_family: ?u32,

        fn score(self: *const QueueAllocation) u32 {
            return if (self.transfer_family != null) 120 else 0;
        }

        fn getCreateInfo(self: *const QueueAllocation, allocator: Allocator) ![]vk.DeviceQueueCreateInfo {
            if (self.transfer_family) |transfer_family| {
                if (self.present_family == self.graphics_family and self.present_family == transfer_family) {
                    const create_info = try allocator.alloc(vk.DeviceQueueCreateInfo, 1);

                    create_info[0] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = self.present_family,
                        .queue_count = 3,
                        .p_queue_priorities = &.{ 0.5, 1, 0 },
                    };

                    return create_info;
                } else if (self.present_family == self.graphics_family) {
                    const create_info = try allocator.alloc(vk.DeviceQueueCreateInfo, 2);

                    create_info[0] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = self.present_family,
                        .queue_count = 2,
                        .p_queue_priorities = &.{ 0.5, 1 },
                    };
                    create_info[1] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = transfer_family,
                        .queue_count = 1,
                        .p_queue_priorities = &.{0},
                    };

                    return create_info;
                } else if (self.present_family == transfer_family) {
                    const create_info = try allocator.alloc(vk.DeviceQueueCreateInfo, 2);

                    create_info[0] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = self.present_family,
                        .queue_count = 2,
                        .p_queue_priorities = &.{ 0.5, 0 },
                    };
                    create_info[1] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = self.graphics_family,
                        .queue_count = 1,
                        .p_queue_priorities = &.{1},
                    };

                    return create_info;
                } else if (self.graphics_family == transfer_family) {
                    const create_info = try allocator.alloc(vk.DeviceQueueCreateInfo, 2);

                    create_info[0] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = self.present_family,
                        .queue_count = 1,
                        .p_queue_priorities = &.{0.5},
                    };
                    create_info[1] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = self.graphics_family,
                        .queue_count = 2,
                        .p_queue_priorities = &.{ 1, 0 },
                    };

                    return create_info;
                } else {
                    const create_info = try allocator.alloc(vk.DeviceQueueCreateInfo, 3);

                    create_info[0] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = self.present_family,
                        .queue_count = 1,
                        .p_queue_priorities = &.{0.5},
                    };
                    create_info[1] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = self.graphics_family,
                        .queue_count = 1,
                        .p_queue_priorities = &.{1},
                    };
                    create_info[2] = vk.DeviceQueueCreateInfo{
                        .queue_family_index = transfer_family,
                        .queue_count = 1,
                        .p_queue_priorities = &.{0},
                    };

                    return create_info;
                }
            } else if (self.present_family == self.graphics_family) {
                const create_info = try allocator.alloc(vk.DeviceQueueCreateInfo, 1);

                create_info[0] = vk.DeviceQueueCreateInfo{
                    .queue_family_index = self.present_family,
                    .queue_count = 2,
                    .p_queue_priorities = &.{ 0.5, 1 },
                };

                return create_info;
            } else {
                const create_info = try allocator.alloc(vk.DeviceQueueCreateInfo, 2);

                create_info[0] = vk.DeviceQueueCreateInfo{
                    .queue_family_index = self.present_family,
                    .queue_count = 1,
                    .p_queue_priorities = &.{0.5},
                };
                create_info[0] = vk.DeviceQueueCreateInfo{
                    .queue_family_index = self.graphics_family,
                    .queue_count = 1,
                    .p_queue_priorities = &.{1},
                };

                return create_info;
            }
        }
    };

    fn isDeviceSuitable(self: *const Self, physical_device: vk.PhysicalDevice) !?DeviceCanidate {
        log.debug("Trying device: {p}", .{physical_device});

        var properties2: vk.PhysicalDeviceProperties2 = .{ .properties = undefined };
        self.instance.getPhysicalDeviceProperties2(physical_device, &properties2);
        const properties = properties2.properties;

        const supports_vulkan_1_3 = properties.api_version >= @backingInt(vk.API_VERSION_1_3);
        if (!supports_vulkan_1_3) {
            log.debug("Does not support Vulkan 1.3", .{});
            return null;
        }

        if (!(try self.checkDeviceExtensions(physical_device))) {
            log.debug("Does not support required extensions", .{});
            return null;
        }

        const PhysicalDeviceFeatureChain = struct {
            base: vk.PhysicalDeviceFeatures2 = .{ .features = .{} },
            vulkan_1_3: vk.PhysicalDeviceVulkan13Features = .{},
            extended_dynamic_state: vk.PhysicalDeviceExtendedDynamicStateFeaturesEXT = .{},
        };

        var feature_chain = PhysicalDeviceFeatureChain{};
        chain_structures(&feature_chain);

        self.instance.getPhysicalDeviceFeatures2(physical_device, &feature_chain.base);

        const supports_required_features =
            feature_chain.vulkan_1_3.dynamic_rendering == .true and
            feature_chain.vulkan_1_3.synchronization_2 == .true and
            feature_chain.extended_dynamic_state.extended_dynamic_state == .true;
        if (!supports_required_features) {
            log.debug("Does not support required features", .{});
            return null;
        }

        if (try self.findQueueFamilies(physical_device)) |queues| {
            log.debug("Found possible physical device", .{});
            return DeviceCanidate{
                .pdev = physical_device,
                .type = properties.device_type,
                .has_anisotropy = feature_chain.base.features.sampler_anisotropy == .true,
                .has_sample_rate_shading = feature_chain.base.features.sample_rate_shading == .true,
                .queues = queues,
            };
        } else {
            log.debug("Does not have the right queue families", .{});
            return null;
        }
    }

    fn checkDeviceExtensions(self: *const Self, physical_device: vk.PhysicalDevice) !bool {
        const allocator = self.heap.allocator();

        const extensions = [_][*:0]const u8{vk.device_extensions.khr_swapchain.name};

        const extension_properties = try self.instance.enumerateDeviceExtensionPropertiesAlloc(
            physical_device,
            null,
            allocator,
        );

        for (extensions) |ext| {
            const ext_span = std.mem.span(ext);

            for (extension_properties) |ext_prop| {
                const ext_prop_name = std.mem.sliceTo(&ext_prop.extension_name, 0);

                if (std.mem.eql(u8, ext_span, ext_prop_name)) {
                    break;
                }
            } else {
                return false;
            }
        }

        return true;
    }

    fn findQueueFamilies(self: *const Self, physical_device: vk.PhysicalDevice) !?QueueAllocation {
        const allocator = self.heap.allocator();

        const queue_families = try self.instance.getPhysicalDeviceQueueFamilyPropertiesAlloc(physical_device, allocator);

        var graphics_family: ?u32 = null;
        var transfer_family: ?u32 = null;
        var present_family: ?u32 = null;

        for (queue_families, 0..) |family, i| {
            const family_index: u32 = @intCast(i);
            var family_usage_count: u2 = 0;

            const supports_surface = self.instance.getPhysicalDeviceSurfaceSupportKHR(
                physical_device,
                family_index,
                self.surface,
            ) catch .false;

            if (graphics_family == null and family.queue_flags.graphics) {
                graphics_family = family_index;
                family_usage_count += 1;
            }

            if (present_family == null and supports_surface == .true and family.queue_count > family_usage_count) {
                present_family = family_index;
                family_usage_count += 1;
            }

            if (transfer_family == null and family.queue_flags.graphics and
                family.queue_flags.transfer and family.queue_count > family_usage_count)
            {
                transfer_family = family_index;
            }
        }

        if (graphics_family != null and present_family != null) {
            return QueueAllocation{
                .present_family = present_family.?,
                .graphics_family = graphics_family.?,
                .transfer_family = transfer_family,
            };
        }

        return null;
    }

    fn deinitVulkan(self: *const Self) void {
        self.instance.destroySurfaceKHR(self.surface, null);

        if (use_validation)
            self.instance.destroyDebugUtilsMessengerEXT(self.debug_Messenger, null);
        self.instance.destroyInstance(null);
        self.gpa.destroy(self.instance.wrapper);
    }
};

fn glfwErrorLog(err: glfw.Error, comptime include_desc: bool, comptime format: []const u8) void {
    const log_glfw = std.log.scoped(.glfw);
    if (include_desc) {
        var desc: ?[:0]const u8 = undefined;
        glfw.maybeErrorString(&desc) catch {};

        log_glfw.err(
            format,
            .{ @errorName(err), if (desc) |s| s else "" },
        );
    } else {
        log_glfw.err(
            format,
            .{@errorName(err)},
        );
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
