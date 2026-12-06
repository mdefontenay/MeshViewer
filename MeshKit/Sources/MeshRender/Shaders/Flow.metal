#include <metal_stdlib>
#include "../../MeshShaderTypes/include/MeshShaderTypes.h"
using namespace metal;

// Flow lines and arrows (DESIGN.md §8.15). Lines: each segment a quad, widened on screen (lines,
// in pixels) or across the view in the model's length (tubes, shaded as round), overlapping at
// the joints; colored by the value at the points on the contour's scale and color map; points
// outside the time window hidden (pathlines up to the step shown); while animating, bright
// highlights run along the lines by their time (alone when the lines are off). Particles: a round
// dot per instance, released along its line every `spacing` of time, found by binary search (no
// buffer per particle). Arrows: an instance each, a shaft and cone (3D) or flat (2D), along the
// field, moving along their paths when animated (each its own part of the cycle).

struct FlowFragmentVertex {
    float4 position [[position]];
    float value;
    float time;
    float across;   // −1 to 1 across a line
    float3 normal;  // arrows
};

static float3 flowPoint(const device packed_float3 *p, uint i) { return float3(p[i]); }

vertex FlowFragmentVertex flow_line_vertex(uint vertexID [[vertex_id]], uint segment [[instance_id]],
                                           const device packed_float3 *positions [[buffer(MVBufferFlowPositions)]],
                                           const device float *times [[buffer(MVBufferFlowTimes)]],
                                           const device float *values [[buffer(MVBufferFlowValues)]],
                                           const device uint *segments [[buffer(MVBufferFlowSegments)]],
                                           const device float *jumps [[buffer(MVBufferFlowJumps)]],
                                           constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                           constant MVFlowUniforms &flow [[buffer(MVBufferFlow)]]) {
    uint i = segments[segment];
    float3 pa = flowPoint(positions, i), pb = flowPoint(positions, i + 1);
    const int2 corners[4] = { int2(0, -1), int2(0, 1), int2(1, -1), int2(1, 1) };
    int2 corner = corners[vertexID];
    FlowFragmentVertex out;
    out.value = corner.x == 0 ? values[i] : values[i + 1];
    out.time = corner.x == 0 ? times[i] : times[i + 1];
    out.across = float(corner.y);
    out.normal = float3(0);
    if (jumps[i] > flow.maximumJump) { // across too many cells (particles far apart): not drawn
        out.position = float4(0, 0, -2, 1);
        return out;
    }
    float3 along3 = pb - pa;
    float3 direction3 = length(along3) > 0 ? normalize(along3) : float3(1, 0, 0);
    if (flow.tube) {
        // Across the view, the tube's radius each side, a radius past each end so joints overlap.
        float3 side = cross(direction3, frame.viewDirection.xyz);
        side = length(side) > 1e-6 ? normalize(side) : normalize(cross(direction3, float3(0.31, 0.83, 0.46)));
        float3 p = (corner.x == 0 ? pa - direction3 * flow.width * 0.5 : pb + direction3 * flow.width * 0.5)
            + side * float(corner.y) * flow.width;
        out.position = frame.viewProjection * float4(p, 1);
        return out;
    }
    float4 a = frame.viewProjection * float4(pa, 1), b = frame.viewProjection * float4(pb, 1);
    if (a.w <= 0 || b.w <= 0) {
        out.position = float4(0, 0, -2, 1);
        return out;
    }
    float2 halfSize = frame.lines.zw * 0.5;
    float2 sa = a.xy / a.w * halfSize, sb = b.xy / b.w * halfSize;
    float2 along = sb - sa;
    float2 direction = length(along) > 1e-6 ? normalize(along) : float2(1, 0);
    float2 normal = float2(-direction.y, direction.x);
    float4 p = corner.x == 0 ? a : b;
    float2 offset = (normal * float(corner.y) + direction * float(corner.x * 2 - 1)) * flow.width;
    p.xy += offset / halfSize * p.w;
    out.position = p;
    return out;
}

static float3 flowColor(float value, constant MVFlowUniforms &flow, texture2d<float> map) {
    constexpr sampler linear(filter::linear, address::clamp_to_edge);
    if (flow.solid) return flow.solidColor.rgb;
    if (MVContourMissing(value)) return flow.colors.missing.rgb;
    return map.sample(linear, float2(MVContourPosition(value, flow.colors), 0.5)).rgb;
}

fragment float4 flow_line_fragment(FlowFragmentVertex in [[stage_in]],
                                   constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                   constant MVFlowUniforms &flow [[buffer(MVBufferFlow)]],
                                   texture2d<float> map [[texture(0)]]) {
    if (in.time < flow.timeLow || in.time > flow.timeHigh) discard_fragment();
    float3 color = flowColor(in.value, flow, map);
    if (flow.tube) {
        // Round across: lit like a cylinder seen from the side.
        float s = clamp(in.across, -1.0f, 1.0f);
        float facing = sqrt(max(1 - s * s, 0.0f));
        color *= 0.45 + 0.55 * facing;
        color += 0.18 * pow(facing, 24.0f);
    }
    if (flow.spacing > 0) {
        // Highlights: a bright head and a fading tail every `spacing` of time.
        float f = fract(in.time / flow.spacing - flow.phase);
        float pulse = smoothstep(0.55f, 0.97f, f) * (1 - smoothstep(0.97f, 1.0f, f));
        if (flow.linesHidden) {
            if (pulse < 0.05) discard_fragment(); // the line itself is off: only its highlights
            color = color * (0.6 + 0.4 * pulse) + 0.35 * pulse;
        } else {
            color = color * (0.35 + 0.65 * pulse) + 0.35 * pulse;
        }
    } else if (flow.linesHidden) {
        discard_fragment();
    }
    return float4(color, 1);
}

struct FlowParticleVertex {
    float4 position [[position]];
    float value;
    float2 corner;  // −1 to 1 across the dot
};

static FlowParticleVertex hiddenParticle() {
    FlowParticleVertex out;
    out.position = float4(0, 0, -2, 1);
    out.value = 0;
    out.corner = float2(0);
    return out;
}

vertex FlowParticleVertex flow_particle_vertex(uint vertexID [[vertex_id]], uint particle [[instance_id]],
                                               const device packed_float3 *positions [[buffer(MVBufferFlowPositions)]],
                                               const device float *times [[buffer(MVBufferFlowTimes)]],
                                               const device float *values [[buffer(MVBufferFlowValues)]],
                                               const device float *jumps [[buffer(MVBufferFlowJumps)]],
                                               const device MVFlowParticleLine *lines [[buffer(MVBufferFlowParticleLines)]],
                                               constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                               constant MVFlowUniforms &flow [[buffer(MVBufferFlow)]]) {
    // Its line: the last whose first particle is at or before it (lines without particles share
    // the next one's first, so the search lands past them).
    uint lo = 0, hi = flow.lineCount - 1;
    while (lo < hi) {
        uint mid = (lo + hi + 1) / 2;
        if (lines[mid].firstParticle <= particle) lo = mid; else hi = mid - 1;
    }
    MVFlowParticleLine line = lines[lo];
    if (line.count == 0 || line.last <= line.first) return hiddenParticle();
    // Released `slot` releases ago (and the fraction since the last one): its time along the line.
    uint j = particle - line.firstParticle;
    uint slot = (flow.cycle % line.count + line.count - j) % line.count;
    float t0 = times[line.first], t1 = times[line.last];
    float age = (float(slot) + flow.phase) * flow.spacing;
    if (age > abs(t1 - t0)) return hiddenParticle(); // past the line's end: waits for its next release
    float t = t1 >= t0 ? t0 + age : t0 - age;
    if (t < flow.timeLow || t > flow.timeHigh) return hiddenParticle();
    // The segment holding that time (times run one way along a line).
    uint a = line.first, b = line.last;
    while (b - a > 1) {
        uint mid = (a + b) / 2;
        if ((times[mid] <= t) == (t1 >= t0)) a = mid; else b = mid;
    }
    if (jumps[a] > flow.maximumJump) return hiddenParticle(); // between particles far apart
    float ta = times[a], tb = times[b];
    float s = tb != ta ? clamp((t - ta) / (tb - ta), 0.0f, 1.0f) : 0;
    float3 p = mix(flowPoint(positions, a), flowPoint(positions, b), s);
    float4 clip = frame.viewProjection * float4(p, 1);
    if (clip.w <= 0) return hiddenParticle();
    const float2 corners[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
    FlowParticleVertex out;
    out.corner = corners[vertexID];
    out.value = mix(values[a], values[b], s);
    float2 halfSize = frame.lines.zw * 0.5;
    clip.xy += out.corner * flow.particleSize / halfSize * clip.w;
    out.position = clip;
    return out;
}

fragment float4 flow_particle_fragment(FlowParticleVertex in [[stage_in]],
                                       constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                       constant MVFlowUniforms &flow [[buffer(MVBufferFlow)]],
                                       texture2d<float> map [[texture(0)]]) {
    float r2 = dot(in.corner, in.corner);
    if (r2 > 1) discard_fragment();
    // Round: lit like a small ball, a dark rim against lines of the same color.
    float facing = sqrt(1 - r2);
    float3 color = flowColor(in.value, flow, map) * (0.35 + 0.65 * facing) + 0.25 * pow(facing, 16.0f);
    return float4(color, 1);
}

/// The arrow's shape along +z, from 0 to 1: a shaft, then a cone, in triangles.
static void arrowShape(uint v, thread float3 &p, thread float3 &n) {
    const float shaft = 0.055, head = 0.16, neck = 0.62;
    uint side = (v / 12) % MVFlowArrowSides, k = v % 12;
    float a0 = 2 * M_PI_F * float(side) / MVFlowArrowSides, a1 = 2 * M_PI_F * float(side + 1) / MVFlowArrowSides;
    float2 c0 = float2(cos(a0), sin(a0)), c1 = float2(cos(a1), sin(a1));
    // 0–5: the shaft's side; 6–8: the cone; 9–11: the cone's base.
    const uint which[12] = { 0, 1, 2, 2, 1, 3, 4, 5, 6, 7, 8, 9 };
    switch (which[k]) {
    case 0: p = float3(c0 * shaft, 0); n = float3(c0, 0); break;
    case 1: p = float3(c1 * shaft, 0); n = float3(c1, 0); break;
    case 2: p = float3(c0 * shaft, neck); n = float3(c0, 0); break;
    case 3: p = float3(c1 * shaft, neck); n = float3(c1, 0); break;
    case 4: p = float3(c0 * head, neck); n = normalize(float3(c0, head / (1 - neck))); break;
    case 5: p = float3(c1 * head, neck); n = normalize(float3(c1, head / (1 - neck))); break;
    case 6: p = float3(0, 0, 1); n = normalize(float3((c0 + c1) * 0.5, head / (1 - neck))); break;
    case 7: p = float3(c1 * head, neck); n = float3(0, 0, -1); break;
    case 8: p = float3(c0 * head, neck); n = float3(0, 0, -1); break;
    default: p = float3(0, 0, neck); n = float3(0, 0, -1); break;
    }
}

/// A flat arrow along +y from 0 to 1, x across: a shaft (two triangles) and a head.
static float2 flatArrowShape(uint v) {
    const float shaft = 0.07, head = 0.22, neck = 0.6;
    const float2 points[MVFlowArrowFlatVertices] = {
        float2(-shaft, 0), float2(shaft, 0), float2(-shaft, neck),
        float2(-shaft, neck), float2(shaft, 0), float2(shaft, neck),
        float2(-head, neck), float2(head, neck), float2(0, 1) };
    return points[min(v, uint(MVFlowArrowFlatVertices - 1))];
}

static FlowFragmentVertex hiddenArrow() {
    FlowFragmentVertex out;
    out.position = float4(0, 0, -2, 1);
    out.value = 0;
    out.time = 0;
    out.across = 0;
    out.normal = float3(0);
    return out;
}

vertex FlowFragmentVertex flow_arrow_vertex(uint vertexID [[vertex_id]], uint arrow [[instance_id]],
                                            const device packed_float3 *positions [[buffer(MVBufferFlowArrowPositions)]],
                                            const device packed_float3 *directions [[buffer(MVBufferFlowArrowDirections)]],
                                            const device float *values [[buffer(MVBufferFlowArrowValues)]],
                                            const device float *speeds [[buffer(MVBufferFlowArrowSpeeds)]],
                                            const device packed_float3 *facings [[buffer(MVBufferFlowArrowFacings)]],
                                            const device float2 *durations [[buffer(MVBufferFlowArrowDurations)]],
                                            constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                            constant MVFlowUniforms &flow [[buffer(MVBufferFlow)]]) {
    uint n = max(flow.arrowSamples, 1u), first = arrow * n;
    float3 at = float3(positions[first]), d = float3(directions[first]);
    float speed = speeds[first], value = values[first], size = flow.arrowLength;
    float duration = durations[arrow].x;
    if (flow.arrowCellScaled) size *= durations[arrow].y;
    if (n > 1 && duration > 0) {
        // Along its path at the flow's time, each arrow its own part of the cycle (staggered); the
        // samples are evenly spaced in time. It grows in at its place and shrinks away at the end.
        float f = fract(flow.phase / duration + fract(float(arrow) * 0.618034f));
        float k = f * float(n - 1);
        uint j = min(uint(k), n - 2);
        float s = k - float(j);
        at = mix(float3(positions[first + j]), float3(positions[first + j + 1]), s);
        float3 m = mix(float3(directions[first + j]), float3(directions[first + j + 1]), s);
        d = length(m) > 1e-6 ? normalize(m) : float3(0);
        speed = mix(speeds[first + j], speeds[first + j + 1], s);
        value = s < 0.5 ? values[first + j] : values[first + j + 1];
        size *= smoothstep(0.0f, 0.06f, f) * (1 - smoothstep(0.94f, 1.0f, f));
    }
    if (flow.arrowMaxSpeed > 0) size *= clamp(speed / flow.arrowMaxSpeed, 0.0f, 1.0f);
    if (length(d) < 0.5 || !(size > 0)) return hiddenArrow(); // the flow stops here: no arrow
    FlowFragmentVertex out;
    out.value = value;
    out.time = 0;
    out.across = 0;
    // Lifted off the surface it stands on toward the viewer, so the surface doesn't cover it.
    float3 facing = float3(facings[arrow]);
    bool onSurface = length(facing) > 0.5;
    float across = size * flow.arrowThickness; // the thickness; the length is `size × arrowStretch`
    if (onSurface) at += facing * (dot(facing, frame.viewDirection.xyz) >= 0 ? 1.0f : -1.0f) * across * (flow.arrowFlat ? 0.03f : 0.2f);
    float3 world;
    if (flow.arrowFlat) {
        if (vertexID >= MVFlowArrowFlatVertices) return hiddenArrow();
        // In its surface; without one (or standing up from it), facing the viewer.
        float3 side = onSurface ? cross(facing, d) : float3(0);
        if (length(side) < 1e-3) side = cross(d, frame.viewDirection.xyz);
        if (length(side) < 1e-3) side = cross(d, float3(0.31, 0.83, 0.46));
        side = normalize(side);
        float2 q = flatArrowShape(vertexID);
        world = at + d * size * flow.arrowStretch * (q.y - flow.arrowAnchor) + side * across * q.x;
        out.normal = float3(0); // plain color
    } else {
        float3 helper = abs(d.z) < 0.9 ? float3(0, 0, 1) : float3(1, 0, 0);
        float3 e1 = normalize(cross(helper, d)), e2 = cross(d, e1);
        float3 p, n;
        arrowShape(vertexID, p, n);
        float along = size * flow.arrowStretch;
        world = at - d * (along * flow.arrowAnchor) + (e1 * p.x + e2 * p.y) * across + d * p.z * along;
        out.normal = e1 * n.x + e2 * n.y + d * n.z;
    }
    out.position = frame.viewProjection * float4(world, 1);
    return out;
}

fragment float4 flow_arrow_fragment(FlowFragmentVertex in [[stage_in]],
                                    constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                    constant MVFlowUniforms &flow [[buffer(MVBufferFlow)]],
                                    texture2d<float> map [[texture(0)]]) {
    float3 color = flowColor(in.value, flow, map);
    if (length(in.normal) < 0.5) return float4(color, 1); // flat arrows: plain
    float3 n = normalize(in.normal);
    float key = abs(dot(n, frame.keyLight.xyz)), fill = abs(dot(n, frame.fillLight.xyz));
    return float4(color * (frame.ambient.rgb + 0.72 * key + 0.22 * fill), 1);
}
