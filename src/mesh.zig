const std = @import("std");

const log = std.log.scoped(.mesh);

const glm = @import("glm").as(f32, .Vulkan);
const vk = @import("vulkan");

const float = f32;
const float2 = struct { f32, f32 };
const float3 = struct { f32, f32, f32 };

pub const Vertex = struct {
    pos: float3,
    color: float3,
    tex_coord: float2,

    pub const binding_description = vk.VertexInputBindingDescription{
        .binding = 0,
        .stride = @sizeOf(@This()),
        .input_rate = .vertex,
    };

    pub const attribute_description = generateAttribueDescription(
        @This(),
        binding_description.binding,
        0,
    );

    const last_location = attribute_description[attribute_description.len - 1].location;
};

pub const Instance = struct {
    pos: float3,
    axis: glm.Vec3,
    angle: float,
    scale: float,

    pub const binding_description = vk.VertexInputBindingDescription{
        .binding = 1,
        .stride = @sizeOf(@This()),
        .input_rate = .instance,
    };

    pub const attribute_description = generateAttribueDescription(
        @This(),
        binding_description.binding,
        Vertex.last_location + 1,
    );

    const last_location = attribute_description[attribute_description.len - 1].location;
};

pub const Index = u32;

fn generateAttribueDescription(VertexType: type, binding: comptime_int, location: comptime_int) AttributeDescriptionType(VertexType) {
    const type_info = @typeInfo(VertexType);

    var description: AttributeDescriptionType(VertexType) = undefined;

    inline for (
        type_info.@"struct".field_names,
        type_info.@"struct".field_types,
        &description,
        0..,
    ) |field_name, field_type, *desc, i| {
        desc.* = vk.VertexInputAttributeDescription{
            .binding = binding,
            .location = location + i,
            .format = getAttributeFormat(field_type),
            .offset = @offsetOf(VertexType, field_name),
        };
    }

    return description;
}

fn getAttributeFormat(AttributeType: type) vk.Format {
    const type_info = @typeInfo(AttributeType);

    return switch (type_info) {
        .float => |f| f: {
            if (f.bits == 16) {
                break :f .r16_sfloat;
            } else if (f.bits == 32) {
                break :f .r32_sfloat;
            } else if (f.bits == 64) {
                break :f .r64_sfloat;
            } else {
                @compileError("Floating point type " ++ @typeName(AttributeType) ++ " is not supported");
            }
        },
        .@"struct" => |s| s: {
            if (s.field_types.len < 1) {
                @compileError(@typeName(AttributeType) ++ " has to have at least one type");
            } else if (s.field_types.len > 4) {
                @compileError(@typeName(AttributeType) ++ " has to have at least one type");
            }

            const FirstType = s.field_types[0];

            for (s.field_types[1..]) |field_type| {
                if (field_type != FirstType) {
                    @compileError("Type missmatch in " ++ @typeName(AttributeType) ++
                        ", all fields have to be of the same type");
                }
            }

            const field_format = getAttributeFormat(FirstType);

            var backing = @backingInt(field_format);
            switch (field_format) {
                .r16_sfloat => {
                    backing += (@backingInt(vk.Format.r16g16_sfloat) - @backingInt(vk.Format.r16_sfloat)) *
                        (s.field_types.len - 1);
                },
                .r32_sfloat => {
                    backing += (@backingInt(vk.Format.r32g32_sfloat) - @backingInt(vk.Format.r32_sfloat)) *
                        (s.field_types.len - 1);
                },
                .r64_sfloat => {
                    backing += (@backingInt(vk.Format.r64g64_sfloat) - @backingInt(vk.Format.r64_sfloat)) *
                        (s.field_types.len - 1);
                },
                else => unreachable,
            }

            break :s @fromBackingInt(backing);
        },
        else => unreachable,
    };
}

fn AttributeDescriptionType(VertexType: type) type {
    const type_info = @typeInfo(VertexType);
    if (type_info != .@"struct") {
        @compileError(@typeName(VertexType) ++ " has to be a struct, got a " ++ @tagName(type_info));
    }

    return [type_info.@"struct".field_types.len]vk.VertexInputAttributeDescription;
}
