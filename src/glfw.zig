const std = @import("std");
const vk = @import("vulkan");

const glfw = @This();

fn cIntCast(value: anytype) c_int {
    const ValueType = @TypeOf(value);
    return switch (@typeInfo(ValueType)) {
        .int => @intCast(value),
        .@"enum", .enum_literal => @backingInt(value),
        .bool => @intFromBool(value),
        else => @compileError("Cannot cast " ++ @typeName(ValueType) ++ "to int."),
    };
}

pub const Bool = enum(c_int) {
    False = 0,
    True = 1,
};

pub const Error = error{
    NotInitialized,
    NoCurrentContext,
    InvalidEnum,
    InvalidValue,
    OutOfMemory,
    APIUnavailable,
    VersionUnavailable,
    PlatformError,
    FormatUnavailable,
    NoWindowContext,
    CursorUnavailable,
    FeatureUnavailable,
    FeatureUnimplemented,
    PlatformUnavailable,
};

pub fn init() Error!void {
    if (glfwInit() != .False) {
        return maybeError();
    }
}
extern fn glfwInit() callconv(.c) Bool;

pub fn terminate() void {
    glfwTerminate();
}
extern fn glfwTerminate() callconv(.c) void;

pub const WindowHint = enum(c_int) {
    focused = 0x00020001,
    iconified = 0x00020002,
    resizable = 0x00020003,
    visible = 0x00020004,
    decorated = 0x00020005,
    auto_iconify = 0x00020006,
    floating = 0x00020007,
    maximized = 0x00020008,
    center_cursor = 0x00020009,
    transparent_framebuffer = 0x0002000A,
    hovered = 0x0002000B,
    focus_on_show = 0x0002000C,
    mouse_passthrough = 0x0002000D,
    position_x = 0x0002000E,
    position_y = 0x0002000F,
    red_bits = 0x00021001,
    green_bits = 0x00021002,
    blue_bits = 0x00021003,
    alpha_bits = 0x00021004,
    depth_bits = 0x00021005,
    stencil_bits = 0x00021006,
    stereo = 0x0002100C,
    samples = 0x0002100D,
    srgb_capable = 0x0002100E,
    refresh_rate = 0x0002100F,
    doublebuffer = 0x00021010,
    client_api = 0x00022001,
    context_version_major = 0x00022002,
    context_version_minor = 0x00022003,
    context_revision = 0x00022004,
    opengl_forward_compat = 0x00022006,
    opengl_debug_context = 0x00022007,
    context_no_error = 0x0002200A,
    scale_to_monitor = 0x0002200C,
    scale_framebuffer = 0x0002200D,
    cocoa_retina_framebuffer = 0x00023001,
    cocoa_frame_name = 0x00023002,
    cocoa_graphics_switching = 0x00023003,
    x11_class_name = 0x00024001,
    x11_instance_name = 0x00024002,
    win32_keyboard_menu = 0x00025001,
    win32_showdefault = 0x00025002,
    wayland_app_id = 0x00026001,

    fn ValueType(comptime window_hint: WindowHint) type {
        return switch (window_hint) {
            .focused,
            .iconified,
            .resizable,
            .visible,
            .decorated,
            .auto_iconify,
            .floating,
            .maximized,
            .center_cursor,
            .transparent_framebuffer,
            .hovered,
            .focus_on_show,
            .mouse_passthrough,
            => bool,
            .position_x, .position_y => c_int,
            .red_bits, .green_bits, .blue_bits, .alpha_bits, .depth_bits, .stencil_bits => c_int,
            .stereo => bool,
            .samples => c_int,
            .srgb_capable => bool,
            .refresh_rate => c_int,
            .doublebuffer => bool,
            .client_api => ClientApi,
            .context_version_major, .context_version_minor, .context_revision => c_int,
            .opengl_forward_compat, .opengl_debug_context => bool,
            .context_no_error => bool,
            .scale_to_monitor, .scale_framebuffer, .cocoa_retina_framebuffer => bool,
            .cocoa_frame_name => [:0]const u8,
            .cocoa_graphics_switching => bool,
            .x11_class_name, .x11_instance_name => [:0]const u8,
            .win32_keyboard_menu, .win32_showdefault => bool,
            .wayland_app_id => [:0]const u8,
        };
    }
};

pub fn windowHint(comptime hint: WindowHint, value: WindowHint.ValueType(hint)) void {
    const ValueType = @TypeOf(value);
    switch (ValueType) {
        [:0]const u8 => windowHintString(hint, value),
        else => windowHintUntyped(hint, cIntCast(value)),
    }
}
pub const windowHintUntyped = glfwWindowHint;

pub fn windowHintString(hint: WindowHint, string: [:0]const u8) void {
    glfwWindowHintString(hint, string);
}

extern fn glfwWindowHint(hint: WindowHint, value: c_int) callconv(.c) void;
extern fn glfwWindowHintString(hint: WindowHint, string: [*:0]const u8) callconv(.c) void;

pub const ClientApi = enum(c_int) {
    no_api = 0,
    opengl_api = 0x00030001,
    opengl_es_api = 0x00030002,
};

pub const ErrorCode = enum(c_int) {
    NoError = 0,
    NotInitialized = 0x00010001,
    NoCurrentContext = 0x00010002,
    InvalidEnum = 0x00010003,
    InvalidValue = 0x00010004,
    OutOfMemory = 0x00010005,
    ApiUnavailable = 0x00010006,
    VersionUnavailable = 0x00010007,
    PlatformError = 0x00010008,
    FormatUnavailable = 0x00010009,
    NoWindowContext = 0x0001000A,
    CursorUnavailable = 0x0001000B,
    FeatureUnavailable = 0x0001000C,
    FeatureUnimplemented = 0x0001000D,
    PlatformUnavailable = 0x0001000E,
};

fn convertError(e: ErrorCode) Error!void {
    return switch (e) {
        .NotInitialized => Error.NotInitialized,
        .NoCurrentContext => Error.NoCurrentContext,
        .InvalidEnum => Error.InvalidEnum,
        .InvalidValue => Error.InvalidValue,
        .OutOfMemory => Error.OutOfMemory,
        .ApiUnavailable => Error.APIUnavailable,
        .VersionUnavailable => Error.VersionUnavailable,
        .PlatformError => Error.PlatformError,
        .FormatUnavailable => Error.FormatUnavailable,
        .NoWindowContext => Error.NoWindowContext,
        .CursorUnavailable => Error.CursorUnavailable,
        .FeatureUnavailable => Error.FeatureUnavailable,
        .FeatureUnimplemented => Error.FeatureUnimplemented,
        .PlatformUnavailable => Error.PlatformUnavailable,
        .NoError => {},
    };
}

pub fn maybeError() Error!void {
    return convertError(glfwGetError(null));
}

pub fn maybeErrorString(str: *?[:0]const u8) Error!void {
    var c_str: ?[*:0]const u8 = undefined;
    convertError(glfwGetError(&c_str)) catch |err| {
        str.* = if (c_str) |s| std.mem.span(s) else null;
        return err;
    };
}
extern fn glfwGetError(description: ?*?[*:0]const u8) callconv(.c) ErrorCode;

pub const pollEvents = glfwPollEvents;
extern fn glfwPollEvents() callconv(.c) void;

pub fn vulkanSupported() bool {
    return glfwVulkanSupported() == .True;
}
extern fn glfwVulkanSupported() callconv(.c) Bool;

pub fn getRequiredInstanceExtensions() Error![][*:0]const u8 {
    var count: u32 = 0;
    if (glfwGetRequiredInstanceExtensions(&count)) |extensions| {
        return @as([*][*:0]const u8, @ptrCast(extensions))[0..count];
    }
    try maybeError();
    return Error.APIUnavailable;
}
extern fn glfwGetRequiredInstanceExtensions(count: *u32) callconv(.c) ?*?[*:0]const u8;

pub const getInstanceProcAddress = glfwGetInstanceProcAddress;
extern fn glfwGetInstanceProcAddress(
    instance: ?vk.Instance,
    procname: [*:0]const u8,
) callconv(vk.vulkan_call_conv) vk.PfnVoidFunction;

pub const Monitor = opaque {};
pub const Window = opaque {
    pub const create = glfw.createWindow;
    pub const destroy = glfw.destroyWindow;
    pub const getUserPointer = glfw.getWindowUserPointer;
    pub const setUserPointer = glfw.setWindowUserPointer;
    pub const setTitle = glfw.setWindowTitle;
    pub const getFramebufferSize = glfw.getFramebufferSize;
    pub const setFramebufferSizeCallback = glfw.setFramebufferSizeCallback;
    pub const shouldClose = glfw.windowShouldClose;
};

pub fn createWindow(
    width: c_int,
    height: c_int,
    title: [:0]const u8,
    monitor: ?*Monitor,
    share: ?*Window,
) Error!*Window {
    if (glfwCreateWindow(width, height, title, monitor, share)) |window| return window;
    try maybeError();
    unreachable;
}
extern fn glfwCreateWindow(
    width: c_int,
    height: c_int,
    title: [*:0]const u8,
    monitor: ?*Monitor,
    share: ?*Window,
) callconv(.c) ?*Window;

pub const destroyWindow = glfwDestroyWindow;
extern fn glfwDestroyWindow(window: *Window) callconv(.c) void;

pub fn createWindowSurface(
    instance: vk.Instance,
    window: *Window,
    allocator: ?*const vk.AllocationCallbacks,
    surface: *vk.SurfaceKHR,
) Error!void {
    if (glfwCreateWindowSurface(instance, window, allocator, surface) == .success) {
        return;
    }
    try maybeError();
    return Error.APIUnavailable;
}
extern fn glfwCreateWindowSurface(
    instance: vk.Instance,
    window: *Window,
    allocator: ?*const vk.AllocationCallbacks,
    surface: *vk.SurfaceKHR,
) callconv(.c) vk.Result;

pub fn getWindowUserPointer(window: *Window, comptime T: type) ?*T {
    return @ptrCast(@alignCast(glfwGetWindowUserPointer(window)));
}
extern fn glfwGetWindowUserPointer(window: *Window) callconv(.c) ?*anyopaque;

pub const setWindowUserPointer = glfwSetWindowUserPointer;
extern fn glfwSetWindowUserPointer(window: *Window, pointer: ?*anyopaque) callconv(.c) void;

pub fn setWindowTitle(window: *Window, title: [:0]const u8) void {
    glfwSetWindowTitle(window, title);
}
extern fn glfwSetWindowTitle(window: *Window, title: [*:0]const u8) callconv(.c) void;

pub fn getFramebufferSize(window: *Window) struct { c_int, c_int } {
    var width: c_int = 0;
    var height: c_int = 0;
    glfwGetFramebufferSize(window, &width, &height);
    return .{ width, height };
}
extern fn glfwGetFramebufferSize(window: *Window, width: ?*c_int, height: ?*c_int) callconv(.c) void;

pub const setFramebufferSizeCallback = glfwSetFramebufferSizeCallback;
extern fn glfwSetFramebufferSizeCallback(window: *Window, callback: ?FramebufferSizeFn) callconv(.c) ?FramebufferSizeFn;
pub const FramebufferSizeFn = *const fn (window: *Window, width: c_int, height: c_int) callconv(.c) void;

pub fn windowShouldClose(window: *Window) bool {
    return glfwWindowShouldClose(window) == .True;
}
extern fn glfwWindowShouldClose(window: *Window) Bool;

pub const getTime = glfwGetTime;
extern fn glfwGetTime() f64;
