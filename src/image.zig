const std = @import("std");
const vk = @import("vulkan");

const allocateDeviceMemory = @import("graphics_context.zig").allocateDeviceMemory;
const log = std.log.scoped(.image);

pub const Image = struct {
    const Self = @This();

    create_info: vk.ImageCreateInfo = undefined,

    handle: vk.Image = .null,
    owns_memory: bool = false,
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
        const create_info = vk.ImageCreateInfo{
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
        };

        const image = try device.createImage(&create_info, null);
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

        return Self{ .create_info = create_info, .handle = image, .owns_memory = true, .memory = memory, .memory_requirements = memory_requirements };
    }

    pub fn initAllocated(
        create_info: vk.ImageCreateInfo,
        memory: vk.DeviceMemory,
        offset: vk.DeviceSize,
        device: vk.DeviceProxy,
    ) !Self {
        const image = try device.createImage(&create_info, null);
        errdefer device.destroyImage(image, null);

        const memory_requirements = device.getImageMemoryRequirements(image);

        try device.bindImageMemory(image, memory, offset);

        return Self{ .create_info = create_info, .handle = image, .memory = memory, .memory_requirements = memory_requirements };
    }

    pub fn recreate(
        self: *Image,
        image_extent: vk.Extent3D,
        properties: vk.MemoryPropertyFlags,
        instance: vk.InstanceProxy,
        physical_device: vk.PhysicalDevice,
        device: vk.DeviceProxy,
    ) !void {
        std.debug.assert(self.owns_memory);

        device.destroyImage(self.handle, null);

        self.create_info.extent = image_extent;

        self.handle = try device.createImage(self.create_info, null);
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
        if (self.owns_memory)
            device.freeMemory(self.memory, null);
    }
};

pub fn ImageBatch(count: comptime_int) type {
    return struct {
        const Self = @This();

        images: [count]Image,
        memory_requirments: vk.MemoryRequirements,
        memory: vk.DeviceMemory,
        properties: vk.MemoryPropertyFlags,
        instance: vk.InstanceProxy,
        physical_device: vk.PhysicalDevice,
        device: vk.DeviceProxy,

        pub fn init(
            image_infos: []const ImageAllocationInfo,
            properties: vk.MemoryPropertyFlags,
            instance: vk.InstanceProxy,
            physical_device: vk.PhysicalDevice,
            device: vk.DeviceProxy,
        ) !Self {
            std.debug.assert(image_infos.len == count);

            var infos: [count]ImageAllocationInfo = undefined;

            @memcpy(&infos, image_infos);

            const memory_requirments = try getMemoryRequirements(&infos, device);

            const memory = try allocateDeviceMemory(memory_requirments, properties, instance, physical_device, device);

            var images: [count]Image = @splat(.{});

            errdefer {
                for (images) |img| {
                    if (img.handle != .null)
                        img.deinit(device);
                }
            }

            for (&images, infos) |*img, info| {
                img.* = try .initAllocated(info.create_info, memory, info.offset, device);
            }

            return Self{
                .images = images,
                .memory_requirments = memory_requirments,
                .memory = memory,
                .properties = properties,
                .instance = instance,
                .physical_device = physical_device,
                .device = device,
            };
        }

        pub fn recreate(self: *Self, extent: vk.Extent3D) !void {
            var infos: [count]ImageAllocationInfo = @splat(ImageAllocationInfo{
                .create_info = undefined,
                .offset = 0,
                .memory_type_bits = 0,
            });

            for (&self.images, &infos) |*img, *info| {
                self.device.destroyImage(img.handle, null);
                img.handle = .null;

                img.create_info.extent = extent;
                info.create_info = img.create_info;
            }

            const new_memory_requirments = try getMemoryRequirements(&infos, self.device);

            if (new_memory_requirments.size > self.memory_requirments.size) {
                self.device.freeMemory(self.memory, null);
                self.memory_requirments = new_memory_requirments;
                self.memory = try allocateDeviceMemory(
                    self.memory_requirments,
                    self.properties,
                    self.instance,
                    self.physical_device,
                    self.device,
                );
            }

            errdefer {
                for (self.images) |img| {
                    if (img.handle != .null)
                        img.deinit(self.device);
                }
            }

            for (&self.images, infos) |*img, info| {
                img.* = try .initAllocated(info.create_info, self.memory, info.offset, self.device);
            }
        }

        pub fn deinit(self: *const Self) void {
            for (self.images) |img| {
                img.deinit(self.device);
            }

            self.device.freeMemory(self.memory, null);
        }

        fn getMemoryRequirements(
            image_batch: []ImageAllocationInfo,
            device: vk.DeviceProxy,
        ) !vk.MemoryRequirements {
            var memory_requirments: vk.MemoryRequirements = .{
                .size = 0,
                .alignment = 0,
                .memory_type_bits = ~@as(u32, 0),
            };

            for (image_batch) |*image| {
                var memory_reqs: vk.MemoryRequirements2 = .{ .memory_requirements = undefined };

                device.getDeviceImageMemoryRequirements(&vk.DeviceImageMemoryRequirements{
                    .p_create_info = &image.create_info,
                    .plane_aspect = .{},
                }, &memory_reqs);

                log.debug("Requirements: {any}", .{memory_reqs.memory_requirements});

                const alignment = memory_reqs.memory_requirements.alignment;
                if (memory_requirments.size % alignment != 0) {
                    memory_requirments.size += alignment - (memory_requirments.size % alignment);
                }

                image.offset = memory_requirments.size;
                image.memory_type_bits = memory_reqs.memory_requirements.memory_type_bits;

                memory_requirments.size += memory_reqs.memory_requirements.size;
                memory_requirments.memory_type_bits &= memory_reqs.memory_requirements.memory_type_bits;
            }

            if (memory_requirments.memory_type_bits == 0) {
                return error.IncompatibleImages;
            }

            return memory_requirments;
        }
    };
}

handle: vk.Image = .null,
memory: vk.DeviceMemory = .null,
memory_requirements: vk.MemoryRequirements = undefined,

pub const ImageAllocationInfo = struct {
    create_info: vk.ImageCreateInfo,
    offset: vk.DeviceSize,
    memory_type_bits: u32,

    pub fn init(
        image_extent: vk.Extent3D,
        mip_levels: u32,
        num_samples: vk.SampleCountFlags,
        format: vk.Format,
        tiling: vk.ImageTiling,
        usage: vk.ImageUsageFlags,
    ) ImageAllocationInfo {
        return ImageAllocationInfo{ .create_info = .{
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
        }, .offset = 0, .memory_type_bits = 0 };
    }
};
