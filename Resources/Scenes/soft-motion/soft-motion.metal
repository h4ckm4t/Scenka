// Soft Motion: two soft lights circling over a dark background.
//
// Port of the "Soft Motion" pack from Wallnetic (MIT, (c) 2024–2026 Fatih Kan):
// the same two radial gradients on an ellipse, drawn live, so the picture
// stays sharp at any resolution and the speed can be changed. As in Core
// Image, the gradients are mixed in linear light.

static float3 toLinear(float3 c) {
    return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
}

static float3 toSRGB(float3 c) {
    c = max(c, 0.0);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

fragment float4 scene_main(VSOut in [[stage_in]],
                           constant Uniforms& u [[buffer(0)]],
                           texture2d<float> atlas [[texture(0)]]) {
    // The original 1280×720 frame, scaled to cover the screen (y up, as in Core Image).
    float2 res = u.resolution;
    float scale = max(res.x / 1280.0, res.y / 720.0);
    float2 q = (in.position.xy - res * 0.5) / scale;
    q = float2(640.0 + q.x, 360.0 - q.y);

    float phase = u.time / max(1.0, PARAM_period.x) * 6.2831853;
    float3 color = toLinear(PARAM_background.rgb);
    for (int i = 0; i < 2; i++) {
        float angle = phase + float(i) * 3.14159265;
        float2 center = float2(640.0 + PARAM_orbitX.x * cos(angle), 360.0 + PARAM_orbitY.x * sin(angle));
        float t = clamp((length(q - center) - 15.0) / max(1.0, PARAM_radius.x - 15.0), 0.0, 1.0);
        float3 light = toLinear(i == 0 ? PARAM_color1.rgb : PARAM_color2.rgb);
        // Smooth falloff: the linear ramp of the original leaves a visible rim.
        float alpha = (i == 0 ? PARAM_alpha1.x : PARAM_alpha2.x) * (1.0 - smoothstep(0.0, 1.0, t));
        color = light * alpha + color * (1.0 - alpha);
    }

    // The cursor over the desktop carries a third, smaller and paler light in a
    // colour between the other two.
    float presence = u.pointer.x;
    if (presence > 0.001) {
        float2 m = (scenka_mouse_px(u) - res * 0.5) / scale;
        m = float2(640.0 + m.x, 360.0 - m.y);
        float t = clamp((length(q - m) - 10.0) / max(1.0, PARAM_radius.x * 0.55), 0.0, 1.0);
        float3 tint = mix(PARAM_color1.rgb, PARAM_color2.rgb, 0.5 + 0.5 * sin(u.time * 0.3));
        float3 light = toLinear(mix(tint, float3(1.0), 0.3));
        float alpha = 0.5 * presence * (1.0 - smoothstep(0.0, 1.0, t));
        color = light * alpha + color * (1.0 - alpha);
    }

    // A little noise against banding in large smooth gradients.
    float noise = scenka_hash12(in.position.xy + fract(u.time * 0.37) * 517.0) - 0.5;
    return float4(toSRGB(color) + noise / 255.0, 1.0);
}
