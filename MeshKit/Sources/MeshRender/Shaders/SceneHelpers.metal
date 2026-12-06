#include <metal_stdlib>
#include "../../MeshShaderTypes/include/MeshShaderTypes.h"
using namespace metal;

// Scene helpers (DESIGN.md §8.3): grid walls, box edges, the labelled axes, the origin marker and
// the axis indicator. Their geometry is built once per model; which walls and edges show, where
// labels go and how many fit are chosen here from the camera, so a frame costs only its draws.
// None of them writes the pick image (their pipelines mask it), and none is clipped by the Section plane.

struct HelperFragment {
    float4 position [[position]];
    float4 color;
    float2 uv;
};

constant float3 axisColors[3] = { float3(0.80, 0.06, 0.05), float3(0.10, 0.55, 0.08), float3(0.06, 0.20, 0.90) };

/// Pixels from the drawable's center (y up), and w (≤ 0: behind the eye).
static float3 toScreen(float3 p, MVHelperFrame frame) {
    float4 c = frame.viewProjection * float4(p, 1);
    return float3(c.xy / c.w * frame.size * 0.5, c.w);
}

static float4 clipOfPixels(float2 pixels, constant MVHelperFrame &frame) {
    return float4(pixels / (frame.size * 0.5), 0.5, 1);
}

static float4 hiddenVertex() { return float4(0, 0, -2, 1); }

static float3 towardViewer(float3 p, MVHelperFrame frame) {
    return frame.eye.w > 0.5 ? normalize(frame.eye.xyz - p) : frame.toward.xyz;
}

/// A screen-space quad along a and b (clip space), `halfWidth` pixels each side, in strip order.
static float4 lineCorner(float4 a, float4 b, uint vertexID, float halfWidth, constant MVHelperFrame &frame) {
    float2 halfSize = frame.size * 0.5;
    float2 sa = a.xy / a.w * halfSize, sb = b.xy / b.w * halfSize;
    float2 along = sb - sa;
    float2 direction = length(along) > 1e-6 ? normalize(along) : float2(1, 0);
    float2 normal = float2(-direction.y, direction.x);
    const int2 corners[4] = { int2(0, -1), int2(0, 1), int2(1, -1), int2(1, 1) };
    int2 corner = corners[vertexID];
    float4 p = corner.x == 0 ? a : b;
    p.xy += (normal * float(corner.y) + direction * float(corner.x * 2 - 1)) * halfWidth / halfSize * p.w;
    return p;
}

/// The edge of the box that carries an axis's ticks, chosen on the CPU from the last frame's choice
/// (`AxisPlacement`, in `frame.placement`): an outline edge, on the wall that faces the viewer most.
struct AxisEdge {
    float3 low, high;        // model space
    float2 a, b;             // pixels
    float2 outward;          // unit, away from the box on screen
    float opacity;           // fades out as the axis turns toward the viewer
    uint index;              // 0–3: bit 0 the next axis's side, bit 1 the one after's; 4: none
};

static AxisEdge axisEdge(uint axis, MVHelperModel model, MVHelperFrame frame) {
    uint b = (axis + 1) % 3, c = (axis + 2) % 3;
    float3 lo = model.low.xyz, hi = model.high.xyz;
    float3 center = (lo + hi) * 0.5;
    float2 centerOnScreen = toScreen(center, frame).xy;
    AxisEdge edge;
    edge.opacity = 0;
    edge.index = (frame.placement >> (4 + 2 * axis)) & 3;
    edge.low = center;
    edge.low[b] = (edge.index & 1) ? hi[b] : lo[b];
    edge.low[c] = (edge.index & 2) ? hi[c] : lo[c];
    edge.high = edge.low;
    edge.low[axis] = lo[axis];
    edge.high[axis] = hi[axis];
    float3 sa = toScreen(edge.low, frame), sb = toScreen(edge.high, frame);
    if (sa.z <= 0 || sb.z <= 0) {
        edge.index = 4;
        return edge;
    }
    edge.a = sa.xy;
    edge.b = sb.xy;
    float2 along = sb.xy - sa.xy;
    float2 direction = length(along) > 1e-3 ? normalize(along) : float2(1, 0);
    float2 outward = float2(-direction.y, direction.x);
    float2 fromCenter = (sa.xy + sb.xy) * 0.5 - centerOnScreen;
    if (length(fromCenter) < 1) fromCenter = float2(-0.3, -1);
    edge.outward = dot(outward, fromCenter) < 0 ? -outward : outward;
    float3 unit = 0;
    unit[axis] = 1;
    float sine = length(cross(unit, towardViewer(center, frame)));
    edge.opacity = smoothstep(0.05, 0.2, sine);
    return edge;
}

/// Tests (AxisPlacementTests): each frame's edge per axis as the shader reads it (`AxisEdge.index`; 4 when hidden).
kernel void helper_axis_edges(constant MVHelperModel &model [[buffer(MVHelperBufferModel)]],
                              const device MVHelperFrame *frames [[buffer(MVHelperBufferFrame)]],
                              device uint *chosen [[buffer(MVHelperBufferSegments)]],
                              uint i [[thread_position_in_grid]]) {
    for (uint axis = 0; axis < 3; axis++) {
        AxisEdge edge = axisEdge(axis, model, frames[i]);
        chosen[i * 3 + axis] = edge.opacity > 0 ? edge.index : 4;
    }
}

static float3 onEdge(AxisEdge edge, uint axis, float coordinate) {
    float3 p = edge.low;
    p[axis] = coordinate;
    return p;
}

// MARK: - Lines

/// Grid lines (on the walls of the back corner, `AxisPlacement`; in 2D, the plane's) and box edges,
/// depth tested or not by the draw.
vertex HelperFragment helper_segment_vertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                                            constant MVHelperModel &model [[buffer(MVHelperBufferModel)]],
                                            constant MVHelperFrame &frame [[buffer(MVHelperBufferFrame)]],
                                            const device MVHelperSegment *segments [[buffer(MVHelperBufferSegments)]],
                                            constant MVHelperDraw &draw [[buffer(MVHelperBufferDraw)]]) {
    MVHelperSegment segment = segments[instance];
    HelperFragment out;
    out.color = draw.color;
    out.uv = 0;
    int wall = int(segment.a.w);
    if (wall >= 0 && model.axes.y == 0) {
        uint axis = uint(wall) / 2;
        float3 normal = 0, center = (model.low.xyz + model.high.xyz) * 0.5;
        normal[axis] = (wall & 1) ? 1 : -1;
        center[axis] = (wall & 1) ? model.high[axis] : model.low[axis];
        // Only the back corner's walls, and not while nearly edge-on.
        bool back = (wall & 1) == ((frame.placement >> axis) & 1);
        if (!back || dot(normal, towardViewer(center, frame)) > -0.02) {
            out.position = hiddenVertex();
            return out;
        }
    }
    float4 a = frame.viewProjection * float4(segment.a.xyz, 1);
    float4 b = frame.viewProjection * float4(segment.b.xyz, 1);
    if (a.w <= 0 || b.w <= 0) {
        out.position = hiddenVertex();
        return out;
    }
    out.position = lineCorner(a, b, vertexID, draw.halfWidth, frame);
    return out;
}

/// The three axis lines, each on its chosen edge.
vertex HelperFragment helper_axis_vertex(uint vertexID [[vertex_id]], uint axis [[instance_id]],
                                         constant MVHelperModel &model [[buffer(MVHelperBufferModel)]],
                                         constant MVHelperFrame &frame [[buffer(MVHelperBufferFrame)]],
                                         constant MVHelperDraw &draw [[buffer(MVHelperBufferDraw)]]) {
    HelperFragment out;
    out.uv = 0;
    AxisEdge edge = axisEdge(axis, model, frame);
    out.color = float4(draw.color.rgb, draw.color.a * edge.opacity);
    if ((model.axes.x & (1u << axis)) == 0 || edge.opacity <= 0) {
        out.position = hiddenVertex();
        return out;
    }
    out.position = lineCorner(clipOfPixels(edge.a, frame), clipOfPixels(edge.b, frame), vertexID, draw.halfWidth, frame);
    return out;
}

/// A tick mark per tick label, pointing out from its axis's edge.
vertex HelperFragment helper_tick_vertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                                         constant MVHelperModel &model [[buffer(MVHelperBufferModel)]],
                                         constant MVHelperFrame &frame [[buffer(MVHelperBufferFrame)]],
                                         const device MVHelperLabel *labels [[buffer(MVHelperBufferLabels)]],
                                         constant MVHelperDraw &draw [[buffer(MVHelperBufferDraw)]]) {
    MVHelperLabel label = labels[instance];
    HelperFragment out;
    out.uv = 0;
    AxisEdge edge = axisEdge(label.axis, model, frame);
    out.color = float4(draw.color.rgb, draw.color.a * edge.opacity);
    if (edge.opacity <= 0) {
        out.position = hiddenVertex();
        return out;
    }
    float3 s = toScreen(onEdge(edge, label.axis, label.coordinate), frame);
    float2 end = s.xy + edge.outward * 5 * frame.pixelsPerPoint;
    out.position = lineCorner(clipOfPixels(s.xy, frame), clipOfPixels(end, frame), vertexID, draw.halfWidth, frame);
    return out;
}

/// Three short lines along +X, +Y, +Z in the axes' colors: at the file's origin (mode 0), or in the
/// view's corner (mode 1, the axis indicator). Axes not drawn (2D: the plane's normal) are skipped.
vertex HelperFragment helper_marker_vertex(uint vertexID [[vertex_id]], uint axis [[instance_id]],
                                           constant MVHelperModel &model [[buffer(MVHelperBufferModel)]],
                                           constant MVHelperFrame &frame [[buffer(MVHelperBufferFrame)]],
                                           constant MVHelperDraw &draw [[buffer(MVHelperBufferDraw)]]) {
    HelperFragment out;
    out.uv = 0;
    out.color = float4(axisColors[axis], draw.color.a);
    float2 center;
    if (draw.mode == 0) {
        float3 s = toScreen(model.origin.xyz, frame);
        if (s.z <= 0) {
            out.position = hiddenVertex();
            return out;
        }
        center = s.xy;
    } else {
        center = frame.indicator;
    }
    float2 direction = float2(frame.right[axis], frame.up[axis]);
    if ((model.axes.x & (1u << axis)) == 0) {
        out.position = hiddenVertex();
        return out;
    }
    float length = (draw.mode == 0 ? 18 : 30) * frame.pixelsPerPoint;
    out.position = lineCorner(clipOfPixels(center, frame), clipOfPixels(center + direction * length, frame),
                              vertexID, draw.halfWidth, frame);
    return out;
}

fragment float4 helper_line_fragment(HelperFragment in [[stage_in]]) {
    return in.color;
}

// MARK: - Labels

/// A tick label at the end of its axis, where another axis's edge ends at the same point on screen
/// with a tick label there too: the higher axis's label moves out along its own outward direction
/// until the two (the other at its widest) no longer overlap.
static float2 cornerPush(MVHelperLabel label, AxisEdge edge, float2 at, float2 center, float2 size,
                         constant MVHelperModel &model, constant MVHelperFrame &frame) {
    float ppp = frame.pixelsPerPoint, gap = 3 * ppp, tick = 5 * ppp;
    float span = max(model.high[label.axis] - model.low[label.axis], 1e-30);
    bool atLow = abs(label.coordinate - model.low[label.axis]) <= 1e-5 * span;
    bool atHigh = abs(label.coordinate - model.high[label.axis]) <= 1e-5 * span;
    if (!atLow && !atHigh) return 0;
    float push = 0;
    for (uint other = 0; other < label.axis; other++) {
        if ((model.axes.x & (1u << other)) == 0) continue;
        AxisEdge o = axisEdge(other, model, frame);
        if (o.opacity <= 0) continue;
        uint side;
        if (distance(o.a, at) < 1) side = 0;
        else if (distance(o.b, at) < 1) side = 1;
        else continue;
        if ((model.axes.z & (1u << (other * 2 + side))) == 0) continue;
        float2 otherSize = float2(model.labelWidth[other], model.labelWidth.w) * ppp;
        float2 otherCenter = at + o.outward * (tick + gap + 0.5 * otherSize.x * abs(o.outward.x) + 0.5 * otherSize.y * abs(o.outward.y));
        float2 needed = (size + otherSize) * 0.5 + gap;
        float2 d = center + edge.outward * push - otherCenter;
        if (abs(d.x) >= needed.x || abs(d.y) >= needed.y) continue;
        // The shortest move along `outward` that clears one of the two directions.
        float best = INFINITY;
        for (uint k = 0; k < 2; k++) {
            float step = edge.outward[k];
            if (abs(step) < 0.05) continue;
            float t = (step > 0) == (d[k] >= 0) ? (needed[k] - abs(d[k])) / abs(step) : (needed[k] + abs(d[k])) / abs(step);
            best = min(best, t);
        }
        if (best < INFINITY) push += best;
    }
    return edge.outward * push;
}

/// Where an axis's name goes: beyond the widest tick label, in the middle of the axis.
static float2 nameCenter(uint axis, float2 size, AxisEdge edge, constant MVHelperModel &model,
                         constant MVHelperFrame &frame) {
    float ppp = frame.pixelsPerPoint, gap = 3 * ppp, tick = 5 * ppp;
    float2 outward = edge.outward;
    float widest = model.labelWidth[axis] * ppp, height = model.labelWidth.w * ppp;
    float2 anchor = (edge.a + edge.b) * 0.5
        + outward * (tick + 2 * gap + widest * abs(outward.x) + height * abs(outward.y) + gap);
    return anchor + outward * (0.5 * size.x * abs(outward.x) + 0.5 * size.y * abs(outward.y));
}

/// Tick values beside their tick (every second, fourth… one when they'd overlap), axis names
/// beyond them, and the axis indicator's letters at its tips. Sized in points: readable at any zoom.
vertex HelperFragment helper_label_vertex(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                                          constant MVHelperModel &model [[buffer(MVHelperBufferModel)]],
                                          constant MVHelperFrame &frame [[buffer(MVHelperBufferFrame)]],
                                          const device MVHelperLabel *labels [[buffer(MVHelperBufferLabels)]],
                                          constant MVHelperDraw &draw [[buffer(MVHelperBufferDraw)]]) {
    MVHelperLabel label = labels[instance];
    HelperFragment out;
    float ppp = frame.pixelsPerPoint;
    float2 size = float2(label.width, model.labelWidth.w) * ppp;
    float2 center;
    out.color = draw.color;
    if (label.kind == MVHelperLabelIndicator) {
        float2 direction = float2(frame.right[label.axis], frame.up[label.axis]);
        float reach = length(direction);
        if (reach < 0.15) { // pointing at the viewer: the letter would sit on the others
            out.position = hiddenVertex();
            return out;
        }
        center = frame.indicator + direction * 30 * ppp + direction / reach * 8 * ppp;
        out.color = float4(axisColors[label.axis], draw.color.a);
    } else {
        AxisEdge edge = axisEdge(label.axis, model, frame);
        out.color.a *= edge.opacity;
        if (edge.opacity <= 0) {
            out.position = hiddenVertex();
            return out;
        }
        float2 outward = edge.outward;
        float gap = 3 * ppp, tick = 5 * ppp;
        if (label.kind == MVHelperLabelTick) {
            float3 s = toScreen(onEdge(edge, label.axis, label.coordinate), frame);
            // Thinning: labels a power-of-two number of steps apart, enough for the widest to fit.
            float span = model.high[label.axis] - model.low[label.axis];
            float stepPixels = length(edge.b - edge.a) * model.tickStep[label.axis] / max(span, 1e-30);
            float2 along = length(edge.b - edge.a) > 1e-3 ? normalize(edge.b - edge.a) : float2(1, 0);
            float extent = (model.labelWidth[label.axis] * abs(along.x) + model.labelWidth.w * abs(along.y)) * ppp + 2 * gap;
            int level = int(clamp(ceil(log2(max(extent / max(stepPixels, 1e-3), 1.0))), 0.0, 20.0));
            int every = 1 << level;
            if (((label.index % every) + every) % every != 0) {
                out.position = hiddenVertex();
                return out;
            }
            // Hidden once the tick leaves the window: never held at the border.
            if (!MVHelperAnchorVisible(s.xy, frame.visible)) {
                out.position = hiddenVertex();
                return out;
            }
            float2 anchor = s.xy + outward * (tick + gap);
            center = anchor + outward * (0.5 * size.x * abs(outward.x) + 0.5 * size.y * abs(outward.y));
            center += cornerPush(label, edge, s.xy, center, size, model, frame);
        } else {
            if (!MVHelperAnchorVisible((edge.a + edge.b) * 0.5, frame.visible)) {
                out.position = hiddenVertex();
                return out;
            }
            center = nameCenter(label.axis, size, edge, model, frame);
            // Hidden when a lower axis's name (shown) would overlap it.
            for (uint other = 0; other < label.axis; other++) {
                if ((model.axes.x & (1u << other)) == 0) continue;
                AxisEdge o = axisEdge(other, model, frame);
                if (o.opacity <= 0 || !MVHelperAnchorVisible((o.a + o.b) * 0.5, frame.visible)) continue;
                if (MVHelperLabelsOverlap(center, size, nameCenter(other, size, o, model, frame), size, gap)) {
                    out.position = hiddenVertex();
                    return out;
                }
            }
        }
    }
    // Whole pixels: crisp text.
    center = floor(center - size * 0.5 + 0.5) + size * 0.5;
    const float2 corners[4] = { float2(0, 0), float2(0, 1), float2(1, 0), float2(1, 1) };
    float2 corner = corners[vertexID];
    out.position = clipOfPixels(center + (corner - 0.5) * size, frame);
    float rowHeight = model.atlas.w;
    out.uv = float2(corner.x * label.width * model.atlas.z / model.atlas.x,
                    (float(label.row) * rowHeight + (1 - corner.y) * rowHeight) / model.atlas.y);
    return out;
}

fragment float4 helper_label_fragment(HelperFragment in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler linear(filter::linear, address::clamp_to_edge);
    float coverage = atlas.sample(linear, in.uv).r;
    return float4(in.color.rgb, in.color.a * coverage);
}
