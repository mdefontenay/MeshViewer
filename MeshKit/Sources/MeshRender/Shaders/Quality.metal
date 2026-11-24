#include <metal_stdlib>
#include "../../MeshShaderTypes/include/MeshShaderTypes.h"
using namespace metal;

// Cell Quality (DESIGN.md §8.10): one measure per cell into a float buffer, then the histogram,
// the bad cells' count, their box and their faces, all from that buffer. The formulas and tables
// are CellQuality's (MeshCore), in float. Every kernel runs MVQualityGroupSize threads per group
// over a grid of `groups` groups, each thread looping over the cells, so the sums need few atomics.

// MARK: - Tables (CGNS corner order)

constant uchar kEdgeCount[4] = {6, 8, 9, 12};
constant uchar kEdges[4][12][2] = {
    {{0, 1}, {0, 2}, {0, 3}, {1, 2}, {1, 3}, {2, 3}},
    {{0, 1}, {1, 2}, {2, 3}, {3, 0}, {0, 4}, {1, 4}, {2, 4}, {3, 4}},
    {{0, 1}, {1, 2}, {2, 0}, {3, 4}, {4, 5}, {5, 3}, {0, 3}, {1, 4}, {2, 5}},
    {{0, 1}, {1, 2}, {2, 3}, {3, 0}, {4, 5}, {5, 6}, {6, 7}, {7, 4}, {0, 4}, {1, 5}, {2, 6}, {3, 7}},
};
constant uchar kFaceCount[4] = {4, 5, 5, 6};
/// Outward; a triangle's fourth corner is 255.
constant uchar kFaces[4][6][4] = {
    {{0, 2, 1, 255}, {0, 1, 3, 255}, {1, 2, 3, 255}, {0, 3, 2, 255}},
    {{0, 3, 2, 1}, {0, 1, 4, 255}, {1, 2, 4, 255}, {2, 3, 4, 255}, {3, 0, 4, 255}},
    {{0, 2, 1, 255}, {3, 4, 5, 255}, {0, 1, 4, 3}, {1, 2, 5, 4}, {2, 0, 3, 5}},
    {{0, 3, 2, 1}, {4, 5, 6, 7}, {0, 1, 5, 4}, {1, 2, 6, 5}, {2, 3, 7, 6}, {3, 0, 4, 7}},
};
constant uchar kCornerCount[4] = {4, 4, 6, 8}; // pyramids: base corners only
constant uchar kCornerNodes[4] = {4, 5, 6, 8};
constant uchar kCorners[4][8][3] = {
    {{1, 2, 3}, {2, 0, 3}, {0, 1, 3}, {0, 2, 1}},
    {{1, 3, 4}, {2, 0, 4}, {3, 1, 4}, {0, 2, 4}},
    {{1, 2, 3}, {2, 0, 4}, {0, 1, 5}, {5, 4, 0}, {3, 5, 1}, {4, 3, 2}},
    {{1, 3, 4}, {2, 0, 5}, {3, 1, 6}, {0, 2, 7}, {7, 5, 0}, {4, 6, 1}, {5, 7, 2}, {6, 4, 3}},
};
constant float kJacobianScale[4] = {1.41421356f, 1.41421356f, 1.15470054f, 1.0f};
constant float kAspectRatioCap = 1e9f;

// MARK: - Measures

/// Equiangle skewness of a triangle or quadrilateral; 1 with an edge of length zero.
static float faceSkewness(thread const float3 *q, int n) {
    float ideal = n == 3 ? 60.0f : 90.0f;
    float smallest = 180, largest = 0;
    for (int k = 0; k < n; k++) {
        float3 a = q[(k + 1) % n] - q[k], b = q[(k + n - 1) % n] - q[k];
        float lengths = length(a) * length(b);
        if (!(lengths > 0)) return 1;
        float angle = acos(clamp(dot(a, b) / lengths, -1.0f, 1.0f)) * 57.2957795f;
        smallest = min(smallest, angle);
        largest = max(largest, angle);
    }
    return saturate(max((largest - ideal) / (180 - ideal), (ideal - smallest) / ideal));
}

static float3 vectorArea(thread const float3 *q, int n) {
    return n == 3 ? cross(q[1] - q[0], q[2] - q[0]) * 0.5f : cross(q[2] - q[0], q[3] - q[1]) * 0.5f;
}

static float unitDeterminant(float3 a, float3 b, float3 c) {
    float lengths = length(a) * length(b) * length(c);
    return lengths > 0 ? dot(a, cross(b, c)) / lengths : 0;
}

static float aspectRatio(float shortest, float longest) {
    return shortest > 0 ? min(longest / shortest, kAspectRatioCap) : kAspectRatioCap;
}

/// A fixed-type cell's signed volume.
static float cellVolume(thread const float3 *p, uint t) {
    float3 center = 0;
    for (uint i = 0; i < kCornerNodes[t]; i++) center += p[i];
    center /= float(kCornerNodes[t]);
    float volume = 0;
    for (uint f = 0; f < kFaceCount[t]; f++) {
        int n = kFaces[t][f][3] == 255 ? 3 : 4;
        float3 q[4];
        float3 faceCenter = 0;
        for (int k = 0; k < n; k++) { q[k] = p[kFaces[t][f][k]]; faceCenter += q[k]; }
        volume += dot(faceCenter / float(n) - center, vectorArea(q, n));
    }
    return volume / 3;
}

static float cellMeasure(thread const float3 *p, uint t, uint metric) {
    switch (metric) {
        case MVQualityMetricSkewness: {
            float skew = 0;
            for (uint f = 0; f < kFaceCount[t]; f++) {
                int n = kFaces[t][f][3] == 255 ? 3 : 4;
                float3 q[4];
                for (int k = 0; k < n; k++) q[k] = p[kFaces[t][f][k]];
                skew = max(skew, faceSkewness(q, n));
            }
            return skew;
        }
        case MVQualityMetricAspectRatio: {
            float shortest = INFINITY, longest = 0;
            for (uint e = 0; e < kEdgeCount[t]; e++) {
                float l = distance(p[kEdges[t][e][0]], p[kEdges[t][e][1]]);
                shortest = min(shortest, l);
                longest = max(longest, l);
            }
            return aspectRatio(shortest, longest);
        }
        case MVQualityMetricScaledJacobian: {
            float jacobian = INFINITY;
            for (uint k = 0; k < kCornerCount[t]; k++) {
                jacobian = min(jacobian, unitDeterminant(p[kCorners[t][k][0]] - p[k], p[kCorners[t][k][1]] - p[k],
                                                         p[kCorners[t][k][2]] - p[k]));
            }
            return min(jacobian * kJacobianScale[t], 1.0f);
        }
        default:
            return cellVolume(p, t);
    }
}

/// A triangle's or quadrilateral's measure; `reference.w` 1: signed against `reference.xyz`.
static float surfaceMeasure(thread const float3 *p, int n, uint metric, float4 reference, thread float &area) {
    float3 vector = vectorArea(p, n);
    float3 normal = reference.w > 0 ? reference.xyz : (length(vector) > 0 ? normalize(vector) : float3(0));
    area = reference.w > 0 ? dot(vector, normal) : length(vector);
    switch (metric) {
        case MVQualityMetricSkewness:
            return faceSkewness(p, n);
        case MVQualityMetricAspectRatio: {
            float shortest = INFINITY, longest = 0;
            for (int k = 0; k < n; k++) {
                float l = distance(p[k], p[(k + 1) % n]);
                shortest = min(shortest, l);
                longest = max(longest, l);
            }
            return aspectRatio(shortest, longest);
        }
        case MVQualityMetricScaledJacobian: {
            float jacobian = INFINITY;
            for (int k = 0; k < n; k++) {
                float3 next = p[(k + 1) % n] - p[k], previous = p[(k + n - 1) % n] - p[k];
                float lengths = length(next) * length(previous);
                jacobian = min(jacobian, lengths > 0 ? dot(cross(next, previous), normal) / lengths : 0.0f);
            }
            if (n == 3) jacobian *= 1.15470054f;
            return min(jacobian, 1.0f);
        }
        default:
            return area;
    }
}

// MARK: - Sums over a threadgroup

/// What one thread found; added over its threadgroup, then once per group into the stats.
struct Partial {
    float low = INFINITY;
    float high = -INFINITY;
    float sum = 0;
    uint checked = 0;
    uint inverted = 0;

    void add(float value, bool isInverted) {
        low = min(low, value);
        high = max(high, value);
        sum += value;
        checked++;
        inverted += isInverted ? 1 : 0;
    }
};

static void reduce(Partial mine, device MVQualityStats &stats, threadgroup float *floats, threadgroup uint *uints,
                   uint lane, uint simd, uint simds) {
    float low = simd_min(mine.low), high = simd_max(mine.high), sum = simd_sum(mine.sum);
    uint checked = simd_sum(mine.checked), inverted = simd_sum(mine.inverted);
    if (lane == 0) {
        floats[simd * 3] = low; floats[simd * 3 + 1] = high; floats[simd * 3 + 2] = sum;
        uints[simd * 2] = checked; uints[simd * 2 + 1] = inverted;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (simd != 0) return;
    for (uint s = 1; s < simds; s++) {
        low = min(low, floats[s * 3]); high = max(high, floats[s * 3 + 1]); sum += floats[s * 3 + 2];
        checked += uints[s * 2]; inverted += uints[s * 2 + 1];
    }
    if (lane != 0 || checked == 0) return;
    atomic_fetch_min_explicit((device atomic_uint *)&stats.low, MVQualityOrdered(low), memory_order_relaxed);
    atomic_fetch_max_explicit((device atomic_uint *)&stats.high, MVQualityOrdered(high), memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_float *)&stats.sum, sum, memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_uint *)&stats.checked, checked, memory_order_relaxed);
    atomic_fetch_add_explicit((device atomic_uint *)&stats.inverted, inverted, memory_order_relaxed);
}

#define QUALITY_THREADS uint gid [[thread_position_in_grid]], uint threads [[threads_per_grid]], \
    uint lane [[thread_index_in_simdgroup]], uint simd [[simdgroup_index_in_threadgroup]], \
    uint simds [[simdgroups_per_threadgroup]]

// MARK: - Kernels

kernel void quality_reset(device MVQualityStats &stats [[buffer(MVQualityBufferStats)]]) {
    stats.low = 0xFFFFFFFFu;
    stats.high = 0;
    stats.sum = 0;
    stats.checked = 0;
    stats.inverted = 0;
    for (uint b = 0; b < MVQualityBinCount; b++) stats.bins[b] = 0;
}

/// One measure of every volume cell; polyhedra are skipped. Inverted: volume ≤ 0, whatever the measure.
kernel void quality_volume(constant MVQualityUniforms &u [[buffer(MVQualityBufferUniforms)]],
                           device MVQualityStats &stats [[buffer(MVQualityBufferStats)]],
                           device float *values [[buffer(MVQualityBufferValues)]],
                           const device packed_float3 *positions [[buffer(MVQualityBufferPositions)]],
                           const device uchar *types [[buffer(MVQualityBufferTypes)]],
                           const device uint *offsets [[buffer(MVQualityBufferOffsets)]],
                           const device uint *nodes [[buffer(MVQualityBufferNodes)]],
                           QUALITY_THREADS) {
    threadgroup float floats[MVQualityGroupSize / 32 * 3];
    threadgroup uint uints[MVQualityGroupSize / 32 * 2];
    Partial mine;
    for (uint c = gid; c < u.cellCount; c += threads) {
        uint t = types[c];
        if (t > 3) { values[c] = as_type<float>(MVQualitySkipped); continue; }
        uint first = offsets[c];
        float3 p[8];
        for (uint i = 0; i < kCornerNodes[t]; i++) p[i] = float3(positions[nodes[first + i]]);
        float volume = cellVolume(p, t);
        float value = u.metric == MVQualityMetricSize ? volume : cellMeasure(p, t, u.metric);
        values[c] = value;
        mine.add(value, !(volume > 0));
    }
    reduce(mine, stats, floats, uints, lane, simd, simds);
}

/// One measure of every surface cell (4 corners each, a triangle's fourth MVQualityNoCell).
kernel void quality_surface(constant MVQualityUniforms &u [[buffer(MVQualityBufferUniforms)]],
                            device MVQualityStats &stats [[buffer(MVQualityBufferStats)]],
                            device float *values [[buffer(MVQualityBufferValues)]],
                            const device packed_float3 *positions [[buffer(MVQualityBufferPositions)]],
                            const device uint *corners [[buffer(MVQualityBufferNodes)]],
                            QUALITY_THREADS) {
    threadgroup float floats[MVQualityGroupSize / 32 * 3];
    threadgroup uint uints[MVQualityGroupSize / 32 * 2];
    Partial mine;
    for (uint c = gid; c < u.cellCount; c += threads) {
        uint4 q = uint4(corners[c * 4], corners[c * 4 + 1], corners[c * 4 + 2], corners[c * 4 + 3]);
        if (q.x == MVQualityNoCell) { values[c] = as_type<float>(MVQualitySkipped); continue; }
        int n = q.w == MVQualityNoCell ? 3 : 4;
        float3 p[4] = {float3(positions[q.x]), float3(positions[q.y]), float3(positions[q.z]), float3(0)};
        if (n == 4) p[3] = float3(positions[q.w]);
        float area;
        float value = surfaceMeasure(p, n, u.metric, u.reference, area);
        values[c] = value;
        mine.add(value, u.reference.w > 0 && !(area > 0));
    }
    reduce(mine, stats, floats, uints, lane, simd, simds);
}

/// The scale the histogram and the colors share, from the measured range (QualityScale.make).
static float3 qualityScale(uint metric, device const MVQualityStats &stats) {
    float low = MVQualityUnordered(stats.low), high = MVQualityUnordered(stats.high);
    bool any = stats.checked > 0;
    switch (metric) {
        case MVQualityMetricSkewness: return float3(0, 1, 0);
        case MVQualityMetricScaledJacobian: return float3(-1, 1, 0);
        case MVQualityMetricAspectRatio: return float3(0, max(log10(max(any ? high : 1.0f, 1.0f)), 1.0f), 1);
        default:
            if (!any) return float3(0, 1, 0);
            if (high > low) return float3(low, high, 0);
            float pad = max(abs(low) * 0.5f, 1e-30f);
            return float3(low - pad, high + pad, 0);
    }
}

kernel void quality_histogram(constant MVQualityUniforms &u [[buffer(MVQualityBufferUniforms)]],
                              device MVQualityStats &stats [[buffer(MVQualityBufferStats)]],
                              const device float *values [[buffer(MVQualityBufferValues)]],
                              uint gid [[thread_position_in_grid]], uint threads [[threads_per_grid]],
                              uint local [[thread_index_in_threadgroup]]) {
    threadgroup atomic_uint bins[MVQualityBinCount];
    if (local < MVQualityBinCount) atomic_store_explicit(&bins[local], 0, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float3 scale = qualityScale(u.metric, stats);
    for (uint c = gid; c < u.cellCount; c += threads) {
        float v = values[c];
        if (MVQualityIsSkipped(v)) continue;
        uint b = min(uint(MVQualityPosition(v, scale.x, scale.y, scale.z > 0) * MVQualityBinCount), MVQualityBinCount - 1u);
        atomic_fetch_add_explicit(&bins[b], 1, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (local < MVQualityBinCount) {
        uint count = atomic_load_explicit(&bins[local], memory_order_relaxed);
        if (count > 0) atomic_fetch_add_explicit((device atomic_uint *)&stats.bins[local], count, memory_order_relaxed);
    }
}

kernel void quality_reset_count(device MVQualityStats &stats [[buffer(MVQualityBufferStats)]]) {
    stats.bad = 0;
    stats.triangles = 0;
    for (uint k = 0; k < 3; k++) { stats.box[k] = 0xFFFFFFFFu; stats.box[k + 3] = 0; }
}

kernel void quality_count(constant MVQualityUniforms &u [[buffer(MVQualityBufferUniforms)]],
                          device MVQualityStats &stats [[buffer(MVQualityBufferStats)]],
                          const device float *values [[buffer(MVQualityBufferValues)]],
                          QUALITY_THREADS) {
    threadgroup uint counts[MVQualityGroupSize / 32];
    uint bad = 0;
    for (uint c = gid; c < u.cellCount; c += threads) bad += MVQualityIsBad(values[c], u) ? 1 : 0;
    bad = simd_sum(bad);
    if (lane == 0) counts[simd] = bad;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (simd != 0 || lane != 0) return;
    for (uint s = 1; s < simds; s++) bad += counts[s];
    if (bad > 0) atomic_fetch_add_explicit((device atomic_uint *)&stats.bad, bad, memory_order_relaxed);
}

/// Adds a box (found by one thread) to the stats' box.
static void addBox(float3 low, float3 high, device MVQualityStats &stats, uint lane) {
    low = simd_min(low);
    high = simd_max(high);
    if (lane != 0 || low.x > high.x) return;
    for (uint k = 0; k < 3; k++) {
        atomic_fetch_min_explicit((device atomic_uint *)&stats.box[k], MVQualityOrdered(low[k]), memory_order_relaxed);
        atomic_fetch_max_explicit((device atomic_uint *)&stats.box[k + 3], MVQualityOrdered(high[k]), memory_order_relaxed);
    }
}

/// The bad volume cells' box (Zoom to Bad Cells).
kernel void quality_volume_box(constant MVQualityUniforms &u [[buffer(MVQualityBufferUniforms)]],
                               device MVQualityStats &stats [[buffer(MVQualityBufferStats)]],
                               const device float *values [[buffer(MVQualityBufferValues)]],
                               const device packed_float3 *positions [[buffer(MVQualityBufferPositions)]],
                               const device uchar *types [[buffer(MVQualityBufferTypes)]],
                               const device uint *offsets [[buffer(MVQualityBufferOffsets)]],
                               const device uint *nodes [[buffer(MVQualityBufferNodes)]],
                               uint gid [[thread_position_in_grid]], uint threads [[threads_per_grid]],
                               uint lane [[thread_index_in_simdgroup]]) {
    float3 low = INFINITY, high = -INFINITY;
    for (uint c = gid; c < u.cellCount; c += threads) {
        if (!MVQualityIsBad(values[c], u)) continue;
        uint t = types[c];
        for (uint i = 0, first = offsets[c]; i < kCornerNodes[t]; i++) {
            float3 p = float3(positions[nodes[first + i]]);
            low = min(low, p);
            high = max(high, p);
        }
    }
    addBox(low, high, stats, lane);
}

kernel void quality_surface_box(constant MVQualityUniforms &u [[buffer(MVQualityBufferUniforms)]],
                                device MVQualityStats &stats [[buffer(MVQualityBufferStats)]],
                                const device float *values [[buffer(MVQualityBufferValues)]],
                                const device packed_float3 *positions [[buffer(MVQualityBufferPositions)]],
                                const device uint *corners [[buffer(MVQualityBufferNodes)]],
                                uint gid [[thread_position_in_grid]], uint threads [[threads_per_grid]],
                                uint lane [[thread_index_in_simdgroup]]) {
    float3 low = INFINITY, high = -INFINITY;
    for (uint c = gid; c < u.cellCount; c += threads) {
        if (!MVQualityIsBad(values[c], u)) continue;
        for (uint k = 0; k < 4; k++) {
            uint node = corners[c * 4 + k];
            if (node == MVQualityNoCell) continue;
            float3 p = float3(positions[node]);
            low = min(low, p);
            high = max(high, p);
        }
    }
    addBox(low, high, stats, lane);
}

/// The bad volume cells' faces as triangles (a quadrilateral's two flag their diagonal), for Show
/// Bad Cells. Room is taken per SIMD group with one atomic; what doesn't fit is only counted.
kernel void quality_volume_triangles(constant MVQualityUniforms &u [[buffer(MVQualityBufferUniforms)]],
                                     device MVQualityStats &stats [[buffer(MVQualityBufferStats)]],
                                     const device float *values [[buffer(MVQualityBufferValues)]],
                                     const device uchar *types [[buffer(MVQualityBufferTypes)]],
                                     const device uint *offsets [[buffer(MVQualityBufferOffsets)]],
                                     const device uint *nodes [[buffer(MVQualityBufferNodes)]],
                                     device uint4 *triangles [[buffer(MVQualityBufferTriangles)]],
                                     uint gid [[thread_position_in_grid]], uint threads [[threads_per_grid]]) {
    // A SIMD group's lanes stay together (the grid is a multiple of 32); near the end some are
    // done, and the SIMD sums count only those still active.
    for (uint c = gid; c < u.cellCount; c += threads) {
        uint t = types[c];
        bool bad = t <= 3 && MVQualityIsBad(values[c], u);
        uint count = 0;
        if (bad) for (uint f = 0; f < kFaceCount[t]; f++) count += kFaces[t][f][3] == 255 ? 1 : 2;
        uint total = simd_sum(count);
        if (total == 0) continue;
        uint first = 0;
        if (simd_is_first()) first = atomic_fetch_add_explicit((device atomic_uint *)&stats.triangles, total, memory_order_relaxed);
        uint at = simd_broadcast_first(first) + simd_prefix_exclusive_sum(count);
        if (!bad) continue;
        uint start = offsets[c];
        for (uint f = 0; f < kFaceCount[t]; f++) {
            uint a = nodes[start + kFaces[t][f][0]], b = nodes[start + kFaces[t][f][1]], d = nodes[start + kFaces[t][f][2]];
            if (kFaces[t][f][3] == 255) {
                if (at < u.capacity) triangles[at] = uint4(a, b, d, c);
                at++;
            } else {
                uint e = nodes[start + kFaces[t][f][3]];
                if (at < u.capacity) triangles[at] = uint4(a, b, d, c | (MVTriangleCut20 << 29));
                if (at + 1 < u.capacity) triangles[at + 1] = uint4(a, d, e, c | (MVTriangleCut01 << 29));
                at += 2;
            }
        }
    }
}

kernel void quality_finish(constant MVQualityUniforms &u [[buffer(MVQualityBufferUniforms)]],
                           device MVQualityStats &stats [[buffer(MVQualityBufferStats)]]) {
    stats.draw[0] = min(stats.triangles, u.capacity) * 3;
    stats.draw[1] = 1;
    stats.draw[2] = 0;
    stats.draw[3] = 0;
}

// MARK: - Drawing the bad cells

struct QualityCellFragment {
    float4 position [[position]];
    float3 normal [[flat]];
    uint cell [[flat]];
    uint flags [[flat]];
};

struct QualityCellVertex {
    float4 position [[position]];
    float3 normal [[flat]];
    uint cell [[flat]];
    uint flags [[flat]];
    float clip [[clip_distance]] [MVClipPlaneCount];
};

vertex QualityCellVertex quality_cells_vertex(uint vertexID [[vertex_id]],
                                              const device uint4 *triangles [[buffer(MVBufferSectionTriangles)]],
                                              const device packed_float3 *positions [[buffer(MVBufferPositions)]],
                                              constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                              constant float4x4 &volume [[buffer(MVBufferVolumeTransform)]]) {
    uint4 t = triangles[vertexID / 3];
    float3 a = (volume * float4(float3(positions[t.x]), 1)).xyz;
    float3 b = (volume * float4(float3(positions[t.y]), 1)).xyz;
    float3 c = (volume * float4(float3(positions[t.z]), 1)).xyz;
    uint corner = vertexID % 3;
    float3 p = corner == 0 ? a : (corner == 1 ? b : c);
    QualityCellVertex out;
    out.position = frame.viewProjection * float4(p, 1);
    out.normal = cross(b - a, c - a);
    out.cell = t.w & 0x1FFFFFFFu;
    out.flags = t.w >> 29;
    MVSetClip(out, p);
    return out;
}

struct QualityCellOutput {
    float4 color [[color(MVAttachmentColor)]];
    uint2 id [[color(MVAttachmentPartID)]];
};

fragment QualityCellOutput quality_cells_fragment(QualityCellFragment in [[stage_in]],
                                                  float3 barycentric [[barycentric_coord]],
                                                  bool frontFacing [[front_facing]],
                                                  constant MVFrameUniforms &frame [[buffer(MVBufferFrame)]],
                                                  constant MVQualityUniforms &quality [[buffer(MVBufferQuality)]],
                                                  const device float *values [[buffer(MVBufferQualityValues)]]) {
    float3 base = (quality.mode & MVQualityShowColors) ? MVQualityColor(values[in.cell], quality) : MVQualityRamp(1);
    // Two-sided, flat: a cell's face shows the same from inside and outside.
    float3 n = length(in.normal) > 0 ? normalize(in.normal) : float3(0, 0, 1);
    n = dot(n, frame.viewDirection.xyz) < 0 ? -n : n;
    float light = frame.ambient.r + 0.72 * saturate(dot(n, frame.keyLight.xyz)) + 0.22 * saturate(dot(n, frame.fillLight.xyz));
    float3 color = base * light;
    float3 pixels = barycentric / max(fwidth(barycentric), 1e-6);
    pixels += float3((in.flags & MVTriangleCut12) ? 1e9 : 0, (in.flags & MVTriangleCut20) ? 1e9 : 0,
                     (in.flags & MVTriangleCut01) ? 1e9 : 0);
    float distance = min(pixels.x, min(pixels.y, pixels.z));
    float edge = 1 - smoothstep(quality.edgeHalfWidth - 0.5, quality.edgeHalfWidth + 0.5, distance);
    color = mix(color, color * 0.45, edge);
    QualityCellOutput out;
    out.color = float4(color, 1);
    out.id = uint2(0, MVPickSectionBit | (in.cell + 1));
    return out;
}
