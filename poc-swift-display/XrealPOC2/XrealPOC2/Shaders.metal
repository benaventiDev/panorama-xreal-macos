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
                              constant float2 *uvs [[buffer(2)]]) {
    VertexOut out;
    out.position = mvp * positions[vid];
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
