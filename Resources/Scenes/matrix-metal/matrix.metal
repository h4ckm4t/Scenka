// Matrix: native code rain for Scenka.
//
// As in the film, the glyphs stay in place and "light" flows down the
// columns: each column has a few drops with their own speed and trail length.
// Parameters come from scene.json (same order) and are available as PARAM_<key>.
// Uniforms, scenka_hash12 and the vertex shader come from the prelude (MetalSceneRenderer).

fragment float4 scene_main(VSOut in [[stage_in]],
                           constant Uniforms& u [[buffer(0)]],
                           texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge);

    // Grid of glyph cells (glyph size given in screen points).
    float cellH = max(4.0, PARAM_glyphSize.x * u.pxPerPt);
    float cellW = cellH * u.cellAspect;
    float2 cellF = in.position.xy / float2(cellW, cellH);
    float2 cell = floor(cellF);
    float2 local = cellF - cell;
    float rows = u.resolution.y / cellH;
    float t = u.time;

    // Light: drops in the column, each with its own speed and length.
    float bright = 0.0;
    float head = 0.0;
    int drops = int(clamp(PARAM_density.x, 1.0, 4.0));
    for (int k = 0; k < 4; k++) {
        if (k >= drops) { break; }
        float fk = float(k) * 7.31;
        float r1 = scenka_hash12(float2(cell.x, fk + 1.0));
        float r2 = scenka_hash12(float2(cell.x, fk + 2.0));
        float r3 = scenka_hash12(float2(cell.x, fk + 3.0));
        float speed = mix(4.0, 12.0, r1) * PARAM_fallSpeed.x;          // rows per second
        float len = PARAM_trailLength.x * mix(0.45, 1.35, r2);          // rows
        float period = rows + len + rows * mix(0.15, 1.3, r3);          // includes the gap between drops
        float headPos = fmod(t * speed + r3 * 911.0, period);
        float d = headPos - cell.y;                                     // > 0: cell above the head (in the trail)
        if (d >= 0.0 && d < len) {
            float v = 1.0 - d / len;
            bright = max(bright, pow(v, 1.6));
            if (d < 1.0) { head = 1.0; }
        }
    }

    // A cell's glyph changes now and then; under the head, more often.
    float rc = scenka_hash12(cell * 1.37 + 11.0);
    float cycle = PARAM_cycleSpeed.x * mix(0.2, 1.4, rc) * (1.0 + head * 5.0);
    float phase = floor(t * cycle + rc * 37.0);
    float g = floor(scenka_hash12(cell + float2(phase * 0.618, phase * 1.618 + 3.0)) * u.glyphCount);
    g = min(g, u.glyphCount - 1.0);
    float2 grid = u.atlasGrid;
    float2 slot = float2(fmod(g, grid.x), floor(g / grid.x));
    float2 uv = (slot + local) / grid;
    float lod = max(0.0, log2(u.atlasCellPx / cellH));
    float glyph = atlas.sample(smp, uv, level(lod)).r;

    // Colour: trail in the scene colour, near-white head, faint still glyphs behind.
    float column = mix(0.55, 1.0, scenka_hash12(float2(cell.x, 91.0)));
    float ambient = PARAM_ambient.x * scenka_hash12(cell * 0.73 + 5.0);
    float lum = max(bright * column, ambient);
    float3 color = PARAM_color.rgb * lum * glyph;
    color = mix(color, PARAM_headColor.rgb * glyph, head * column);
    return float4(color, 1.0);
}
