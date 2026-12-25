// Matrix: the code rain of Resources/Scenes/matrix-metal/matrix.metal in GLSL.
// Keep the two in step: same formulas, same parameters, same picture.
//
// As in the film, the glyphs stay in place and "light" flows down the
// columns: each column has a few drops with their own speed and trail length.

void main() {
    vec2 position = scenka_position();

    // Grid of glyph cells (glyph size given in screen points).
    float cellH = max(4.0, PARAM_glyphSize.x * u_pxPerPt);
    float cellW = cellH * u_cellAspect;
    vec2 cellF = position / vec2(cellW, cellH);
    vec2 cell = floor(cellF);
    vec2 local = cellF - cell;
    float rows = u_resolution.y / cellH;
    float t = u_time;

    // The cursor over the desktop: under it the rain goes dark, around it still
    // glyphs wake up and flicker.
    float near = 0.0;
    float hole = 1.0;
    if (u_presence > 0.001) {
        vec2 m = scenka_mouse_px();
        float reach = 170.0 * u_pxPerPt;
        float q = length((cell + 0.5) * vec2(cellW, cellH) - m) / reach;
        if (q < 1.0) {
            float w = 1.0 - q * q;
            near = w * w * u_presence;
        }
        float qp = length(position - m) / reach;
        hole = 1.0 - 0.75 * u_presence * (1.0 - smoothstep(0.12, 0.42, qp));
    }

    // Light: drops in the column, each with its own speed and length.
    float bright = 0.0;
    float head = 0.0;
    int drops = int(clamp(PARAM_density.x, 1.0, 4.0));
    for (int k = 0; k < 4; k++) {
        if (k >= drops) { break; }
        float fk = float(k) * 7.31;
        float r1 = scenka_hash12(vec2(cell.x, fk + 1.0));
        float r2 = scenka_hash12(vec2(cell.x, fk + 2.0));
        float r3 = scenka_hash12(vec2(cell.x, fk + 3.0));
        float speed = mix(4.0, 12.0, r1) * PARAM_fallSpeed.x;          // rows per second
        float len = PARAM_trailLength.x * mix(0.45, 1.35, r2);         // rows
        float period = rows + len + rows * mix(0.15, 1.3, r3);         // includes the gap between drops
        float headPos = mod(t * speed + r3 * 911.0, period);
        float d = headPos - cell.y;                                    // > 0: cell above the head (in the trail)
        if (d >= 0.0 && d < len) {
            float v = 1.0 - d / len;
            bright = max(bright, pow(v, 1.6));
            if (d < 1.0) { head = 1.0; }
        }
    }

    // A cell's glyph changes now and then; under the head, more often.
    float rc = scenka_hash12(cell * 1.37 + 11.0);
    float cycle = PARAM_cycleSpeed.x * mix(0.2, 1.4, rc) * (1.0 + head * 5.0 + near * 6.0);
    float phase = floor(t * cycle + rc * 37.0);
    float g = floor(scenka_hash12(cell + vec2(phase * 0.618, phase * 1.618 + 3.0)) * u_glyphCount);
    g = min(g, u_glyphCount - 1.0);
    vec2 slot = vec2(mod(g, u_atlasGrid.x), floor(g / u_atlasGrid.x));
    vec2 uv = (slot + local) / u_atlasGrid;
    float lod = max(0.0, log2(u_atlasCellPx / cellH));
    float glyph = textureLod(u_atlas, uv, lod).r;

    // Colour: trail in the scene colour, near-white head, faint still glyphs behind.
    float column = mix(0.55, 1.0, scenka_hash12(vec2(cell.x, 91.0)));
    float ambient = PARAM_ambient.x * scenka_hash12(cell * 0.73 + 5.0);
    float lum = max(bright * column, ambient);
    lum = max(lum, near * mix(0.25, 0.9, scenka_hash12(cell * 0.31 + floor(t * 4.0 + rc * 7.0))));
    vec3 color = PARAM_color.rgb * lum * glyph;
    color = mix(color, PARAM_headColor.rgb * glyph, max(head * column, near * near * 0.5 * lum));
    fragColor = vec4(color * hole, 1.0);
}
