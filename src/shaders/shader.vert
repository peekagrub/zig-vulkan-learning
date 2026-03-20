#version 450

layout(binding = 0) uniform UniforBufferObject {
    mat4 model;
    mat4 view;
    mat4 proj;
} a_uniform;

layout(location = 0) in vec2 a_pos;
layout(location = 1) in vec3 a_color;

layout(location = 0) out vec3 v_color;

void main() {
    gl_Position = a_uniform.proj * a_uniform.view * a_uniform.model * vec4(a_pos, 0.0, 1.0);
    v_color = a_color;
}
