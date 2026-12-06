#include <metal_stdlib>
#include "../../MeshShaderTypes/include/MeshShaderTypes.h"
using namespace metal;

// The Contour tool's gradient (DESIGN.md §8.12): the field's gradient along the surface, per
// triangle from its corners' values (exact for a linear field), averaged at each node weighted by
// the triangles' areas; its magnitude is what Gradient colors by. Cell values are first averaged
// at the nodes the same way. One thread per triangle, then one per node; sums by float atomics.

/// The corners' positions and drawn nodes of a triangle.
static void corners(uint t, const device packed_float3 *positions, const device uint *indices,
                    const device uint *vertexNodes, thread uint3 &nodes, thread float3 *p) {
    for (uint k = 0; k < 3; k++) {
        nodes[k] = vertexNodes[indices[t * 3 + k]];
        p[k] = float3(positions[nodes[k]]);
    }
}

static void add(device atomic_float *sums, uint node, float4 v) {
    for (uint k = 0; k < 4; k++) atomic_fetch_add_explicit(&sums[node * 4 + k], v[k], memory_order_relaxed);
}

/// Cell values (one per triangle) to the nodes: Σ area × value and Σ area.
kernel void contour_cells_to_nodes(uint t [[thread_position_in_grid]],
                                   constant MVContourKernelUniforms &u [[buffer(MVContourBufferUniforms)]],
                                   const device packed_float3 *positions [[buffer(MVContourBufferPositions)]],
                                   const device uint *indices [[buffer(MVContourBufferIndices)]],
                                   const device uint *vertexNodes [[buffer(MVContourBufferVertexNodes)]],
                                   const device float *values [[buffer(MVContourBufferValues)]],
                                   device atomic_float *sums [[buffer(MVContourBufferSums)]]) {
    if (t >= u.triangleCount) return;
    float v = values[t];
    if (MVContourMissing(v)) return;
    uint3 nodes;
    float3 p[3];
    corners(t, positions, indices, vertexNodes, nodes, p);
    float area = 0.5f * length(cross(p[1] - p[0], p[2] - p[0]));
    if (!(area > 0)) return;
    for (uint k = 0; k < 3; k++) add(sums, nodes[k], float4(v * area, 0, 0, area));
}

/// Σ area × value / Σ area at each node (NaN where no triangle had a value); the sums cleared.
kernel void contour_node_average(uint n [[thread_position_in_grid]],
                                 constant MVContourKernelUniforms &u [[buffer(MVContourBufferUniforms)]],
                                 device float4 *sums [[buffer(MVContourBufferSums)]],
                                 device float *output [[buffer(MVContourBufferOutput)]]) {
    if (n >= u.nodeCount) return;
    float4 s = sums[n];
    output[n] = s.w > 0 ? s.x / s.w : as_type<float>(0x7FC00000u);
    sums[n] = float4(0);
}

/// A triangle's gradient (in its plane) times its area, and its area, added to `total`.
static void addGradient(float3 p0, float3 p1, float3 p2, float f0, float f1, float f2, thread float4 &total) {
    float3 e1 = p1 - p0, e2 = p2 - p0;
    float3 normal = cross(e1, e2);
    float n2 = dot(normal, normal);
    if (!(n2 > 0)) return;
    // ∇f · e1 = f1 − f0 and ∇f · e2 = f2 − f0, with ∇f in the triangle's plane.
    float3 g = ((f1 - f0) * cross(e2, normal) + (f2 - f0) * cross(normal, e1)) / n2;
    float area = 0.5f * sqrt(n2);
    total += float4(g * area, area);
}

static bool sameFace(uint t, uint triangleCount, const device uint *triangleParts) {
    return t < triangleCount && ((triangleParts[t] >> MVTriangleFlagsShift) & MVTriangleSameFace) != 0;
}

/// Each triangle's gradient (in its plane), added at its corners weighted by its area. A quad
/// (a face of two triangles) is one cell: its first triangle adds the gradient of all four
/// triangles its corners make (both ways to cut it) to all four corners, so the diagonal the file
/// was cut along doesn't show; its second triangle adds nothing.
kernel void contour_gradient_triangles(uint t [[thread_position_in_grid]],
                                       constant MVContourKernelUniforms &u [[buffer(MVContourBufferUniforms)]],
                                       const device packed_float3 *positions [[buffer(MVContourBufferPositions)]],
                                       const device uint *indices [[buffer(MVContourBufferIndices)]],
                                       const device uint *vertexNodes [[buffer(MVContourBufferVertexNodes)]],
                                       const device float *values [[buffer(MVContourBufferValues)]],
                                       device atomic_float *sums [[buffer(MVContourBufferSums)]],
                                       const device uint *triangleParts [[buffer(MVContourBufferTriangleParts)]]) {
    if (t >= u.triangleCount) return;
    bool continues = sameFace(t, u.triangleCount, triangleParts);
    bool quadFirst = !continues && sameFace(t + 1, u.triangleCount, triangleParts)
        && !sameFace(t + 2, u.triangleCount, triangleParts);
    bool quadSecond = continues && t > 0 && !sameFace(t - 1, u.triangleCount, triangleParts)
        && !sameFace(t + 1, u.triangleCount, triangleParts);
    if (quadSecond) return;
    uint3 nodes;
    float3 p[3];
    corners(t, positions, indices, vertexNodes, nodes, p);
    float f0 = values[nodes[0]], f1 = values[nodes[1]], f2 = values[nodes[2]];
    if (MVContourMissing(f0) || MVContourMissing(f1) || MVContourMissing(f2)) return;
    if (quadFirst) {
        uint3 other;
        float3 q[3];
        corners(t + 1, positions, indices, vertexNodes, other, q);
        // The second triangle's corner that isn't in the first, then the first's corners around.
        uint d = ~0u;
        float3 dp = 0;
        for (uint k = 0; k < 3 && d == ~0u; k++) {
            if (other[k] != nodes[0] && other[k] != nodes[1] && other[k] != nodes[2]) { d = other[k]; dp = q[k]; }
        }
        uint tip = ~0u;
        for (uint k = 0; k < 3 && tip == ~0u; k++) {
            if (nodes[k] != other[0] && nodes[k] != other[1] && nodes[k] != other[2]) tip = k;
        }
        float fd = d == ~0u ? 0 : values[d];
        if (d != ~0u && tip != ~0u && !MVContourMissing(fd)) {
            // The cell around: ring[0..3]
            uint ringNodes[4] = {nodes[(tip + 2) % 3], nodes[tip], nodes[(tip + 1) % 3], d};
            float3 ringPositions[4] = {p[(tip + 2) % 3], p[tip], p[(tip + 1) % 3], dp};
            float ringValues[4] = {tip == 0 ? f2 : tip == 1 ? f0 : f1, tip == 0 ? f0 : tip == 1 ? f1 : f2,
                                   tip == 0 ? f1 : tip == 1 ? f2 : f0, fd};
            float4 total = 0;
            for (uint k = 0; k < 4; k++) {
                uint i = k, j = (k + 1) % 4, l = (k + 2) % 4;
                // Triangles (k, k + 1, k + 2) around the ring: two per way of cutting the quad.
                addGradient(ringPositions[i], ringPositions[j], ringPositions[l],
                            ringValues[i], ringValues[j], ringValues[l], total);
            }
            if (total.w > 0) for (uint k = 0; k < 4; k++) add(sums, ringNodes[k], total);
            return;
        }
    }
    float4 total = 0;
    addGradient(p[0], p[1], p[2], f0, f1, f2, total);
    if (total.w > 0) for (uint k = 0; k < 3; k++) add(sums, nodes[k], total);
}

/// The gradient's magnitude at each node (NaN where no triangle had one).
kernel void contour_gradient_nodes(uint n [[thread_position_in_grid]],
                                   constant MVContourKernelUniforms &u [[buffer(MVContourBufferUniforms)]],
                                   const device float4 *sums [[buffer(MVContourBufferSums)]],
                                   device float *output [[buffer(MVContourBufferOutput)]]) {
    if (n >= u.nodeCount) return;
    float4 s = sums[n];
    output[n] = s.w > 0 ? length(s.xyz / s.w) : as_type<float>(0x7FC00000u);
}

/// One component (`reserved[0]`: x, y or z) of the gradient at each node (NaN where no triangle had one).
kernel void contour_gradient_component(uint n [[thread_position_in_grid]],
                                       constant MVContourKernelUniforms &u [[buffer(MVContourBufferUniforms)]],
                                       const device float4 *sums [[buffer(MVContourBufferSums)]],
                                       device float *output [[buffer(MVContourBufferOutput)]]) {
    if (n >= u.nodeCount) return;
    float4 s = sums[n];
    output[n] = s.w > 0 ? s[min(u.reserved[0], 2u)] / s.w : as_type<float>(0x7FC00000u);
}
