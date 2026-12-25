// Code put before every scene shader: the uniforms and handy functions.
// The counterpart of MetalShaderPrelude in the macOS app; the scenes use the
// same scene.json, whose parameters are available as PARAM_<key>. The version
// line and the PARAM_ defines are added in render.rs.
precision highp float;
precision highp int;

uniform float u_time;         // seconds since the scene started (pauses excluded)
uniform float u_pxPerPt;      // pixels of the current pass per logical screen point
uniform float u_glyphCount;
uniform vec2 u_resolution;    // pass size in pixels
uniform vec2 u_atlasGrid;     // columns and rows in the glyph atlas
uniform vec2 u_mouse;         // cursor, 0..1 of the pass, origin top left
uniform float u_presence;     // how much the cursor counts, 0..1
uniform float u_cellAspect;
uniform float u_atlasCellPx;
uniform vec4 u_params[16];
uniform sampler2D u_atlas;
out vec4 fragColor;

// Pixel position with the origin at the top left, as on macOS.
vec2 scenka_position() { return vec2(gl_FragCoord.x, u_resolution.y - gl_FragCoord.y); }
vec2 scenka_mouse_px() { return u_mouse * u_resolution; }

float scenka_hash12(vec2 p) {
    vec3 p3 = fract(p.xyx * 0.1031);
    p3 += dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}
