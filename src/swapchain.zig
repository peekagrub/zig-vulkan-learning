const std = @import("std");
const vk = @import("vulkan");

const img = @import("image.zig");
const Image = img.Image;
const graphics_context = @import("graphics_context.zig");

const GraphicsContext = graphics_context.GraphicsContext;
const QueueAllocation = graphics_context.GraphicsContext.QueueAllocation;

const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

const log = std.log.scoped(.swapchain);
const max_frames_in_flight = @import("tutorial_app.zig").max_frames_in_flight;

pub const Swapchain = struct {
    const Self = @This();
    pub const PresentState = enum { optimal, suboptimal };

    gpa: Allocator,
    heap: *ArenaAllocator,

    instance: vk.InstanceProxy,
    device: vk.DeviceProxy,
    physical_device: vk.PhysicalDevice,
    surface: vk.SurfaceKHR = .null,

    queue_families: []u32,

    swapchain_extent: vk.Extent2D,

    surface_format: vk.SurfaceFormatKHR = undefined,
    surface_present_mode: vk.PresentModeKHR = undefined,

    handle: vk.SwapchainKHR = .null,

    image_index: u32 = 0,
    swap_images: []SwapImage = undefined,

    depth_format: vk.Format = .undefined,
    sample_count: vk.SampleCountFlags = .{ .@"1" = true },

    helper_images: ?img.ImageBatch(2) = null,
    depth_image: Image = .{},
    depth_image_view: vk.ImageView = .null,
    color_image: Image = .{},
    color_image_view: vk.ImageView = .null,

    present_complete_semaphores: []vk.Semaphore = undefined,

    pub fn init(
        window_extent: vk.Extent2D,
        gc: *const GraphicsContext,
        gpa: Allocator,
        temp: Allocator,
    ) !Self {
        const heap = try gpa.create(ArenaAllocator);
        errdefer gpa.destroy(heap);

        heap.* = .init(temp);
        errdefer heap.deinit();

        const queue_families = try gc.queue_allocation.getSwapchainFamilies(gpa);
        errdefer gpa.free(queue_families);

        var self = Self{
            .gpa = gpa,
            .heap = heap,
            .instance = gc.instance,
            .device = gc.device,
            .physical_device = gc.physical_device,
            .surface = gc.surface,
            .queue_families = queue_families,
            .swapchain_extent = window_extent,
        };

        self.surface_format = try findSurfaceFormat(
            gc.instance,
            gc.physical_device,
            gc.surface,
            heap.allocator(),
        );
        log.debug("Surface format: {}", .{self.surface_format});
        _ = heap.reset(.retain_capacity);

        self.surface_present_mode = try findSurfacePresentMode(
            gc.has_fifo_latest_ready,
            gc.instance,
            gc.physical_device,
            gc.surface,
            heap.allocator(),
        );
        log.debug("Surface present mode: {}", .{self.surface_present_mode});
        _ = heap.reset(.retain_capacity);

        try self.initRecycle(window_extent);
        errdefer self.device.destroySwapchainKHR(self.handle, null);

        try self.createSwapImages();
        errdefer self.deinitSwapImages();

        try self.createHelperImages();
        errdefer {
            self.device.destroyImageView(self.depth_image_view, null);
            if (self.helper_images) |helper_images| {
                self.device.destroyImageView(self.color_image_view, null);
                helper_images.deinit();
            } else {
                self.depth_image.deinit(self.device);
            }
        }

        log.debug("Swapchain has {d} images", .{self.swap_images.len});

        try self.createSyncObjects();

        return self;
    }

    pub fn recreate(self: *Self, window_extent: vk.Extent2D, queue: vk.QueueProxy) !void {
        const old_handle = self.handle;
        defer self.device.destroySwapchainKHR(old_handle, null);

        try queue.waitIdle();

        try self.initRecycle(window_extent);
        try self.reuseSwapImages();
        try self.reuseHelperImages();
    }

    pub fn acquireNextImage(self: *Swapchain, frame_index: usize) !SwapImage {
        const acquire_result = try self.device.acquireNextImage2KHR(&vk.AcquireNextImageInfoKHR{
            .swapchain = self.handle,
            .timeout = std.math.maxInt(u64),
            .semaphore = self.present_complete_semaphores[frame_index],
            .fence = .null,
            .device_mask = 1,
        });

        self.image_index = acquire_result.image_index;

        return self.swap_images[acquire_result.image_index];
    }

    pub fn present(self: *Swapchain, queue: vk.QueueProxy) !PresentState {
        const result = queue.presentKHR(&vk.PresentInfoKHR{
            .wait_semaphore_count = 1,
            .p_wait_semaphores = &.{self.swap_images[self.image_index].render_semaphore},
            .swapchain_count = 1,
            .p_swapchains = &.{self.handle},
            .p_image_indices = &.{self.image_index},
        }) catch |err| {
            if (err == error.OutOfDateKHR) {
                return .suboptimal;
            } else return err;
        };

        return if (result == .suboptimal_khr) .suboptimal else .optimal;
    }

    pub fn deinit(self: *const Self) void {
        for (self.present_complete_semaphores) |semaphore| {
            self.device.destroySemaphore(semaphore, null);
        }
        self.gpa.free(self.present_complete_semaphores);

        self.device.destroyImageView(self.depth_image_view, null);
        if (self.helper_images) |helper_images| {
            self.device.destroyImageView(self.color_image_view, null);
            helper_images.deinit();
        } else {
            self.depth_image.deinit(self.device);
        }

        self.deinitSwapImages();
        self.heap.deinit();
        self.gpa.destroy(self.heap);

        self.gpa.free(self.queue_families);
        self.device.destroySwapchainKHR(self.handle, null);
    }

    fn initRecycle(self: *Self, window_extent: vk.Extent2D) !void {
        var capabilities: vk.SurfaceCapabilities2KHR = .{ .surface_capabilities = undefined };
        try self.instance.getPhysicalDeviceSurfaceCapabilities2KHR(
            self.physical_device,
            &vk.PhysicalDeviceSurfaceInfo2KHR{ .surface = self.surface },
            &capabilities,
        );

        const surface_extent = getSurfaceExtent(capabilities.surface_capabilities, window_extent);

        const image_count =
            if (capabilities.surface_capabilities.max_image_count > 0) @min(
                @max(3, capabilities.surface_capabilities.min_image_count),
                capabilities.surface_capabilities.max_image_count,
            ) else @max(3, capabilities.surface_capabilities.min_image_count);

        self.handle = try self.device.createSwapchainKHR(&vk.SwapchainCreateInfoKHR{
            .surface = self.surface,
            .min_image_count = image_count,
            .image_format = self.surface_format.format,
            .image_color_space = self.surface_format.color_space,
            .image_extent = surface_extent,
            .image_array_layers = 1,
            .image_usage = .{ .color_attachment = true },
            .image_sharing_mode = if (self.queue_families.len > 1) .concurrent else .exclusive,
            .queue_family_index_count = @intCast(self.queue_families.len),
            .p_queue_family_indices = self.queue_families.ptr,
            .pre_transform = capabilities.surface_capabilities.current_transform,
            .composite_alpha = .{ .opaque_khr = true },
            .present_mode = self.surface_present_mode,
            .clipped = .true,
            .old_swapchain = self.handle,
        }, null);
        errdefer self.device.destroySwapchainKHR(self.handle, null);

        self.swapchain_extent = surface_extent;
    }

    fn createSyncObjects(self: *Self) !void {
        self.present_complete_semaphores = try self.gpa.alloc(vk.Semaphore, max_frames_in_flight);
        errdefer self.gpa.free(self.present_complete_semaphores);

        var i: usize = 0;
        errdefer {
            for (self.present_complete_semaphores[0..i]) |semaphore| {
                self.device.destroySemaphore(semaphore, null);
            }
        }

        for (self.present_complete_semaphores) |*semaphore| {
            semaphore.* = try self.device.createSemaphore(&vk.SemaphoreCreateInfo{}, null);
            i += 1;
        }
    }

    fn deinitSwapImages(self: *const Self) void {
        for (self.swap_images) |image| {
            image.deinit(self.device);
        }
        _ = self.heap.reset(.retain_capacity);
    }

    fn createSwapImages(self: *Self) !void {
        const allocator = self.heap.allocator();
        errdefer _ = self.heap.reset(.retain_capacity);

        const images = try self.device.getSwapchainImagesAllocKHR(self.handle, allocator);
        self.swap_images = try allocator.alloc(SwapImage, images.len);

        var i: usize = 0;
        errdefer {
            for (self.swap_images[0..i]) |image_view| {
                image_view.deinit(self.device);
            }
        }

        for (images) |image| {
            self.swap_images[i] = try .init(image, self.surface_format.format, self.device);

            i += 1;
        }
    }

    fn reuseSwapImages(self: *Self) !void {
        const allocator = self.heap.allocator();
        errdefer _ = self.heap.reset(.retain_capacity);

        const handles = try self.device.getSwapchainImagesAllocKHR(self.handle, allocator);

        errdefer {
            for (self.swap_images) |image_view| {
                image_view.deinit(self.device);
            }
        }

        for (self.swap_images, handles) |*swap_image, handle| {
            try swap_image.reuse(handle, self.surface_format.format, self.device);
        }
    }

    fn reuseHelperImages(self: *Self) !void {
        if (self.helper_images) |*helper_images| {
            try helper_images.recreate(.{
                .width = self.swapchain_extent.width,
                .height = self.swapchain_extent.height,
                .depth = 1,
            });
            errdefer helper_images.deinit();

            self.depth_image = helper_images.images[0];
            self.color_image = helper_images.images[1];

            self.device.destroyImageView(self.color_image_view, null);
            self.color_image_view = try self.device.createImageView(&vk.ImageViewCreateInfo{
                .image = self.color_image.handle,
                .view_type = .@"2d",
                .format = self.surface_format.format,
                .components = .{
                    .r = .identity,
                    .g = .identity,
                    .b = .identity,
                    .a = .identity,
                },
                .subresource_range = .{
                    .aspect_mask = .{ .color = true },
                    .base_mip_level = 0,
                    .level_count = 1,
                    .base_array_layer = 0,
                    .layer_count = 1,
                },
            }, null);
        } else {
            try self.depth_image.recreate(
                .{ .width = self.swapchain_extent.width, .height = self.swapchain_extent.height, .depth = 1 },
                .{ .device_local = true },
                self.instance,
                self.physical_device,
                self.device,
            );
        }

        self.device.destroyImageView(self.depth_image_view, null);
        self.depth_image_view = try self.device.createImageView(&vk.ImageViewCreateInfo{
            .image = self.depth_image.handle,
            .view_type = .@"2d",
            .format = self.depth_format,
            .components = .{
                .r = .identity,
                .g = .identity,
                .b = .identity,
                .a = .identity,
            },
            .subresource_range = .{
                .aspect_mask = .{ .depth = true },
                .base_mip_level = 0,
                .level_count = 1,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        }, null);
    }

    fn createHelperImages(self: *Self) !void {
        self.depth_format = try graphics_context.findDepthFormat(self.instance, self.physical_device);

        const samples = graphics_context.findSampleCount(self.instance, self.physical_device);

        self.sample_count = samples;

        if (samples.@"1") {
            self.depth_image = try img.Image.init(
                .{
                    .width = self.swapchain_extent.width,
                    .height = self.swapchain_extent.height,
                    .depth = 1,
                },
                1,
                .{ .@"1" = true },
                self.depth_format,
                .optimal,
                .{ .depth_stencil_attachment = true },
                .{ .device_local = true },
                self.instance,
                self.physical_device,
                self.device,
            );
        } else {
            const batch = [_]img.ImageAllocationInfo{
                img.ImageAllocationInfo.init(
                    .{
                        .width = self.swapchain_extent.width,
                        .height = self.swapchain_extent.height,
                        .depth = 1,
                    },
                    1,
                    samples,
                    self.depth_format,
                    .optimal,
                    .{ .depth_stencil_attachment = true },
                ),
                img.ImageAllocationInfo.init(
                    .{
                        .width = self.swapchain_extent.width,
                        .height = self.swapchain_extent.height,
                        .depth = 1,
                    },
                    1,
                    samples,
                    self.surface_format.format,
                    .optimal,
                    .{ .color_attachment = true, .transient_attachment = true },
                ),
            };

            const helper_images = try img.ImageBatch(batch.len).init(&batch, .{ .device_local = true }, self.instance, self.physical_device, self.device);
            errdefer helper_images.deinit();

            self.helper_images = helper_images;
            self.depth_image = helper_images.images[0];
            self.color_image = helper_images.images[1];

            self.color_image_view = try self.device.createImageView(&vk.ImageViewCreateInfo{
                .image = self.color_image.handle,
                .view_type = .@"2d",
                .format = self.surface_format.format,
                .components = .{
                    .r = .identity,
                    .g = .identity,
                    .b = .identity,
                    .a = .identity,
                },
                .subresource_range = .{
                    .aspect_mask = .{ .color = true },
                    .base_mip_level = 0,
                    .level_count = 1,
                    .base_array_layer = 0,
                    .layer_count = 1,
                },
            }, null);
        }
        errdefer {
            if (self.helper_images) |helper_images| {
                helper_images.deinit();
                self.device.destroyImageView(self.color_image_view, null);
            } else {
                self.depth_image.deinit(self.device);
            }
        }

        self.depth_image_view = try self.device.createImageView(&vk.ImageViewCreateInfo{
            .image = self.depth_image.handle,
            .view_type = .@"2d",
            .format = self.depth_format,
            .components = .{
                .r = .identity,
                .g = .identity,
                .b = .identity,
                .a = .identity,
            },
            .subresource_range = .{
                .aspect_mask = .{ .depth = true },
                .base_mip_level = 0,
                .level_count = 1,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        }, null);
        errdefer self.device.destroyImageView(self.depth_image_view, null);
    }
};

pub const SwapImage = struct {
    const Self = @This();

    handle: vk.Image,
    image_view: vk.ImageView,
    render_semaphore: vk.Semaphore,

    pub fn init(image: vk.Image, format: vk.Format, device: vk.DeviceProxy) !Self {
        const image_view = try device.createImageView(&vk.ImageViewCreateInfo{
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
                .aspect_mask = .{ .color = true },
                .base_mip_level = 0,
                .level_count = 1,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        }, null);
        errdefer device.destroyImageView(image_view, null);

        const semaphore = try device.createSemaphore(&vk.SemaphoreCreateInfo{}, null);

        return Self{
            .handle = image,
            .image_view = image_view,
            .render_semaphore = semaphore,
        };
    }

    pub fn reuse(self: *Self, image: vk.Image, format: vk.Format, device: vk.DeviceProxy) !void {
        device.destroyImageView(self.image_view, null);
        self.image_view = try device.createImageView(&vk.ImageViewCreateInfo{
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
                .aspect_mask = .{ .color = true },
                .base_mip_level = 0,
                .level_count = 1,
                .base_array_layer = 0,
                .layer_count = 1,
            },
        }, null);

        self.handle = image;
    }

    pub fn deinit(self: *const Self, device: vk.DeviceProxy) void {
        device.destroySemaphore(self.render_semaphore, null);
        device.destroyImageView(self.image_view, null);
    }
};

pub fn findSurfaceFormat(
    instance: vk.InstanceProxy,
    physical_device: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    allocator: Allocator,
) !vk.SurfaceFormatKHR {
    const preferred_formats = vk.SurfaceFormatKHR{
        .format = .b8g8r8a8_srgb,
        .color_space = .srgb_nonlinear_khr,
    };

    const surface_info: vk.PhysicalDeviceSurfaceInfo2KHR = .{
        .surface = surface,
    };
    var formats = try allocator.alloc(vk.SurfaceFormat2KHR, 0);
    var count: u32 = 0;
    var result = vk.Result.incomplete;
    while (result == .incomplete) {
        _ = try instance.getPhysicalDeviceSurfaceFormats2KHR(
            physical_device,
            &surface_info,
            &count,
            null,
        );
        formats = try allocator.realloc(formats, count);
        @memset(formats, vk.SurfaceFormat2KHR{ .surface_format = undefined });
        result = try instance.getPhysicalDeviceSurfaceFormats2KHR(
            physical_device,
            &surface_info,
            &count,
            formats.ptr,
        );
    }

    for (formats) |format| {
        if (format.surface_format.format == preferred_formats.format and
            format.surface_format.color_space == preferred_formats.color_space)
        {
            return format.surface_format;
        }
    } else {
        return formats[0].surface_format;
    }
}

pub fn findSurfacePresentMode(
    has_fifo_latest_ready: bool,
    instance: vk.InstanceProxy,
    physical_device: vk.PhysicalDevice,
    surface: vk.SurfaceKHR,
    allocator: Allocator,
) !vk.PresentModeKHR {
    const present_modes = try instance.getPhysicalDeviceSurfacePresentModesAllocKHR(
        physical_device,
        surface,
        allocator,
    );
    std.log.debug("Available present modes: {any}", .{present_modes});

    var current_score: u8 = 0;
    var best_mode: vk.PresentModeKHR = .fifo_khr;

    for (present_modes) |mode| {
        const score: u8 = switch (mode) {
            .immediate_khr => 5,
            .mailbox_khr => 10,
            .fifo_khr => 2,
            .fifo_relaxed_khr => 3,
            .fifo_latest_ready_khr => if (has_fifo_latest_ready) 7 else 0,
            else => 1,
        };

        if (score > current_score) {
            current_score = score;
            best_mode = mode;
        }
    }

    return best_mode;
}

fn getSurfaceExtent(capabilities: vk.SurfaceCapabilitiesKHR, window_extent: vk.Extent2D) vk.Extent2D {
    if (capabilities.current_extent.width == 0xffff_ffff and
        capabilities.current_extent.width == 0xffff_ffff)
    {
        return window_extent;
    } else {
        return vk.Extent2D{
            .width = std.math.clamp(
                window_extent.width,
                capabilities.min_image_extent.width,
                capabilities.max_image_extent.width,
            ),
            .height = std.math.clamp(
                window_extent.height,
                capabilities.min_image_extent.height,
                capabilities.max_image_extent.height,
            ),
        };
    }
}
