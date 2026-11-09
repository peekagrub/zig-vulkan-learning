const std = @import("std");
const vk = @import("vulkan");

const log = std.log.scoped(.util);

pub fn StructureChain(StructureFields: type) type {
    const type_info = @typeInfo(StructureFields);

    if (type_info != .@"struct") {
        @compileError(@typeName(StructureFields) ++ " has to be a struct, got a " ++ @tagName(type_info));
    }

    const fields = type_info.@"struct".fields;

    if (fields.len < 1) {
        @compileError(@typeName(StructureFields) ++ " has to have at least one field");
    }

    comptime var field_names: [fields.len][]const u8 = @splat("");

    comptime var field_types: [fields.len]type = @splat(void);

    const Attributes = std.builtin.Type.StructField.Attributes;

    comptime var field_attrs: [fields.len]Attributes = @splat(.{});

    for (fields, 0..) |field, i| {
        const field_info = @typeInfo(field.type);

        if (field_info != .@"struct") {
            @compileError("Field '" ++ field.name ++ "' has to be a struct, got a " ++ @tagName(field_info));
        } else if (!@hasField(field.type, "p_next")) {
            @compileError("Field '" ++ field.name ++ "' has to have a p_next field");
        } else if (@FieldType(field.type, "p_next") != ?*anyopaque and @FieldType(field.type, "p_next") != ?*const anyopaque) {
            @compileError("Field '" ++ field.name ++ "' has to have a p_next of type '?*anyopaque' or '?*const anyopaque, found '" ++ @typeName(@FieldType(field.type, "p_next")) ++ "'");
        }

        field_names[i] = field.name;
        field_types[i] = field.type;
        field_attrs[i] = Attributes{
            .@"comptime" = false,
            .@"align" = field.alignment,
            .default_value_ptr = field.default_value_ptr,
        };
    }

    const ChainFields = @Struct(.auto, null, &field_names, &field_types, &field_attrs);
    return struct {
        const Self = @This();
        var instance: Self = .{};

        fields: ChainFields = .{},

        pub fn init() *Self {
            instance = .{};

            inline for (fields, 0..) |field, i| {
                if (i < fields.len - 1) {
                    @field(instance.fields, field.name).p_next = &@field(instance.fields, fields[i + 1].name);
                }
            }

            return &instance;
        }

        pub fn get(self: *Self, FieldType: type) *FieldType {
            inline for (fields) |field| {
                if (field.type == FieldType) {
                    return &@field(self.fields, field.name);
                }
            } else {
                @compileError("Couldn't find a field of type '" ++ @typeName(FieldType) ++ "'");
            }
        }

        pub fn head(self: *Self) *fields[0].type {
            return self.get(fields[0].type);
        }
    };
}

pub fn chain_structures(structures: anytype) void {
    const T = @TypeOf(structures);
    const type_info = @typeInfo(T);

    if (type_info != .pointer) {
        @compileError(@typeName(T) ++ " has to be a pointer to a struct, got a " ++ @tagName(type_info));
    }

    const Child = type_info.pointer.child;
    const child_info = @typeInfo(Child);

    if (child_info != .@"struct") {
        @compileError(@typeName(T) ++ " has to be a struct, got a " ++ @tagName(child_info));
    }

    const child_struct = child_info.@"struct";

    comptime var i: usize = child_struct.field_types.len;
    if (i < 1) {
        @compileError(@typeName(Child) ++ " has to have at least one field");
    }

    var prev: ?*anyopaque = null;
    inline while (i > 0) {
        i -= 1;

        const field_type = child_struct.field_types[i];
        const field_name = child_struct.field_names[i];
        const field_info = @typeInfo(field_type);

        if (field_info != .@"struct") {
            @compileError("Field '" ++ field_name ++ "' has to be a struct, got a " ++ @tagName(field_info));
        } else if (!@hasField(field_type, "p_next")) {
            @compileError("Field '" ++ field_name ++ "' has to have a p_next field");
        } else if (@FieldType(field_type, "p_next") != ?*anyopaque and
            @FieldType(field_type, "p_next") != ?*const anyopaque)
        {
            @compileError("Field '" ++ field_name ++
                "' has to have a p_next of type '?*anyopaque' or '?*const anyopaque, found '" ++
                @typeName(@FieldType(field_type, "p_next")) ++ "'");
        }

        @field(structures, field_name).p_next = prev;
        prev = &@field(structures, field_name);
    }
}

pub fn chain_tuple(tuple: anytype) void {
    const T = @TypeOf(tuple);
    const type_info = @typeInfo(T);

    if (type_info != .pointer) {
        @compileError(@typeName(T) ++ " has to be a pointer to a tuple, got a " ++ @tagName(type_info));
    }

    const Child = type_info.pointer.child;
    const child_info = @typeInfo(Child);

    if (child_info != .@"struct" and child_info.@"struct".is_tuple) {
        @compileError(@typeName(Child) ++ " has to be a tuple, got a " ++ @tagName(child_info));
    }

    comptime var i: isize = tuple.len;
    if (i < 2) {
        @compileError(@typeName(Child) ++ " has to have at least two fields");
    }

    i -= 1;
    var prev: ?*anyopaque = &tuple[i];
    i -= 1;
    inline while (i >= 0) : (i -= 1) {
        const field_info = @typeInfo(child_info.@"struct".field_types[i]);

        if (field_info == .optional) {
            if (tuple[i]) |*field| {
                field.p_next = prev;
                prev = field;
            }
        } else {
            tuple[i].p_next = prev;
            prev = &tuple[i];
        }
    }
}

pub fn generateAttribueDescription(VertexType: type, binding: comptime_int, location: comptime_int) AttributeDescriptionType(VertexType) {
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
