#include <metal_stdlib>
#include "../../MeshShaderTypes/include/MeshShaderTypes.h"
using namespace metal;

// The Measure tool (DESIGN.md §8.7): lines (the measurement, its X/Y/Z legs, the angle's arc, the
// live line to the pointer), points (picked, and the target under the pointer) and labels, drawn
// over everything (no depth test) at a fixed size on screen, in the same pass as the scene. The
// pick image is left alone (its write mask is empty), so they're never picked themselves.

struct MeasureFragment {
    float4 position [[position]];
    float2 local;              // points: position in the dot, -1…1; label: texture coordinates
    float along;               // lines: pixels along the line, for dashes
    float dash [[flat]];       // lines: dash length in pixels (0: solid)
    float4 color [[flat]];
    float4 ring [[flat]];
};

static float4 hidden() { return float4(0, 0, -2, 1); }

/// A line per instance, a quad its half width each side, with square ends.
vertex MeasureFragment measure_line_vertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                                           const device MVMeasureLine *lines [[buffer(MVBufferHighlightList)]],
                                           constant MVMeasureUniforms &m [[buffer(MVBufferHighlight)]],
                                           constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    MVMeasureLine line = lines[instance];
    float4 a = frame.viewProjection * float4(line.a.xyz, 1);
    float4 b = frame.viewProjection * float4(line.b.xyz, 1);
    MeasureFragment out;
    out.local = 0;
    out.color = line.color;
    out.ring = 0;
    out.dash = line.b.w * m.size;
    out.along = 0;
    if (a.w <= 0 || b.w <= 0) {
        out.position = hidden();
        return out;
    }
    float2 halfSize = frame.lines.zw * 0.5;
    float2 sa = a.xy / a.w * halfSize, sb = b.xy / b.w * halfSize;
    float2 along = sb - sa;
    float length = metal::length(along);
    float2 direction = length > 1e-6 ? along / length : float2(1, 0);
    float2 normal = float2(-direction.y, direction.x);
    const int2 corners[4] = { int2(0, -1), int2(0, 1), int2(1, -1), int2(1, 1) };
    int2 corner = corners[vertexID];
    float width = line.a.w * m.size;
    float2 s = (corner.x == 0 ? sa : sb) + (normal * float(corner.y) + direction * float(corner.x * 2 - 1)) * width;
    out.along = dot(s - sa, direction);
    out.position = float4(s / halfSize, 0.5, 1);
    return out;
}

/// A round dot per instance, its radius in points.
vertex MeasureFragment measure_point_vertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                                            const device MVMeasurePoint *points [[buffer(MVBufferHighlightList)]],
                                            constant MVMeasureUniforms &m [[buffer(MVBufferHighlight)]],
                                            constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    MVMeasurePoint point = points[instance];
    float4 p = frame.viewProjection * float4(point.position.xyz, 1);
    const float2 corners[4] = { float2(-1, -1), float2(-1, 1), float2(1, -1), float2(1, 1) };
    MeasureFragment out;
    out.local = corners[vertexID];
    out.color = point.color;
    out.ring = point.ring;
    out.along = 0;
    out.dash = 0;
    if (p.w <= 0) {
        out.position = hidden();
        return out;
    }
    float2 halfSize = frame.lines.zw * 0.5;
    out.position = float4(p.xy / p.w + out.local * point.position.w * m.size / halfSize, 0.5, 1);
    return out;
}

/// The label: a rectangle of `m.label.xy` pixels centered `m.label.zw` from the anchor's image.
vertex MeasureFragment measure_label_vertex(uint vertexID [[vertex_id]],
                                            constant MVMeasureUniforms &m [[buffer(MVBufferHighlight)]],
                                            constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    float4 p = frame.viewProjection * float4(m.anchor.xyz, 1);
    const float2 corners[4] = { float2(0, 1), float2(0, 0), float2(1, 1), float2(1, 0) };
    float2 corner = corners[vertexID];
    MeasureFragment out;
    out.local = float2(corner.x, 1 - corner.y);
    out.color = m.color;
    out.ring = 0;
    out.along = 0;
    out.dash = 0;
    if (p.w <= 0) {
        out.position = hidden();
        return out;
    }
    float2 halfSize = frame.lines.zw * 0.5;
    // Whole pixels, so the text stays sharp.
    float2 center = floor(p.xy / p.w * halfSize + m.label.zw + 0.5);
    float2 s = center + (corner - 0.5) * m.label.xy;
    out.position = float4(s / halfSize, 0.5, 1);
    return out;
}

fragment float4 measure_line_fragment(MeasureFragment in [[stage_in]]) {
    if (in.dash > 0 && fmod(max(in.along, 0.0), 2 * in.dash) > in.dash) discard_fragment();
    return in.color;
}

fragment float4 measure_point_fragment(MeasureFragment in [[stage_in]]) {
    float r = length(in.local);
    if (r > 1) discard_fragment();
    // A ring keeps the dot visible on any color; a hollow one marks a target.
    return r > in.ring.a ? float4(in.ring.rgb, 1) : in.color;
}

/// White text (its coverage in the texture) on a rounded rectangle of the label's color.
fragment float4 measure_label_fragment(MeasureFragment in [[stage_in]],
                                       texture2d<float> text [[texture(0)]],
                                       constant MVMeasureUniforms &m [[buffer(MVBufferHighlight)]]) {
    constexpr sampler linear(filter::linear, address::clamp_to_edge);
    float2 size = m.label.xy;
    float2 q = abs(in.local - 0.5) * size; // pixels from the center
    float radius = min(size.y * 0.5, m.size);
    float2 corner = q - (size * 0.5 - radius);
    float outside = length(max(corner, 0.0)) - radius; // < 0 inside the rounded rectangle
    float shape = saturate(0.5 - outside);
    if (shape <= 0) discard_fragment();
    float coverage = text.sample(linear, in.local).r;
    float3 color = mix(m.color.rgb, float3(1), coverage);
    float alpha = shape * mix(m.color.a, 1.0, coverage);
    return float4(color * alpha, alpha); // premultiplied
}
