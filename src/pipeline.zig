const std = @import("std");
const vk = @import("vulkan");

const GraphicsContext = @import("graphics_context.zig").GraphicsContext;
const Swapchain = @import("swapchain.zig").Swapchain;

const Allocator = std.mem.Allocator;

const vert_spv align(@alignOf(u32)) = @embedFile("vertex_shader").*;
const frag_spv align(@alignOf(u32)) = @embedFile("fragment_shader").*;

pub const Pipeline = struct {
    const Self = @This();

    render_pass: vk.RenderPass,
    layout: vk.PipelineLayout,
    handle: vk.Pipeline,

    pub fn init(gc: *const GraphicsContext, swapchain: Swapchain) !Self {
        const render_pass = try init_render_pass(gc, swapchain);
        errdefer gc.dev.destroyRenderPass(render_pass, null);

        return try init_with_render_pass(gc, render_pass, swapchain);
    }

    fn init_render_pass(gc: *const GraphicsContext, swapchain: Swapchain) !vk.RenderPass {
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

        return try gc.dev.createRenderPass(&vk.RenderPassCreateInfo{
            .attachment_count = 1,
            .p_attachments = @ptrCast(&color_attachment),
            .subpass_count = 1,
            .p_subpasses = @ptrCast(&subpass),
            .dependency_count = 1,
            .p_dependencies = @ptrCast(&dependency),
        }, null);
    }

    fn init_with_render_pass(gc: *const GraphicsContext, render_pass: vk.RenderPass, swapchain: Swapchain) !Self {
        _ = swapchain; // autofix
        _ = swapchain; // autofix
        const vert_mod = try gc.dev.createShaderModule(&.{
            .code_size = vert_spv.len,
            .p_code = @ptrCast(&vert_spv),
        }, null);
        defer gc.dev.destroyShaderModule(vert_mod, null);

        const frag_mod = try gc.dev.createShaderModule(&.{
            .code_size = frag_spv.len,
            .p_code = @ptrCast(&frag_spv),
        }, null);
        defer gc.dev.destroyShaderModule(frag_mod, null);

        const pssci = [_]vk.PipelineShaderStageCreateInfo{
            vk.PipelineShaderStageCreateInfo{
                .stage = .{ .vertex_bit = true },
                .module = vert_mod,
                .p_name = "main",
            },
            vk.PipelineShaderStageCreateInfo{
                .stage = .{ .fragment_bit = true },
                .module = frag_mod,
                .p_name = "main",
            },
        };

        const pvisci = vk.PipelineVertexInputStateCreateInfo{
            .vertex_binding_description_count = 0,
            .p_vertex_binding_descriptions = null,
            .vertex_attribute_description_count = 0,
            .p_vertex_attribute_descriptions = null,
        };

        const piasci = vk.PipelineInputAssemblyStateCreateInfo{
            .topology = .triangle_list,
            .primitive_restart_enable = .false,
        };

        const pvsci = vk.PipelineViewportStateCreateInfo{
            .viewport_count = 1,
            .p_viewports = null,
            .scissor_count = 1,
            .p_scissors = null,
        };

        const prsci = vk.PipelineRasterizationStateCreateInfo{
            .depth_clamp_enable = .false,
            .rasterizer_discard_enable = .false,
            .polygon_mode = .fill,
            .line_width = 1,
            .cull_mode = .{ .back_bit = true },
            .front_face = .clockwise,
            .depth_bias_enable = .false,
            .depth_bias_constant_factor = 0,
            .depth_bias_clamp = 0,
            .depth_bias_slope_factor = 0,
        };

        const pmsci = vk.PipelineMultisampleStateCreateInfo{
            .sample_shading_enable = .false,
            .rasterization_samples = .{ .@"1_bit" = true },
            .min_sample_shading = 1,
            .p_sample_mask = null,
            .alpha_to_coverage_enable = .false,
            .alpha_to_one_enable = .false,
        };

        const pcbas = vk.PipelineColorBlendAttachmentState{
            .color_write_mask = .{ .r_bit = true, .g_bit = true, .b_bit = true, .a_bit = true },
            .blend_enable = .false,
            .src_color_blend_factor = .one,
            .dst_color_blend_factor = .one,
            .color_blend_op = .add,
            .src_alpha_blend_factor = .one,
            .dst_alpha_blend_factor = .zero,
            .alpha_blend_op = .add,
        };

        const pcbsci = vk.PipelineColorBlendStateCreateInfo{
            .logic_op_enable = .false,
            .logic_op = .copy,
            .attachment_count = 1,
            .p_attachments = @ptrCast(&pcbas),
            .blend_constants = [_]f32{ 0.0, 0.0, 0.0, 0.0 },
        };

        const layout = try gc.dev.createPipelineLayout(&vk.PipelineLayoutCreateInfo{
            .set_layout_count = 0,
            .p_set_layouts = null,
            .push_constant_range_count = 0,
            .p_push_constant_ranges = null,
        }, null);

        const dynamic_state = [_]vk.DynamicState{ .viewport, .scissor };
        const pdsci = vk.PipelineDynamicStateCreateInfo{
            .dynamic_state_count = @intCast(dynamic_state.len),
            .p_dynamic_states = @ptrCast(&dynamic_state),
        };

        const gpci = vk.GraphicsPipelineCreateInfo{
            .stage_count = @intCast(pssci.len),
            .p_stages = @ptrCast(&pssci),
            .p_vertex_input_state = &pvisci,
            .p_input_assembly_state = &piasci,
            .p_viewport_state = &pvsci,
            .p_rasterization_state = &prsci,
            .p_multisample_state = &pmsci,
            .p_depth_stencil_state = null,
            .p_color_blend_state = &pcbsci,
            .p_dynamic_state = &pdsci,
            .layout = layout,
            .render_pass = render_pass,
            .subpass = 0,
            .base_pipeline_handle = .null_handle,
            .base_pipeline_index = -1,
        };

        var pipeline: vk.Pipeline = undefined;
        _ = try gc.dev.createGraphicsPipelines(.null_handle, 1, @ptrCast(&gpci), null, @ptrCast(&pipeline));

        return Self{
            .render_pass = render_pass,
            .layout = layout,
            .handle = pipeline,
        };
    }

    pub fn deinit(self: Self, gc: *const GraphicsContext) void {
        gc.dev.destroyPipeline(self.handle, null);
        gc.dev.destroyPipelineLayout(self.layout, null);
        gc.dev.destroyRenderPass(self.render_pass, null);
    }
};
