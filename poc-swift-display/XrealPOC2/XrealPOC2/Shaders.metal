//
//  Shaders.metal
//  XrealPOC2
//

#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut vertexShader(uint vid [[vertex_id]],
                              constant float4 *positions [[buffer(0)]],
                              constant float4x4 &mvp [[buffer(1)]],
                              constant float2 *uvs [[buffer(2)]],
                              constant float2 &curve [[buffer(3)]]) {
    VertexOut out;
    float4 p = positions[vid];
    // POC 4J-3e — curved monitor. `curve` selects the local axis to bend
    // (x = width, y = height; the other component is 0). A parabolic bulge in
    // LOCAL z pulls the panel's edges toward the eye (concave cylinder); the
    // bend MAGNITUDE rides in the model matrix's Z scale (see Renderer), so a
    // flat monitor passes curve=(0,0) → z stays 0 → identical to the old quad.
    p.z += curve.x * (p.x * p.x) + curve.y * (p.y * p.y);
    out.position = mvp * p;
    out.uv = uvs[vid];
    return out;
}

// POC 4J-2 — `tint` multiplies the sampled color. (1,1,1,1) for normal
// content; the selection-highlight border draws a 1×1 white texture tinted
// with the highlight color, so the same pipeline paints both.
fragment float4 fragmentShader(VertexOut in [[stage_in]],
                               texture2d<float> tex [[texture(0)]],
                               sampler texSampler [[sampler(0)]],
                               constant float4 &tint [[buffer(0)]]) {
    return tex.sample(texSampler, in.uv) * tint;
}
