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

fragment float4 fragmentShader(VertexOut in [[stage_in]],
                               texture2d<float> tex [[texture(0)]],
                               sampler texSampler [[sampler(0)]]) {
    return tex.sample(texSampler, in.uv);
}
