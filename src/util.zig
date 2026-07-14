const std = @import("std");
const vk = @import("vulkan");

pub fn StructureChain(chain_struct: type) type {
    const type_info = @typeInfo(chain_struct);

    const fields = type_info.@"struct".fields;

    comptime var field_names: [fields.len][]const u8 = [_][]const u8{""} ** fields.len;

    comptime var field_types: [fields.len]type = [_]type{void} ** fields.len;

    const Attributes = std.builtin.Type.StructField.Attributes;

    comptime var field_attrs: [fields.len]Attributes = [_]Attributes{.{}} ** fields.len;

    for (fields, 0..) |field, i| {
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
        fields: ChainFields = .{},

        pub fn init_pointers(self: *Self) void {
            inline for (fields, 0..) |*field, i| {
                if (i < fields.len - 1) {
                    @field(self.fields, field.name).p_next = &@field(self.fields, fields[i + 1].name);
                }
            }
        }

        pub fn head(self: *Self) *fields[0].type {
            return &@field(self.fields, fields[0].name);
        }
    };
}
