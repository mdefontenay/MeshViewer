#include <metal_stdlib>
#include "../../MeshShaderTypes/include/MeshShaderTypes.h"
using namespace metal;

// Shaded surfaces (DESIGN.md §2.4): triangles index render vertices; the vertex shader fetches
// the node position through `vertexNodes` (vertex pulling). Meshes: the part comes from the
// triangle. CAD models (`placed`): each draw shows one part through its transform, and each
// triangle's CAD face goes to the pick image.

constant bool placed [[function_constant(MVFunctionConstantPlaced)]];
constant bool unplaced = !placed;

struct SurfaceFragment {
    float4 position [[position]];
    half3 normal; // half: less to store and interpolate per vertex and fragment (Lessons §4)
    uint part [[flat]]; // placed draws only
};

/// The vertex shaders' output: the same, with the Section tool's clip distances (a fragment can't
/// take them in).
struct SurfaceFragmentVertex {
    float4 position [[position]];
    half3 normal; // half: less to store and interpolate per vertex and fragment (Lessons §4)
    uint part [[flat]]; // placed draws only
    float clip [[clip_distance]] [MVClipPlaneCount]; // Section tool: negative on the hidden side (DESIGN.md §8.6)
};

struct SurfaceOutput {
    float4 color [[color(MVAttachmentColor)]];
    uint2 id [[color(MVAttachmentPartID)]]; // part id + 1, CAD face + 1
};

vertex SurfaceFragmentVertex surface_vertex(uint vertexID [[vertex_id]],
                                      const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                      const device uint *vertexNodes [[buffer(MVBufferVertexNodes)]],
                                      const device packed_float3 *normals [[buffer(MVBufferNormals)]],
                                      constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                      const device float4x4 *partTransforms [[buffer(MVBufferPartTransforms)]],
                                      constant uint &drawPart [[buffer(MVBufferDrawPart)]]) {
    SurfaceFragmentVertex out;
    float3 p = positions[vertexNodes[vertexID]];
    float3 n = float3(normals[vertexID]);
    out.part = placed ? drawPart : 0;
    // CAD parts are placed copies; a mesh's parts moved by the Edit tool are drawn by runs that
    // share a transform (the draw says whose). Unmoved meshes skip it (the same for every vertex).
    if (placed || frame.reserved.y > 0.5) {
        float4x4 transform = partTransforms[drawPart];
        p = (transform * float4(p, 1)).xyz;
        n = MVMoveNormal(transform, n);
    }
    out.position = frame.viewProjection * float4(p, 1);
    out.normal = half3(n);
    MVSetClip(out, p);
    return out;
}

/// Meshes: the triangle's part word (part and flags, MVTrianglePartMask); CAD models: 0 (their
/// triangles are whole faces, and the part comes from the draw).
static uint triangleWord(uint primitive, constant uint &firstTriangle, const device uint *triangleParts) {
    return placed ? 0 : triangleParts[firstTriangle + primitive];
}

/// The fragment's part + 1 and item for the pick image: CAD models, the face + 1; meshes, the
/// triangle + 1 (MVPick…).
static uint2 fragmentID(uint flatPart, uint word, uint primitive, constant uint &firstTriangle,
                        const device uint *triangleFaces) {
    if (placed) return uint2(flatPart + 1, triangleFaces[firstTriangle + primitive] + 1);
    return uint2((word & MVTrianglePartMask) + 1, firstTriangle + primitive + 1);
}

/// Parts under the pointer (selection tool's Part mode) are drawn a little lighter, selected
/// parts more.
static half3 partHighlight(half3 color, uint flags) {
    if (flags & MVPartFlagSelected) return mix(color, half3(1), 0.3h);
    if (flags & MVPartFlagHovered) return mix(color, half3(1), 0.15h);
    return color;
}

/// Lit color of a surface fragment. Half precision: plenty for 8-bit colors, and twice the ALU
/// rate (this runs several times per pixel when triangles are smaller than pixels).
static half3 shade(half3 base, half3 normal, bool frontFacing, constant MVFrameUniforms &frame) {
    // Two-sided: files often mix triangle orientations, so the back of a face is lit like its front.
    half3 n = normalize(normal) * (frontFacing ? 1.0h : -1.0h);
    half3 keyLight = half3(frame.keyLight.xyz), fillLight = half3(frame.fillLight.xyz);
    half key = saturate(dot(n, keyLight));
    half fill = saturate(dot(n, fillLight));
    half h = saturate(dot(n, normalize(keyLight + half3(frame.viewDirection.xyz))));
    h *= h; h *= h; h *= h; h *= h; h *= h; // h^32: a highlight without pow()
    return base * (half3(frame.ambient.rgb) + 0.72h * key + 0.22h * fill) + 0.18h * h;
}

/// How much of this pixel the nearest edge of the file's face covers (mesh edges), anti-aliased.
/// From barycentric coordinates: no edge geometry and no depth fighting. Barycentric x, y, z are
/// the weights of corners 0, 1, 2, so x is 0 on edge 1–2, y on 2–0, z on 0–1. A cut inside the
/// face (a quad's diagonal, MVTriangleCut…) is pushed out of reach: only the cells' edges show.
static float meshEdgeCoverage(float3 pixels, uint word, constant MVFrameUniforms &frame) {
    uint flags = word >> MVTriangleFlagsShift;
    pixels += float3((flags & MVTriangleCut12) ? 1e9 : 0, (flags & MVTriangleCut20) ? 1e9 : 0,
                     (flags & MVTriangleCut01) ? 1e9 : 0);
    float distance = min(pixels.x, min(pixels.y, pixels.z));
    return 1 - smoothstep(frame.edges.x - 0.5, frame.edges.x + 0.5, distance);
}

/// Distance to each edge in pixels, for `meshEdgeCoverage` (derivatives: computed before any discard).
static float3 edgePixels(float3 barycentric) {
    return barycentric / max(fwidth(barycentric), 1e-6);
}

fragment SurfaceOutput surface_fragment(SurfaceFragment in [[stage_in]],
                                        float3 barycentric [[barycentric_coord]],
                                        bool frontFacing [[front_facing]],
                                        uint primitive [[primitive_id]],
                                        const device uint *triangleParts [[buffer(MVBufferTriangleParts)]],
                                        const device uint *triangleFaces [[buffer(MVBufferTriangleFaces)]],
                                        const device MVPart *parts [[buffer(MVBufferParts)]],
                                        constant uint &firstTriangle [[buffer(MVBufferFirstTriangle)]],
                                        constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    uint word = triangleWord(primitive, firstTriangle, triangleParts);
    uint2 id = fragmentID(in.part, word, primitive, firstTriangle, triangleFaces);
    MVPart part = parts[id.x - 1];
    half3 color = shade(half3(part.color.rgb), in.normal, frontFacing, frame);
    color = partHighlight(color, part.flags);
    // Mesh edges: costs nothing when hidden.
    if (frame.edges.x > 0) {
        color = mix(color, color * half(1 - frame.edges.y), half(meshEdgeCoverage(edgePixels(barycentric), word, frame)));
    }
    SurfaceOutput out;
    // The part's opacity: 1 for every pipeline that doesn't blend (a see-through part is drawn
    // by the blended one, after the opaque parts).
    out.color = float4(float3(color), part.color.a);
    out.id = id;
    return out;
}

/// Cell Quality on meshes without volume cells (DESIGN.md §8.10): each triangle's cell gives the
/// measure; the faces are colored by it, or only the bad cells are kept. A separate pipeline, so
/// its `discard` never slows the usual surface pass.
fragment SurfaceOutput surface_quality_fragment(SurfaceFragment in [[stage_in]],
                                                float3 barycentric [[barycentric_coord]],
                                                bool frontFacing [[front_facing]],
                                                uint primitive [[primitive_id]],
                                                const device uint *triangleParts [[buffer(MVBufferTriangleParts)]],
                                                const device uint *triangleFaces [[buffer(MVBufferTriangleFaces)]],
                                                const device MVPart *parts [[buffer(MVBufferParts)]],
                                                constant uint &firstTriangle [[buffer(MVBufferFirstTriangle)]],
                                                constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                                constant MVQualityUniforms &quality [[buffer(MVBufferQuality)]],
                                                const device float *values [[buffer(MVBufferQualityValues)]],
                                                const device uint *cells [[buffer(MVBufferQualityCells)]]) {
    float3 pixels = edgePixels(barycentric);
    uint cell = cells[firstTriangle + primitive];
    float value = cell == MVQualityNoCell ? as_type<float>(MVQualitySkipped) : values[cell];
    if ((quality.mode & MVQualityShowBadOnly) && !MVQualityIsBad(value, quality)) discard_fragment();
    uint word = triangleWord(primitive, firstTriangle, triangleParts);
    uint2 id = fragmentID(in.part, word, primitive, firstTriangle, triangleFaces);
    MVPart part = parts[id.x - 1];
    half3 base = half3(part.color.rgb);
    if ((quality.mode & MVQualityShowColors) && !MVQualityIsSkipped(value)) base = half3(MVQualityColor(value, quality));
    half3 color = partHighlight(shade(base, in.normal, frontFacing, frame), part.flags);
    if (frame.edges.x > 0) {
        color = mix(color, color * half(1 - frame.edges.y), half(meshEdgeCoverage(pixels, word, frame)));
    }
    SurfaceOutput out;
    out.color = float4(float3(color), 1);
    out.id = id;
    return out;
}

/// The Contour tool (DESIGN.md §8.12): the surface colored by a field. The vertex shader passes
/// the node's value (and whether it has one); the fragment places it on the scale and samples
/// the color map, so range, scale, map and bands are uniforms only. Cell values are read per
/// triangle in the fragment (flat). Its own pipelines: the usual pass reads no field.
struct ContourFragment {
    float4 position [[position]];
    half3 normal;
    uint part [[flat]];
    float value;
    float known; // 1 where the node has a value; below 1 next to one that hasn't
};

struct ContourFragmentVertex {
    float4 position [[position]];
    half3 normal;
    uint part [[flat]];
    float value;
    float known;
    float clip [[clip_distance]] [MVClipPlaneCount];
};

vertex ContourFragmentVertex surface_contour_vertex(uint vertexID [[vertex_id]],
                                                    const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                                    const device uint *vertexNodes [[buffer(MVBufferVertexNodes)]],
                                                    const device packed_float3 *normals [[buffer(MVBufferNormals)]],
                                                    constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                                    const device float4x4 *partTransforms [[buffer(MVBufferPartTransforms)]],
                                                    constant uint &drawPart [[buffer(MVBufferDrawPart)]],
                                                    constant MVContourUniforms &contour [[buffer(MVBufferContour)]],
                                                    const device float *values [[buffer(MVBufferContourValues)]]) {
    ContourFragmentVertex out;
    uint node = vertexNodes[vertexID];
    float3 p = positions[node];
    float3 n = float3(normals[vertexID]);
    out.part = placed ? drawPart : 0;
    if (placed || frame.reserved.y > 0.5) {
        float4x4 transform = partTransforms[drawPart];
        p = (transform * float4(p, 1)).xyz;
        n = MVMoveNormal(transform, n);
    }
    out.position = frame.viewProjection * float4(p, 1);
    out.normal = half3(n);
    float v = 0;
    if (contour.valueSource == 0) v = values[node];
    else if (contour.valueSource >= 3) v = p[contour.valueSource - 3] + contour.coordinateOffset; // after the part's placement
    bool missing = contour.valueSource == 0 && MVContourMissing(v);
    out.value = missing ? 0 : v;
    out.known = missing ? 0 : 1;
    MVSetClip(out, p);
    return out;
}

/// A quad's value at a point of one of its two triangles, whichever way the file cut it: the mean of
/// the linear blends over both ways of cutting it (the two blends differ, and the cut would show as
/// a seam). Returns `value` (the hardware's blend over the drawn triangle) when the triangle isn't
/// half of a quad or a corner has no value.
static float contourQuadValue(float value, float3 barycentric, uint t, constant MVContourUniforms &contour,
                              const device uint *triangleParts, const device packed_float3 *positions,
                              const device uint *vertexNodes, const device uint *indices,
                              const device float *values) {
    uint word = triangleParts[t];
    bool continues = ((word >> MVTriangleFlagsShift) & MVTriangleSameFace) != 0;
    bool nextContinues = t + 1 < contour.triangleCount
        && ((triangleParts[t + 1] >> MVTriangleFlagsShift) & MVTriangleSameFace) != 0;
    uint partner;
    if (!continues && nextContinues) {
        if (t + 2 < contour.triangleCount && ((triangleParts[t + 2] >> MVTriangleFlagsShift) & MVTriangleSameFace) != 0) return value;
        partner = t + 1;
    } else if (continues && !nextContinues && t > 0
               && ((triangleParts[t - 1] >> MVTriangleFlagsShift) & MVTriangleSameFace) == 0) {
        partner = t - 1;
    } else {
        return value;
    }
    uint a[3], b[3];
    for (uint k = 0; k < 3; k++) {
        a[k] = vertexNodes[indices[t * 3 + k]];
        b[k] = vertexNodes[indices[partner * 3 + k]];
    }
    // The partner's corner that isn't ours, and ours that isn't the partner's.
    uint d = ~0u, tip = ~0u;
    for (uint k = 0; k < 3; k++) {
        if (b[k] != a[0] && b[k] != a[1] && b[k] != a[2]) d = b[k];
        if (a[k] != b[0] && a[k] != b[1] && a[k] != b[2]) tip = k;
    }
    if (d == ~0u || tip == ~0u) return value;
    // The cell around: ring[0..3] (the tip's neighbours, the tip, the far corner).
    uint ring[4] = {a[(tip + 2) % 3], a[tip], a[(tip + 1) % 3], d};
    float3 r[4];
    float f[4];
    for (uint k = 0; k < 4; k++) {
        r[k] = float3(positions[ring[k]]);
        f[k] = values[ring[k]];
        if (MVContourMissing(f[k])) return value;
    }
    float3 point = barycentric.x * float3(positions[a[0]]) + barycentric.y * float3(positions[a[1]])
                 + barycentric.z * float3(positions[a[2]]);
    // The point in the triangles of the other cut (r1 r2 r3, and r3 r0 r1): the one it is most inside.
    float best = -INFINITY;
    float other = value;
    for (uint k = 0; k < 2; k++) {
        uint i = k == 0 ? 1 : 3, j = k == 0 ? 2 : 0, l = k == 0 ? 3 : 1;
        float3 v0 = r[j] - r[i], v1 = r[l] - r[i], v2 = point - r[i];
        float d00 = dot(v0, v0), d01 = dot(v0, v1), d11 = dot(v1, v1), d20 = dot(v2, v0), d21 = dot(v2, v1);
        float denominator = d00 * d11 - d01 * d01;
        if (!(abs(denominator) > 0)) return value;
        float v = (d11 * d20 - d01 * d21) / denominator, w = (d00 * d21 - d01 * d20) / denominator;
        float u = 1 - v - w;
        float inside = min(u, min(v, w));
        if (inside > best) { best = inside; other = u * f[i] + v * f[j] + w * f[l]; }
    }
    return 0.5f * (value + other);
}

fragment SurfaceOutput surface_contour_fragment(ContourFragment in [[stage_in]],
                                                float3 barycentric [[barycentric_coord]],
                                                bool frontFacing [[front_facing]],
                                                uint primitive [[primitive_id]],
                                                const device uint *triangleParts [[buffer(MVBufferTriangleParts)]],
                                                const device uint *triangleFaces [[buffer(MVBufferTriangleFaces)]],
                                                const device MVPart *parts [[buffer(MVBufferParts)]],
                                                constant uint &firstTriangle [[buffer(MVBufferFirstTriangle)]],
                                                constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                                const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                                const device uint *vertexNodes [[buffer(MVBufferVertexNodes)]],
                                                const device uint *indices [[buffer(MVBufferIndices)]],
                                                constant MVContourUniforms &contour [[buffer(MVBufferContour)]],
                                                const device float *values [[buffer(MVBufferContourValues)]],
                                                texture2d<half> colorMap [[texture(0)]]) {
    constexpr sampler mapSampler(filter::linear, address::clamp_to_edge);
    uint word = triangleWord(primitive, firstTriangle, triangleParts);
    uint2 id = fragmentID(in.part, word, primitive, firstTriangle, triangleFaces);
    MVPart part = parts[id.x - 1];
    float value = in.value;
    bool known = in.known > 0.999;
    if (!placed && contour.valueSource == 0 && known) {
        value = contourQuadValue(value, barycentric, firstTriangle + primitive, contour, triangleParts, positions,
                                 vertexNodes, indices, values);
    }
    if (contour.valueSource == 1) {
        value = values[firstTriangle + primitive];
        known = !MVContourMissing(value);
    } else if (contour.valueSource == 2) {
        value = values[id.x - 1]; // CAD: the part's own
        known = !MVContourMissing(value);
    }
    half3 base = half3(contour.missing.rgb);
    if (known) base = colorMap.sample(mapSampler, float2(MVContourPosition(value, contour), 0.5)).rgb;
    half3 color = partHighlight(shade(base, in.normal, frontFacing, frame), part.flags);
    if (frame.edges.x > 0) {
        color = mix(color, color * half(1 - frame.edges.y), half(meshEdgeCoverage(edgePixels(barycentric), word, frame)));
    }
    SurfaceOutput out;
    out.color = float4(float3(color), 1);
    out.id = id;
    return out;
}

/// Faces hidden, mesh edges shown: the same triangles, keeping only the pixels on their edges
/// (a see-through wireframe in the part's color). Only used in that mode, so `discard` doesn't
/// slow the usual surface pass.
fragment SurfaceOutput surface_wire_fragment(SurfaceFragment in [[stage_in]],
                                             float3 barycentric [[barycentric_coord]],
                                             uint primitive [[primitive_id]],
                                             const device uint *triangleParts [[buffer(MVBufferTriangleParts)]],
                                             const device uint *triangleFaces [[buffer(MVBufferTriangleFaces)]],
                                             const device MVPart *parts [[buffer(MVBufferParts)]],
                                             constant uint &firstTriangle [[buffer(MVBufferFirstTriangle)]],
                                             constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    // Most pixels are far from every edge: dropped before the triangle's flags are read.
    float3 pixels = edgePixels(barycentric);
    if (meshEdgeCoverage(pixels, 0, frame) < 0.5) discard_fragment();
    uint word = triangleWord(primitive, firstTriangle, triangleParts);
    if (word >> MVTriangleFlagsShift != 0 && meshEdgeCoverage(pixels, word, frame) < 0.5) discard_fragment();
    uint2 id = fragmentID(in.part, word, primitive, firstTriangle, triangleFaces);
    MVPart part = parts[id.x - 1];
    half3 color = partHighlight(half3(part.color.rgb) * 0.8h, part.flags);
    SurfaceOutput out;
    out.color = float4(float3(color), 1);
    out.id = id;
    return out;
}

// Feature edges: one screen-space quad (a 4-vertex strip) per edge, a few pixels wide, at the
// edge's own depth. The faces are drawn with a slope-scaled depth bias, so edges win against the
// faces they lie on but not against a face in front of them, at any zoom (Lessons §4).
// Drawn as one instanced batch per run of visible parts.

struct EdgeFragment {
    float4 position [[position]];
    uint part [[flat]];
    uint edge [[flat]]; // for the pick image
};

/// The vertex shaders' output: the same, with the Section tool's clip distances (a fragment can't
/// take them in).
struct EdgeFragmentVertex {
    float4 position [[position]];
    uint part [[flat]];
    uint edge [[flat]]; // for the pick image
    float clip [[clip_distance]] [MVClipPlaneCount];
};

vertex EdgeFragmentVertex feature_edge_vertex(uint vertexID [[vertex_id]],
                                        uint edge [[instance_id]],
                                        const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                        const device uint *edgeNodes [[buffer(MVBufferEdgeNodes)]],
                                        const device uint *edgeParts [[buffer(MVBufferEdgeParts), function_constant(unplaced)]],
                                        constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                        const device float4x4 *partTransforms [[buffer(MVBufferPartTransforms)]],
                                        constant uint &drawPart [[buffer(MVBufferDrawPart), function_constant(placed)]]) {
    float3 pa = float3(positions[edgeNodes[2 * edge]]), pb = float3(positions[edgeNodes[2 * edge + 1]]);
    EdgeFragmentVertex out;
    out.edge = edge;
    for (int k = 0; k < MVClipPlaneCount; k++) out.clip[k] = 1;
    if (placed) {
        out.part = drawPart;
    } else {
        out.part = edgeParts[edge];
    }
    if (placed || frame.reserved.y > 0.5) { // a mesh's segment knows its part: no split draws
        float4x4 transform = partTransforms[out.part];
        pa = (transform * float4(pa, 1)).xyz;
        pb = (transform * float4(pb, 1)).xyz;
    }
    float4 a = frame.viewProjection * float4(pa, 1);
    float4 b = frame.viewProjection * float4(pb, 1);
    // Clipped like the faces, at each end (the strip's long sides follow the segment).
    MVSetClip(out, vertexID < 2 ? pa : pb);
    if (a.w <= 0 || b.w <= 0) { // behind the eye (perspective): skip the edge
        out.position = float4(0, 0, -2, 1);
        return out;
    }
    float2 halfSize = frame.lines.zw * 0.5;
    float2 sa = a.xy / a.w * halfSize, sb = b.xy / b.w * halfSize; // pixels
    float2 along = sb - sa;
    float2 direction = length(along) > 1e-6 ? normalize(along) : float2(1, 0);
    float2 normal = float2(-direction.y, direction.x);
    // Corners (end, side) in triangle-strip order: two triangles from 4 vertices.
    const int2 corners[4] = { int2(0, -1), int2(0, 1), int2(1, -1), int2(1, 1) };
    int2 corner = corners[vertexID];
    float4 p = corner.x == 0 ? a : b;
    float2 offset = (normal * float(corner.y) + direction * float(corner.x * 2 - 1)) * frame.lines.x;
    p.xy += offset / halfSize * p.w;
    out.position = p;
    return out;
}

fragment SurfaceOutput feature_edge_fragment(EdgeFragment in [[stage_in]],
                                             const device MVPart *parts [[buffer(MVBufferParts)]],
                                             constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    MVPart part = parts[in.part];
    // On faces: dark lines. Without faces: the part's color.
    half3 color = frame.lines.y > 0 ? half3(part.color.rgb) * half(1 - frame.edges.z) : half3(part.color.rgb);
    color = partHighlight(color, part.flags);
    SurfaceOutput out;
    out.color = float4(float3(color), 1);
    out.id = uint2(in.part + 1, (frame.reserved.x > 0.5 ? MVPickLineBit : MVPickEdgeBit) | (in.edge + 1));
    return out;
}

/// The Edit tool's original edges (DESIGN.md §8.9): the edges where the file has them, one faint
/// color over everything, not picked.
fragment float4 reference_edge_fragment(EdgeFragment in [[stage_in]],
                                        constant MVHighlightUniforms &h [[buffer(MVBufferHighlight)]]) {
    return h.color;
}

// Node markers (DESIGN.md §5.15): a round disc in screen space at a line segment's node, its
// part's color with a dark rim; Nastran CONM2 points (both ends one node, `frame.reserved.z` 1:
// one marker per segment) and every node of a 1D model (2: one per end). Radius `frame.lines.x`
// pixels; picked like the segment.

struct MarkerFragment {
    float4 position [[position]];
    float2 offset; // −1…1 across the disc
    uint part [[flat]];
    uint segment [[flat]];
};

struct MarkerFragmentVertex {
    float4 position [[position]];
    float2 offset;
    uint part [[flat]];
    uint segment [[flat]];
    float clip [[clip_distance]] [MVClipPlaneCount];
};

vertex MarkerFragmentVertex node_marker_vertex(uint vertexID [[vertex_id]],
                                               uint instance [[instance_id]],
                                               const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                               const device uint *edgeNodes [[buffer(MVBufferEdgeNodes)]],
                                               const device uint *edgeParts [[buffer(MVBufferEdgeParts)]],
                                               constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    uint ends = frame.reserved.z > 1.5 ? 2 : 1;
    uint segment = instance / ends, end = instance % ends;
    float3 p = float3(positions[edgeNodes[2 * segment + end]]);
    MarkerFragmentVertex out;
    out.part = edgeParts[segment];
    out.segment = segment;
    MVSetClip(out, p);
    float4 c = frame.viewProjection * float4(p, 1);
    const float2 corners[4] = { float2(-1, -1), float2(-1, 1), float2(1, -1), float2(1, 1) };
    float2 corner = corners[vertexID];
    out.offset = corner;
    if (c.w <= 0) { out.position = float4(0, 0, -2, 1); return out; }
    float2 halfSize = frame.lines.zw * 0.5;
    c.xy += corner * (frame.lines.x + 1) / halfSize * c.w; // a pixel more for the smooth edge
    out.position = c;
    return out;
}

fragment SurfaceOutput node_marker_fragment(MarkerFragment in [[stage_in]],
                                            const device MVPart *parts [[buffer(MVBufferParts)]],
                                            constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]]) {
    float radius = frame.lines.x + 1;
    float r = length(in.offset) * radius; // pixels from the center
    if (r > frame.lines.x + 0.5) discard_fragment();
    MVPart part = parts[in.part];
    half3 fill = half3(part.color.rgb);
    half3 rim = fill * half(1 - frame.edges.z);
    // A rim about a pixel and a half wide, at least a fifth of the radius.
    float rimWidth = max(1.5, frame.lines.x * 0.2);
    half3 color = r > frame.lines.x - rimWidth ? rim : fill;
    SurfaceOutput out;
    out.color = float4(float3(partHighlight(color, part.flags)), 1);
    out.id = uint2(in.part + 1, MVPickLineBit | (in.segment + 1));
    return out;
}

// Copies each pixel's part id out of tile memory at the end of the surface pass, so picking and
// outlines need no second pass over the geometry. The multisampled id attachment itself is
// memoryless: it never leaves the GPU's tile memory.

struct PartIDBlock {
    uint2 id [[color(MVAttachmentPartID)]];
};

kernel void part_id_resolve(imageblock<PartIDBlock> block,
                            ushort2 local [[thread_position_in_threadgroup]],
                            uint2 pixel [[thread_position_in_grid]],
                            texture2d<uint, access::write> partIDs [[texture(0)]],
                            const device MVPart *parts [[buffer(0)]]) {
    if (pixel.x >= partIDs.get_width() || pixel.y >= partIDs.get_height()) return;
    // The pixel's first distinct sample value: at an edge, one of the parts that cover it.
    uint2 id = block.read(local, 0, imageblock_data_rate::color).id;
    if (id.x != 0 && (parts[id.x - 1].flags & MVPartFlagSelected)) id.x |= MVPartIDSelectedBit;
    partIDs.write(uint4(id, 0, 0), pixel);
}

// Background gradient: one triangle covering the screen, drawn first without depth.

struct BackgroundFragment {
    float4 position [[position]];
    float height; // 0 at the bottom, 1 at the top
};

vertex BackgroundFragment background_vertex(uint vertexID [[vertex_id]]) {
    float2 corner = float2((vertexID << 1) & 2, vertexID & 2); // (0,0), (2,0), (0,2)
    BackgroundFragment out;
    out.position = float4(corner * 2 - 1, 0, 1);
    out.height = corner.y;
    return out;
}

fragment float4 background_fragment(BackgroundFragment in [[stage_in]],
                                    constant MVBackgroundUniforms &colors [[buffer(0)]]) {
    return float4(mix(colors.bottom.rgb, colors.top.rgb, saturate(in.height)), 1);
}

// Selection outline: a full-screen pass over the finished image (scissored to the selection).
// Pixels near a selected part, but not on it, take the outline color, whatever is drawn there.

static bool isSelected(texture2d<uint, access::read> partIDs, int2 q, int2 size) {
    return (partIDs.read(uint2(clamp(q, int2(0), size - 1))).r & MVPartIDSelectedBit) != 0;
}

fragment float4 outline_fragment(BackgroundFragment in [[stage_in]],
                                 texture2d<uint, access::read> partIDs [[texture(0)]],
                                 constant MVOutlineUniforms &outline [[buffer(1)]]) {
    int2 p = int2(in.position.xy);
    int2 size = int2(partIDs.get_width(), partIDs.get_height());
    if (isSelected(partIDs, p, size)) discard_fragment();
    int r = max(int(outline.radius + 0.5), 1);
    float best = 1e9;
    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            if (isSelected(partIDs, p + int2(dx, dy), size)) best = min(best, length(float2(dx, dy)));
        }
    }
    float alpha = saturate(outline.radius + 0.5 - best); // soft outer edge
    if (alpha <= 0) discard_fragment();
    return float4(outline.color.rgb, alpha);
}
