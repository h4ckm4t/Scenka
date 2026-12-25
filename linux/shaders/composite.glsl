#version 300 es
precision highp float;
// Adds the blurred picture on top of the scene (glow).
uniform sampler2D u_source;
uniform vec2 u_size;
uniform float u_strength;
out vec4 fragColor;
void main() { fragColor = vec4(texture(u_source, gl_FragCoord.xy / u_size).rgb * u_strength, 0.0); }
