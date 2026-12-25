#version 300 es
precision highp float;
// One direction of a Gaussian blur; two taps at a time through linear filtering.
uniform sampler2D u_source;
uniform vec2 u_step;     // one texel along the blur direction, in uv
uniform vec2 u_size;     // target size in pixels
uniform float u_sigma;   // in pixels of the target
out vec4 fragColor;

void main() {
    vec2 uv = gl_FragCoord.xy / u_size;
    float k = -0.5 / (u_sigma * u_sigma);
    vec3 sum = texture(u_source, uv).rgb;
    float total = 1.0;
    int radius = int(ceil(u_sigma * 3.0));
    for (int i = 1; i <= radius && i < 64; i += 2) {
        float a = float(i), b = a + 1.0;
        float wa = exp(k * a * a), wb = exp(k * b * b);
        float w = wa + wb;
        vec2 offset = u_step * (a * wa + b * wb) / w;
        sum += (texture(u_source, uv + offset).rgb + texture(u_source, uv - offset).rgb) * w;
        total += 2.0 * w;
    }
    fragColor = vec4(sum / total, 1.0);
}
