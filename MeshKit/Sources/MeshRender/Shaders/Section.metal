#include <metal_stdlib>
#include "../../MeshShaderTypes/include/MeshShaderTypes.h"
using namespace metal;

// The Section tool (DESIGN.md §8.6). When the plane moves, four kernels cut the volume cells:
// reset the counters; test each cluster's box against the plane and list those it crosses (and
// count them into the indirect dispatch); cut the cells of those clusters (one threadgroup per
// cluster) into polygons, fanned into triangles appended to the output; clamp the draw count.
// The cut is then drawn by an indirect draw: nothing comes back to the CPU. Camera moves only
// draw it again.

kernel void section_reset(device uint *control [[buffer(MVSectionBufferControl)]]) {
    control[MVSectionControlDispatch] = 0;
    control[MVSectionControlDispatch + 1] = 1;
    control[MVSectionControlDispatch + 2] = 1;
    control[MVSectionControlDraw] = 0;     // vertex count
    control[MVSectionControlDraw + 1] = 1; // instance count
    control[MVSectionControlDraw + 2] = 0;
    control[MVSectionControlDraw + 3] = 0;
    control[MVSectionControlTriangles] = 0;
}

kernel void section_clusters(uint g [[thread_position_in_grid]],
                             constant MVSectionUniforms &u [[buffer(MVSectionBufferUniforms)]],
                             device atomic_uint *control [[buffer(MVSectionBufferControl)]],
                             const device float *boxes [[buffer(MVSectionBufferBoxes)]],
                             device uint *list [[buffer(MVSectionBufferList)]]) {
    if (g >= u.clusterCount) return;
    float3 low = float3(boxes[g * 6], boxes[g * 6 + 1], boxes[g * 6 + 2]);
    float3 high = float3(boxes[g * 6 + 3], boxes[g * 6 + 4], boxes[g * 6 + 5]);
    float3 center = (low + high) * 0.5, extent = (high - low) * 0.5;
    float s = dot(u.plane.xyz, center) - u.plane.w;
    float reach = dot(abs(u.plane.xyz), extent) * 1.0001 + 1e-30;
    if (abs(s) > reach) return;
    uint i = atomic_fetch_add_explicit(&control[MVSectionControlDispatch], 1, memory_order_relaxed);
    list[i] = g;
}

/// Edges of the fixed types as corner pairs (CGNS order), as `SectionCut.edges`: tetrahedron
/// 0–5, pyramid 6–13, prism 14–22, hexahedron 23–34.
constant uchar2 sectionEdges[35] = {
    uchar2(0, 1), uchar2(1, 2), uchar2(2, 0), uchar2(0, 3), uchar2(1, 3), uchar2(2, 3),
    uchar2(0, 1), uchar2(1, 2), uchar2(2, 3), uchar2(3, 0), uchar2(0, 4), uchar2(1, 4), uchar2(2, 4), uchar2(3, 4),
    uchar2(0, 1), uchar2(1, 2), uchar2(2, 0), uchar2(3, 4), uchar2(4, 5), uchar2(5, 3), uchar2(0, 3), uchar2(1, 4), uchar2(2, 5),
    uchar2(0, 1), uchar2(1, 2), uchar2(2, 3), uchar2(3, 0), uchar2(4, 5), uchar2(5, 6), uchar2(6, 7), uchar2(7, 4),
    uchar2(0, 4), uchar2(1, 5), uchar2(2, 6), uchar2(3, 7),
};
constant uchar2 sectionEdgeRanges[4] = { uchar2(0, 6), uchar2(6, 8), uchar2(14, 9), uchar2(23, 12) };

/// At most this many corners in a cut polygon (polyhedra with more are cut short).
#define MVSectionMaxPoints 16

kernel void section_cells(uint3 group [[threadgroup_position_in_grid]],
                          uint lane [[thread_index_in_threadgroup]],
                          constant MVSectionUniforms &u [[buffer(MVSectionBufferUniforms)]],
                          device atomic_uint *control [[buffer(MVSectionBufferControl)]],
                          const device uint *list [[buffer(MVSectionBufferList)]],
                          const device uint *order [[buffer(MVSectionBufferOrder)]],
                          const device packed_float3 *positions [[buffer(MVSectionBufferPositions)]],
                          const device uchar *types [[buffer(MVSectionBufferTypes)]],
                          const device uint *offsets [[buffer(MVSectionBufferOffsets)]],
                          const device uint *nodes [[buffer(MVSectionBufferNodes)]],
                          const device uint *faceOffsets [[buffer(MVSectionBufferFaceOffsets)]],
                          const device uint *faceNodes [[buffer(MVSectionBufferFaceNodes)]],
                          device MVSectionTriangle *triangles [[buffer(MVSectionBufferTriangles)]]) {
    uint slot = list[group.x] * u.clusterSize + lane;
    if (slot >= u.cellCount) return;
    uint cell = order[slot];
    uint type = types[cell], start = offsets[cell], end = offsets[cell + 1];
    float3 n = u.plane.xyz;
    float w = u.plane.w;
    float3 points[MVSectionMaxPoints];
    uint k = 0;
    if (type < 4) {
        float3 p[8];
        float d[8];
        uint count = min(end - start, 8u);
        bool front = false, back = false;
        for (uint i = 0; i < count; i++) {
            p[i] = float3(positions[nodes[start + i]]);
            d[i] = dot(n, p[i]) - w;
            front = front || d[i] >= 0;
            back = back || d[i] < 0;
        }
        if (!(front && back)) return;
        uchar2 range = sectionEdgeRanges[type];
        for (uint e = range.x; e < uint(range.x + range.y); e++) {
            uint a = sectionEdges[e].x, b = sectionEdges[e].y;
            if ((d[a] >= 0) != (d[b] >= 0)) points[k++] = p[a] + (p[b] - p[a]) * (d[a] / (d[a] - d[b]));
        }
    } else {
        // Polyhedron: each edge of its faces once (its two faces run it both ways).
        for (uint f = start; f < end && k < MVSectionMaxPoints; f++) {
            uint face = nodes[f] & 0x7FFFFFFFu;
            uint first = faceOffsets[face], last = faceOffsets[face + 1];
            for (uint j = first; j < last && k < MVSectionMaxPoints; j++) {
                uint a = faceNodes[j], b = faceNodes[j + 1 < last ? j + 1 : first];
                if (a >= b) continue;
                float3 pa = float3(positions[a]), pb = float3(positions[b]);
                float da = dot(n, pa) - w, db = dot(n, pb) - w;
                if ((da >= 0) != (db >= 0)) points[k++] = pa + (pb - pa) * (da / (da - db));
            }
        }
    }
    if (k < 3) return;

    // A convex cell's cut is convex: corners in order of angle around their center.
    float3 center = 0;
    for (uint i = 0; i < k; i++) center += points[i];
    center /= float(k);
    float3 helper = abs(n.z) < 0.9 ? float3(0, 0, 1) : float3(1, 0, 0);
    float3 bu = normalize(cross(helper, n)), bv = cross(n, bu);
    float angles[MVSectionMaxPoints];
    for (uint i = 0; i < k; i++) angles[i] = atan2(dot(points[i] - center, bv), dot(points[i] - center, bu));
    for (uint i = 1; i < k; i++) {
        float a = angles[i];
        float3 p = points[i];
        uint j = i;
        for (; j > 0 && angles[j - 1] > a; j--) {
            angles[j] = angles[j - 1];
            points[j] = points[j - 1];
        }
        angles[j] = a;
        points[j] = p;
    }

    uint count = k - 2;
    uint first = atomic_fetch_add_explicit(&control[MVSectionControlTriangles], count, memory_order_relaxed);
    if (first + count > u.capacity) return; // counted: the output grows and the cut runs again
    for (uint i = 1; i <= count; i++) {
        device MVSectionTriangle &t = triangles[first + i - 1];
        float3 c[3] = { points[0], points[i], points[i + 1] };
        for (uint v = 0; v < 3; v++) {
            t.positions[v * 3] = c[v].x;
            t.positions[v * 3 + 1] = c[v].y;
            t.positions[v * 3 + 2] = c[v].z;
        }
        t.cell = cell;
        // Fan diagonals aren't the cell's edges: 0–1 except the first triangle, 2–0 except the last.
        t.flags = (i != 1 ? MVTriangleCut01 : 0) | (i + 1 != k - 1 ? MVTriangleCut20 : 0);
    }
}

kernel void section_finish(device uint *control [[buffer(MVSectionBufferControl)]],
                           constant MVSectionUniforms &u [[buffer(MVSectionBufferUniforms)]]) {
    control[MVSectionControlDraw] = min(control[MVSectionControlTriangles], u.capacity) * 3;
}

// Shared by the cut, the fill and the outline.

/// Light on the plane, from both sides, softer than the surfaces: a cut reads as a flat cross-section.
static half planeLight(bool frontFacing, constant MVSectionUniforms &section, constant MVFrameUniforms &frame) {
    half3 n = half3(section.plane.xyz) * (frontFacing ? 1.0h : -1.0h);
    return 0.45h + 0.45h * abs(dot(n, half3(frame.keyLight.xyz))) + 0.15h * abs(dot(n, half3(frame.fillLight.xyz)));
}

/// Selected parts lighter, the part under the pointer a little (as the surfaces' `partHighlight`).
static half3 partTint(half3 color, uint flags) {
    if (flags & MVPartFlagSelected) return mix(color, half3(1), 0.3h);
    if (flags & MVPartFlagHovered) return mix(color, half3(1), 0.15h);
    return color;
}

/// Clipped by the other planes only (several sections): on its own plane, a cut or fill would
/// flicker against its own clip distance.
#define SetOthersClip(out, p, section) \
    for (int k = 0; k < MVClipPlaneCount; k++) \
        out.clip[k] = uint(k) == section.options.w ? 1 : MVClipDistance(p, frame, k)

/// A corner of the plane's square (triangle-strip order) and its −1…1 coordinates.
static float3 squareCorner(uint vertexID, constant MVSectionUniforms &section, thread float2 &uv) {
    const float2 corners[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
    uv = corners[vertexID];
    return section.square[0].xyz + section.square[1].xyz * uv.x + section.square[2].xyz * uv.y;
}

// The cut, drawn from the kernels' output: flat on the plane, lit as seen, with the cells' edges.

struct CutFragment {
    float4 position [[position]];
    uint cell [[flat]];
    uint flags [[flat]];
};

/// The vertex shaders' output: the same, with the Section tool's clip distances (a fragment can't
/// take them in).
struct CutFragmentVertex {
    float4 position [[position]];
    uint cell [[flat]];
    uint flags [[flat]];
    float clip [[clip_distance]] [MVClipPlaneCount];
};

struct CutOutput {
    float4 color [[color(MVAttachmentColor)]];
    uint2 id [[color(MVAttachmentPartID)]];
};

vertex CutFragmentVertex section_cut_vertex(uint vertexID [[vertex_id]],
                                      const device MVSectionTriangle *triangles [[buffer(MVBufferSectionTriangles)]],
                                      constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                      constant MVSectionUniforms &section [[buffer(MVBufferSection)]],
                                      constant float4x4 &volume [[buffer(MVBufferVolumeTransform)]]) {
    const device MVSectionTriangle &t = triangles[vertexID / 3];
    uint c = vertexID % 3;
    CutFragmentVertex out;
    // Cut in the cells' own coordinates, shown where the Edit tool moved the model.
    float3 p = (volume * float4(t.positions[c * 3], t.positions[c * 3 + 1], t.positions[c * 3 + 2], 1)).xyz;
    out.position = frame.viewProjection * float4(p, 1);
    SetOthersClip(out, p, section);
    out.cell = t.cell;
    out.flags = t.flags;
    return out;
}

fragment CutOutput section_cut_fragment(CutFragment in [[stage_in]],
                                        float3 barycentric [[barycentric_coord]],
                                        bool frontFacing [[front_facing]],
                                        constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                        constant MVSectionUniforms &section [[buffer(MVBufferSection)]],
                                        constant MVQualityUniforms &quality [[buffer(MVBufferQuality)]],
                                        const device float *qualityValues [[buffer(MVBufferQualityValues)]]) {
    // The cells' edges, whatever the Mesh Edges button says: that's what a cut is for.
    float3 pixels = barycentric / max(fwidth(barycentric), 1e-6);
    // Cell Quality (DESIGN.md §8.10): the cut colored by the measure, or only its bad cells.
    half3 base = half3(section.color.rgb);
    if (quality.mode != 0) {
        float value = qualityValues[in.cell];
        if ((quality.mode & MVQualityShowBadOnly) && !MVQualityIsBad(value, quality)) discard_fragment();
        if ((quality.mode & MVQualityShowColors) && !MVQualityIsSkipped(value)) base = half3(MVQualityColor(value, quality));
    }
    half3 color = base * planeLight(frontFacing, section, frame);
    pixels += float3((in.flags & MVTriangleCut12) ? 1e9 : 0, (in.flags & MVTriangleCut20) ? 1e9 : 0,
                     (in.flags & MVTriangleCut01) ? 1e9 : 0);
    float distance = min(pixels.x, min(pixels.y, pixels.z));
    float edge = 1 - smoothstep(section.style.x - 0.5, section.style.x + 0.5, distance);
    color = mix(color, color * half(1 - section.style.y), half(edge));
    CutOutput out;
    out.color = float4(float3(color), 1);
    out.id = uint2(0, MVPickSectionBit | (in.cell + 1));
    return out;
}

struct SquareFragment {
    float4 position [[position]];
    float2 uv; // −1…1 across the square
};

// The fill of surface models (no cells): as the surfaces are drawn, each layer (in front or hidden)
// flips its part's stencil bit per sample. Where a bit is odd, the plane point on that pixel's ray
// is inside material of a part with that bit (any orientation, holes, hollow walls, nested parts).
// The plane is then drawn there, once per bit, at its own depth, flat, in the color of the part
// cut: the one of that bit whose box holds the point. Most pixels take the part right behind the
// cut (read from the tile: its own far wall); where that's another part (tessellation gaps,
// overlapping parts), the smallest box of the bit holding the point; the part behind if none does
// (a bit with too many parts to search). Never the surface behind just because it's behind:
// that showed the shapes behind the cut, which looked like faces left in front of it.

struct FillFragment {
    float4 position [[position]];
    float3 point; // on the plane, model-relative
};

/// The vertex shaders' output: the same, with the Section tool's clip distances (a fragment can't
/// take them in).
struct FillFragmentVertex {
    float4 position [[position]];
    float3 point; // on the plane, model-relative
    float clip [[clip_distance]] [MVClipPlaneCount];
};

vertex FillFragmentVertex section_fill_vertex(uint vertexID [[vertex_id]],
                                        constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                        constant MVSectionUniforms &section [[buffer(MVBufferSection)]]) {
    float2 uv;
    float3 p = squareCorner(vertexID, section, uv);
    FillFragmentVertex out;
    out.position = frame.viewProjection * float4(p, 1); // its own depth (clamped, not clipped: see the encoder)
    out.point = p;
    SetOthersClip(out, p, section);
    return out;
}

struct FillOutput {
    float4 color [[color(MVAttachmentColor)]];
    uint2 id [[color(MVAttachmentPartID)]];
};

/// The part cut at `p` among this bit's parts (+ 1), or 0 if no box holds it.
static uint cutPart(float3 p, uint behind, constant MVSectionUniforms &section, const device MVFillPart *candidates) {
    uint best = 0;
    float smallest = INFINITY;
    for (uint i = section.options.y, end = section.options.y + section.options.z; i < end; i++) {
        MVFillPart c = candidates[i];
        if (any(p < c.low.xyz) || any(p > c.high.xyz)) continue;
        if (c.part + 1 == behind) return behind;
        if (c.low.w < smallest) {
            smallest = c.low.w;
            best = c.part + 1;
        }
    }
    return best;
}

fragment FillOutput section_fill_fragment(FillFragment in [[stage_in]],
                                          bool frontFacing [[front_facing]],
                                          uint2 behind [[color(MVAttachmentPartID)]],
                                          const device MVPart *parts [[buffer(MVBufferParts)]],
                                          const device MVFillPart *candidates [[buffer(MVBufferFillParts)]],
                                          constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                          constant MVSectionUniforms &section [[buffer(MVBufferSection)]]) {
    half light = planeLight(frontFacing, section, frame);
    FillOutput out;
    uint part = 0;
    if (section.options.x == 0) {
        // Only surfaces are drawn before the fill, and each writes its element (+ 1): 0 is nothing.
        uint surface = behind.y != 0 ? behind.x : 0;
        part = cutPart(in.point, surface, section, candidates);
        if (part == 0) part = surface; // a bit with too many parts to search
    }
    // A CFD domain, or no part found: the cut's own color, no part; the section bit with no cell
    // says it's the cut, not the background (Measure picks it).
    if (part == 0) {
        out.color = float4(float3(half3(section.color.rgb) * light), 1);
        out.id = uint2(0, MVPickSectionBit);
        return out;
    }
    MVPart row = parts[part - 1];
    half3 color = partTint(half3(row.color.rgb) * half(section.color.a) * light, row.flags);
    out.color = float4(float3(color), 1);
    out.id = uint2(part, 0); // the part, no element: the fill isn't a face of the file
    return out;
}

// The outline of the fill, where the plane meets each part: a full-screen pass over the finished
// image (scissored to the model), like a feature edge centered on the border between a part's
// fill and anything else (another part's fill, a surface, the background), from the pick image.

/// The fill's part + 1 at a pixel (the fill writes no element), else 0.
static uint fillAt(texture2d<uint, access::read> partIDs, int2 q, int2 size) {
    uint2 id = partIDs.read(uint2(clamp(q, int2(0), size - 1))).rg;
    return id.y == 0 ? (id.x & ~MVPartIDSelectedBit) : 0;
}

/// A pixel of fill with at most 3 of its 8 neighbours in the same part: a stray pixel (gaps in a
/// tessellation flip a bit), not a cut.
static bool isSpeckle(texture2d<uint, access::read> partIDs, int2 q, uint part, int2 size) {
    int same = 0;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            if ((dx != 0 || dy != 0) && fillAt(partIDs, q + int2(dx, dy), size) == part) same++;
        }
    }
    return same <= 3;
}

struct OutlineFragment {
    float4 position [[position]]; // from background_vertex: one triangle over the screen
};

fragment float4 section_outline_fragment(OutlineFragment in [[stage_in]],
                                         texture2d<uint, access::read> partIDs [[texture(0)]],
                                         const device MVPart *parts [[buffer(MVBufferParts)]],
                                         constant MVCutOutlineUniforms &outline [[buffer(1)]]) {
    int2 p = int2(in.position.xy);
    int2 size = int2(partIDs.get_width(), partIDs.get_height());
    uint here = fillAt(partIDs, p, size);
    // The nearest pixel of another kind; the border runs along its side, half a pixel off.
    int r = int(ceil(outline.halfWidth + 1));
    int nearest = 2 * r * r + 1; // squared, in pixels
    uint other = 0;
    int2 at = p;
    for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
            int d = dx * dx + dy * dy;
            if (d >= nearest) continue;
            uint there = fillAt(partIDs, p + int2(dx, dy), size);
            if (there != here) {
                nearest = d;
                other = there;
                at = p + int2(dx, dy);
            }
        }
    }
    float distance = sqrt(float(nearest)) - 0.5;
    float alpha = 1 - smoothstep(outline.halfWidth - 0.5, outline.halfWidth + 0.5, distance);
    // The part whose fill this border bounds (this pixel's, else the other side's).
    uint part = here != 0 ? here : other;
    int2 q = here != 0 ? p : at;
    if (alpha <= 0 || part == 0 || isSpeckle(partIDs, q, part, size)) discard_fragment();
    MVPart row = parts[part - 1];
    half3 color = partTint(half3(row.color.rgb) * half(1 - outline.darkness), row.flags);
    return float4(float3(color), alpha);
}

// The plane's square: a thin border and a faint fill, over everything (it's a handle), never in
// the pick image.

vertex SquareFragment section_square_vertex(uint vertexID [[vertex_id]],
                                            constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                            constant MVSectionUniforms &section [[buffer(MVBufferSection)]]) {
    float2 uv;
    float3 p = squareCorner(vertexID, section, uv);
    SquareFragment out;
    out.position = frame.viewProjection * float4(p, 1);
    // A fixed depth inside the range, so no corner is cut by the near or far plane; the square
    // isn't depth tested against the model by its own depth (see `encodeSection`).
    out.position.z = section.square[0].w * out.position.w;
    out.uv = uv;
    return out;
}

fragment float4 section_square_fragment(SquareFragment in [[stage_in]],
                                        constant MVSectionUniforms &section [[buffer(MVBufferSection)]]) {
    float2 toEdge = (1 - abs(in.uv)) / max(fwidth(in.uv), 1e-6); // pixels to each pair of sides
    float distance = min(toEdge.x, toEdge.y);
    float border = section.style.w > 0 ? 1 - smoothstep(section.style.w - 0.5, section.style.w + 0.5, distance) : 0;
    float alpha = max(border * 0.9, section.style.z);
    if (alpha <= 0) discard_fragment();
    return float4(section.color.rgb, alpha);
}
