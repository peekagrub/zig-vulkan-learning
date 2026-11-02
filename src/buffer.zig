const std = @import("std");
const vk = @import("vulkan");

const log = std.log.scoped(.buffer);

pub const Buffer = struct {
    const Self = @This();

    size: vk.DeviceSize = 0,
    handle: vk.Buffer = .null,
    device_memory: vk.DeviceMemory = .null,
    host_memory: ?*anyopaque = null,
    mapped_size: vk.DeviceSize = 0,
    can_map: bool = false,
    owns_memory: bool = false,

    pub fn init(
        size: vk.DeviceSize,
        usage: vk.BufferUsageFlags,
        properties: vk.MemoryPropertyFlags,
        queue_families: ?[]const u32,
        instance: vk.InstanceProxy,
        physical_device: vk.PhysicalDevice,
        device: vk.DeviceProxy,
    ) !Self {
        const sharing_mode: vk.SharingMode, const queues_count = blk: {
            if (queue_families) |families| {
                if (families.len > 1) {
                    break :blk .{ .concurrent, families.len };
                } else break :blk .{ .exclusive, 0 };
            }
            break :blk .{ .exclusive, 0 };
        };

        const buffer = try device.createBuffer(&vk.BufferCreateInfo{
            .size = size,
            .usage = usage,
            .sharing_mode = sharing_mode,
            .queue_family_index_count = @intCast(queues_count),
            .p_queue_family_indices = if (queue_families) |families| families.ptr else null,
        }, null);
        errdefer device.destroyBuffer(buffer, null);

        const memory_reqs = device.getBufferMemoryRequirements(buffer);
        const memory = try allocateDeviceMemory(
            memory_reqs,
            properties,
            instance,
            physical_device,
            device,
        );

        try device.bindBufferMemory(buffer, memory, 0);

        const can_map = properties.intersect(.{ .host_visible = true }) ==
            vk.MemoryPropertyFlags{ .host_visible = true };
        return Self{
            .size = size,
            .handle = buffer,
            .device_memory = memory,
            .can_map = can_map,
            .owns_memory = true,
        };
    }

    pub fn initAllocated(
        size: vk.DeviceSize,
        usage: vk.BufferUsageFlags,
        memory: vk.DeviceMemory,
        offset: vk.DeviceSize,
        queue_families: ?[]const u32,
        device: vk.DeviceProxy,
    ) !Self {
        const sharing_mode: vk.SharingMode, const queues_count = blk: {
            if (queue_families) |families| {
                if (families.len > 1) {
                    break :blk .{ .concurrent, families.len };
                } else break :blk .{ .exclusive, 0 };
            }
            break :blk .{ .exclusive, 0 };
        };

        const buffer = try device.createBuffer(&vk.BufferCreateInfo{
            .size = size,
            .usage = usage,
            .sharing_mode = sharing_mode,
            .queue_family_index_count = @intCast(queues_count),
            .p_queue_family_indices = if (queue_families) |families| families.ptr else null,
        }, null);
        errdefer device.destroyBuffer(buffer, null);

        log.debug("Binding memory from 0x{x} to 0x{x}", .{ offset, size + offset });

        try device.bindBufferMemory(buffer, memory, offset);

        return Self{
            .size = size,
            .handle = buffer,
            .device_memory = memory,
            .can_map = false,
            .owns_memory = false,
        };
    }

    pub fn allocateMemory(
        sizes: []vk.DeviceSize,
        usage: vk.BufferUsageFlags,
        properties: vk.MemoryPropertyFlags,
        queue_families: ?[]const u32,
        instance: vk.InstanceProxy,
        physical_device: vk.PhysicalDevice,
        device: vk.DeviceProxy,
    ) !vk.DeviceMemory {
        const sharing_mode: vk.SharingMode, const queues_count = blk: {
            if (queue_families) |families| {
                if (families.len > 1) {
                    break :blk .{ .concurrent, families.len };
                } else break :blk .{ .exclusive, 0 };
            }
            break :blk .{ .exclusive, 0 };
        };

        var size: vk.DeviceSize = 0;
        for (sizes) |s| {
            size += s;
        }

        log.debug("Requested size pre-aligmnet: 0x{x}", .{size});

        var create_info = vk.BufferCreateInfo{
            .size = size,
            .usage = usage,
            .sharing_mode = sharing_mode,
            .queue_family_index_count = @intCast(queues_count),
            .p_queue_family_indices = if (queue_families) |families| families.ptr else null,
        };

        var memory_reqs: vk.MemoryRequirements2 = .{ .memory_requirements = undefined };

        device.getDeviceBufferMemoryRequirements(&vk.DeviceBufferMemoryRequirements{
            .p_create_info = &create_info,
        }, &memory_reqs);
        log.debug("Recieved size pre-aligmnet: 0x{x}", .{memory_reqs.memory_requirements.size});

        for (sizes[0..(sizes.len - 1)]) |*s| {
            const bytes_to_aligment = memory_reqs.memory_requirements.alignment - (s.* % memory_reqs.memory_requirements.alignment);

            s.* += bytes_to_aligment;
            size += bytes_to_aligment;
        }

        log.debug("Requested size post-aligmnet: 0x{x}", .{size});

        create_info.size = size;

        device.getDeviceBufferMemoryRequirements(&vk.DeviceBufferMemoryRequirements{
            .p_create_info = &create_info,
        }, &memory_reqs);

        log.debug("Recieved size post-aligmnet: 0x{x}", .{memory_reqs.memory_requirements.size});

        log.debug("Memory alignment should be: 0x{x}", .{memory_reqs.memory_requirements.alignment});

        const memory = try allocateDeviceMemory(
            memory_reqs.memory_requirements,
            properties,
            instance,
            physical_device,
            device,
        );

        return memory;
    }

    pub fn deinit(self: *const Self, device: vk.DeviceProxy) void {
        device.destroyBuffer(self.handle, null);
        if (self.owns_memory) {
            device.freeMemory(self.device_memory, null);
        }
    }

    pub fn map(self: *Buffer, offset: u64, size: u64, device: vk.DeviceProxy) !void {
        log.debug("Mapping from 0x{x} to 0x{x} for buffer with size 0x{x}", .{ offset, offset + size, self.size });
        std.debug.assert(self.can_map);
        std.debug.assert(self.size >= size + offset);

        if (self.host_memory != null) {
            return error.IsStillMapped;
        }
        self.host_memory = try device.mapMemory(self.device_memory, offset, size, .{});
        self.mapped_size = size;
    }

    pub fn unmap(self: *Buffer, device: vk.DeviceProxy) void {
        std.debug.assert(self.can_map);

        if (self.host_memory != null) {
            device.unmapMemory(self.device_memory);
            self.host_memory = null;
            self.mapped_size = 0;
        }
    }

    pub fn copyTo(self: *Buffer, SourceType: type, src: []const SourceType) !void {
        if (self.host_memory) |memory| {
            if (self.mapped_size < @sizeOf(SourceType) * src.len) {
                return error.InsufficientMappedMemory;
            }

            const dst: [*]SourceType = @ptrCast(@alignCast(memory));
            @memcpy(dst, src);

            log.debug("Src: {any}", .{src});
            log.debug("Dst: {any}", .{dst[0..src.len]});
        } else {
            return error.NoMappedMemory;
        }
    }
};

fn allocateDeviceMemory(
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
