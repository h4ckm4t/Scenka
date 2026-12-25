// Soft Motion: the scene of Resources/Scenes/soft-motion/soft-motion.metal in GLSL.
//
// Port of the "Soft Motion" pack from Wallnetic (MIT, (c) 2024–2026 Fatih Kan):
// two soft lights circling over a dark background, mixed in linear light.

vec3 toLinear(vec3 c) {
    return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, vec3(lessThanEqual(c, vec3(0.04045))));
}

vec3 toSRGB(vec3 c) {
    c = max(c, vec3(0.0));
    return mix(1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, c * 12.92, vec3(lessThanEqual(c, vec3(0.0031308))));
}

void main() {
    // The original 1280×720 frame, scaled to cover the screen (y up, as in Core Image).
    vec2 position = scenka_position();
    vec2 res = u_resolution;
    float scale = max(res.x / 1280.0, res.y / 720.0);
    vec2 q = (position - res * 0.5) / scale;
    q = vec2(640.0 + q.x, 360.0 - q.y);

    float phase = u_time / max(1.0, PARAM_period.x) * 6.2831853;
    vec3 color = toLinear(PARAM_background.rgb);
    for (int i = 0; i < 2; i++) {
        float angle = phase + float(i) * 3.14159265;
        vec2 center = vec2(640.0 + PARAM_orbitX.x * cos(angle), 360.0 + PARAM_orbitY.x * sin(angle));
        float t = clamp((length(q - center) - 15.0) / max(1.0, PARAM_radius.x - 15.0), 0.0, 1.0);
        vec3 light = toLinear(i == 0 ? PARAM_color1.rgb : PARAM_color2.rgb);
        // Smooth falloff: the linear ramp of the original leaves a visible rim.
        float alpha = (i == 0 ? PARAM_alpha1.x : PARAM_alpha2.x) * (1.0 - smoothstep(0.0, 1.0, t));
        color = light * alpha + color * (1.0 - alpha);
    }

    // The cursor over the desktop carries a third, smaller and paler light.
    if (u_presence > 0.001) {
        vec2 m = (scenka_mouse_px() - res * 0.5) / scale;
        m = vec2(640.0 + m.x, 360.0 - m.y);
        float t = clamp((length(q - m) - 10.0) / max(1.0, PARAM_radius.x * 0.55), 0.0, 1.0);
        vec3 tint = mix(PARAM_color1.rgb, PARAM_color2.rgb, 0.5 + 0.5 * sin(u_time * 0.3));
        vec3 light = toLinear(mix(tint, vec3(1.0), 0.3));
        float alpha = 0.5 * u_presence * (1.0 - smoothstep(0.0, 1.0, t));
        color = light * alpha + color * (1.0 - alpha);
    }

    // A little noise against banding in large smooth gradients.
    float noise = scenka_hash12(position + fract(u_time * 0.37) * 517.0) - 0.5;
    fragColor = vec4(toSRGB(color) + noise / 255.0, 1.0);
}
