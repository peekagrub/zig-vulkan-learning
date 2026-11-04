const std = @import("std");
const vk = @import("vulkan");

const allocateDeviceMemory = @import("graphics_context.zig").allocateDeviceMemory;
const log = std.log.scoped(.image);

pub const Image = struct {
    const Self = @This();

    handle: vk.Image = .null,
    memory: vk.DeviceMemory = .null,
    memory_requirements: vk.MemoryRequirements = undefined,

    pub fn init(
        image_extent: vk.Extent3D,
        mip_levels: u32,
        num_samples: vk.SampleCountFlags,
        format: vk.Format,
        tiling: vk.ImageTiling,
        usage: vk.ImageUsageFlags,
        properties: vk.MemoryPropertyFlags,
        instance: vk.InstanceProxy,
        physical_device: vk.PhysicalDevice,
        device: vk.DeviceProxy,
    ) !Self {
        const image = try device.createImage(&vk.ImageCreateInfo{
            .image_type = .@"2d",
            .format = format,
            .extent = image_extent,
            .mip_levels = mip_levels,
            .array_layers = 1,
            .samples = num_samples,
            .tiling = tiling,
            .usage = usage,
            .sharing_mode = .exclusive,
            .initial_layout = .undefined,
        }, null);
        errdefer device.destroyImage(image, null);

        const memory_requirements = device.getImageMemoryRequirements(image);
        const memory = try allocateDeviceMemory(
            memory_requirements,
            properties,
            instance,
            physical_device,
            device,
        );

        try device.bindImageMemory(image, memory, 0);

        return Self{ .handle = image, .memory = memory, .memory_requirements = memory_requirements };
    }

    pub fn recreate(
        self: *Image,
        image_extent: vk.Extent3D,
        mip_levels: u32,
        num_samples: vk.SampleCountFlags,
        format: vk.Format,
        tiling: vk.ImageTiling,
        usage: vk.ImageUsageFlags,
        properties: vk.MemoryPropertyFlags,
        instance: vk.InstanceProxy,
        physical_device: vk.PhysicalDevice,
        device: vk.DeviceProxy,
    ) !void {
        device.destroyImage(self.handle, null);

        self.handle = try device.createImage(&vk.ImageCreateInfo{
            .image_type = .@"2d",
            .format = format,
            .extent = image_extent,
            .mip_levels = mip_levels,
            .array_layers = 1,
            .samples = num_samples,
            .tiling = tiling,
            .usage = usage,
            .sharing_mode = .exclusive,
            .initial_layout = .undefined,
        }, null);
        errdefer device.destroyImage(self.handle, null);

        const memory_requirements = device.getImageMemoryRequirements(self.handle);

        if (memory_requirements.size > self.memory_requirements.size) {
            device.freeMemory(self.memory, null);
            self.memory_requirements = memory_requirements;
            self.memory = try allocateDeviceMemory(
                memory_requirements,
                properties,
                instance,
                physical_device,
                device,
            );
        }
        try device.bindImageMemory(self.handle, self.memory, 0);
    }

    pub fn deinit(self: *const Self, device: vk.DeviceProxy) void {
        device.destroyImage(self.handle, null);
        device.freeMemory(self.memory, null);
    }
};
