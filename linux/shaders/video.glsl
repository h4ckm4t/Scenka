#version 300 es
precision highp float;
// A video frame (NV12: brightness and colour in separate textures) on the screen.
uniform sampler2D u_luma;
uniform sampler2D u_chroma;
uniform vec2 u_size;       // target size in pixels
uniform vec2 u_scale;      // which part of the frame is visible
uniform vec2 u_offset;
uniform mat3 u_matrix;     // YCbCr to RGB
uniform vec3 u_black;      // subtracted before the matrix
out vec4 fragColor;

void main() {
    vec2 position = vec2(gl_FragCoord.x, u_size.y - gl_FragCoord.y) / u_size;
    vec2 uv = position * u_scale + u_offset;
    // Outside the frame: the blurred background drawn before shows through.
    if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) { discard; }
    vec3 yuv = vec3(texture(u_luma, uv).r, texture(u_chroma, uv).rg) - u_black;
    fragColor = vec4(clamp(u_matrix * yuv, 0.0, 1.0), 1.0);
}
