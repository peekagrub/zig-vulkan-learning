const std = @import("std");
const vk = @import("vulkan");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;
const Vertex = @import("vertex.zig").Vertex;
const UniformBufferObject = @import("uniform_buffers.zig").UniformBufferObject;

const vert_spv align(@alignOf(u32)) = @embedFile("vertex_shader").*;
const frag_spv align(@alignOf(u32)) = @embedFile("fragment_shader").*;

pub const Pipeline = struct {
    render_pass: vk.RenderPass,
    descriptor_layout: vk.DescriptorSetLayout,
    pipeline_layout: vk.PipelineLayout,
    handle: vk.Pipeline,

    pub fn init(gc: *const GraphicsContext, swapchain: Swapchain) !Pipeline {
        var self: Pipeline = undefined;
        try self.init_render_pass(gc, swapchain);
        errdefer gc.dev.destroyRenderPass(self.render_pass, null);

        try self.init_pipeline(gc);

        return self;
    }

    fn init_render_pass(self: *Pipeline, gc: *const GraphicsContext, swapchain: Swapchain) !void {
        const color_attachment = vk.AttachmentDescription{
            .format = swapchain.surface_format.format,
            .samples = .{ .@"1_bit" = true },
            .load_op = .clear,
            .store_op = .store,
            .stencil_load_op = .dont_care,
            .stencil_store_op = .dont_care,
            .initial_layout = .undefined,
            .final_layout = .present_src_khr,
        };

        const color_attachment_ref = vk.AttachmentReference{
            .attachment = 0,
            .layout = .color_attachment_optimal,
        };

        const subpass = vk.SubpassDescription{
            .pipeline_bind_point = .graphics,
            .color_attachment_count = 1,
            .p_color_attachments = @ptrCast(&color_attachment_ref),
        };

        const dependency = vk.SubpassDependency{
            .src_subpass = vk.SUBPASS_EXTERNAL,
            .dst_subpass = 0,
            .src_stage_mask = .{ .color_attachment_output_bit = true },
            .src_access_mask = .{},
            .dst_stage_mask = .{ .color_attachment_output_bit = true },
            .dst_access_mask = .{ .color_attachment_write_bit = true },
        };

        self.render_pass = try gc.dev.createRenderPass(&vk.RenderPassCreateInfo{
            .attachment_count = 1,
            .p_attachments = @ptrCast(&color_attachment),
            .subpass_count = 1,
            .p_subpasses = @ptrCast(&subpass),
            .dependency_count = 1,
            .p_dependencies = @ptrCast(&dependency),
        }, null);
    }

    fn init_pipeline(self: *Pipeline, gc: *const GraphicsContext) !void {
        const vert_mod = try gc.dev.createShaderModule(&vk.ShaderModuleCreateInfo{
            .code_size = vert_spv.len,
            .p_code = @ptrCast(&vert_spv),
        }, null);
        defer gc.dev.destroyShaderModule(vert_mod, null);

        const frag_mod = try gc.dev.createShaderModule(&vk.ShaderModuleCreateInfo{
            .code_size = frag_spv.len,
            .p_code = @ptrCast(&frag_spv),
        }, null);
        defer gc.dev.destroyShaderModule(frag_mod, null);

        const shader_stage_info = [_]vk.PipelineShaderStageCreateInfo{
            .{
                .stage = .{ .vertex_bit = true },
                .module = vert_mod,
                .p_name = "main",
            },
            .{
                .stage = .{ .fragment_bit = true },
                .module = frag_mod,
                .p_name = "main",
            },
        };

        const vertex_input_info = vk.PipelineVertexInputStateCreateInfo{
            .vertex_binding_description_count = 1,
            .p_vertex_binding_descriptions = @ptrCast(&Vertex.binding_description),
            .vertex_attribute_description_count = @intCast(Vertex.attribute_description.len),
            .p_vertex_attribute_descriptions = @ptrCast(&Vertex.attribute_description),
        };

        const input_assembly_info = vk.PipelineInputAssemblyStateCreateInfo{
            .topology = .triangle_list,
            .primitive_restart_enable = .false,
        };

        const viewport_state_info = vk.PipelineViewportStateCreateInfo{
            .viewport_count = 1,
            .scissor_count = 1,
        };

        const raster_state_info = vk.PipelineRasterizationStateCreateInfo{
            .depth_clamp_enable = .false,
            .rasterizer_discard_enable = .false,
            .polygon_mode = .fill,
            .cull_mode = .{ .back_bit = true },
            .front_face = .counter_clockwise,
            .depth_bias_enable = .false,
            .depth_bias_constant_factor = 0,
            .depth_bias_clamp = 0,
            .depth_bias_slope_factor = 0,
            .line_width = 1,
        };

        const multisample_state_info = vk.PipelineMultisampleStateCreateInfo{
            .rasterization_samples = .{ .@"1_bit" = true },
            .sample_shading_enable = .false,
            .min_sample_shading = 1,
            .alpha_to_coverage_enable = .false,
            .alpha_to_one_enable = .false,
        };

        const color_blend_state = vk.PipelineColorBlendAttachmentState{
            .blend_enable = .false,
            .src_color_blend_factor = .one,
            .dst_color_blend_factor = .zero,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .one,
            .dst_alpha_blend_factor = .zero,
            .alpha_blend_op = .add,
            .color_write_mask = .{ .r_bit = true, .g_bit = true, .b_bit = true, .a_bit = true },
        };

        const color_blend_state_info = vk.PipelineColorBlendStateCreateInfo{
            .logic_op_enable = .false,
            .logic_op = .copy,
            .attachment_count = 1,
            .p_attachments = @ptrCast(&color_blend_state),
            .blend_constants = [_]f32{ 0, 0, 0, 0 },
        };

        const dynamic_state = [_]vk.DynamicState{ .viewport, .scissor };
        const dynamic_state_info = vk.PipelineDynamicStateCreateInfo{
            .flags = .{},
            .dynamic_state_count = dynamic_state.len,
            .p_dynamic_states = &dynamic_state,
        };

        self.descriptor_layout = try gc.dev.createDescriptorSetLayout(&vk.DescriptorSetLayoutCreateInfo{
            .binding_count = 1,
            .p_bindings = @ptrCast(&UniformBufferObject.layout_binding),
        }, null);
        errdefer gc.dev.destroyDescriptorSetLayout(self.descriptor_layout, null);

        self.pipeline_layout = try gc.dev.createPipelineLayout(&vk.PipelineLayoutCreateInfo{
            .set_layout_count = 1,
            .p_set_layouts = @ptrCast(&self.descriptor_layout),
            .push_constant_range_count = 0,
        }, null);
        errdefer gc.dev.destroyPipelineLayout(self.pipeline_layout, null);

        const pipeline_info = vk.GraphicsPipelineCreateInfo{
            .flags = .{},
            .stage_count = @intCast(shader_stage_info.len),
            .p_stages = &shader_stage_info,
            .p_vertex_input_state = &vertex_input_info,
            .p_input_assembly_state = &input_assembly_info,
            .p_tessellation_state = null,
            .p_viewport_state = &viewport_state_info,
            .p_rasterization_state = &raster_state_info,
            .p_multisample_state = &multisample_state_info,
            .p_depth_stencil_state = null,
            .p_color_blend_state = &color_blend_state_info,
            .p_dynamic_state = &dynamic_state_info,
            .layout = self.pipeline_layout,
            .render_pass = self.render_pass,
            .subpass = 0,
            .base_pipeline_handle = .null_handle,
            .base_pipeline_index = -1,
        };

        _ = try gc.dev.createGraphicsPipelines(
            .null_handle,
            1,
            @ptrCast(&pipeline_info),
            null,
            @ptrCast(&self.handle),
        );
    }

    pub fn deinit(self: Pipeline, gc: *const GraphicsContext) void {
        gc.dev.destroyPipeline(self.handle, null);
        gc.dev.destroyPipelineLayout(self.pipeline_layout, null);
        gc.dev.destroyDescriptorSetLayout(self.descriptor_layout, null);
        gc.dev.destroyRenderPass(self.render_pass, null);
    }
};
