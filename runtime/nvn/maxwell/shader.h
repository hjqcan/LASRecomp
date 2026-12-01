// Maxwell (GM20B) shader translation to Metal Shading Language (macOS) or Vulkan GLSL (Windows; compiled to
// SPIR-V at runtime with shaderc). ShaderKey.glsl selects the dialect; the MSL output does not depend on it.
//
// GLSL contract (what the Vulkan renderer binds):
//  - `#version 460`, entry point `main`. Descriptor set: vertex 0, fragment 1, compute 0.
//  - hardware cbuf k -> binding k: `layout(std140, set=S, binding=k) uniform CB<k> { uvec4 cb<k>[N]; };`
//    (anonymous block). N = max(cbuf_size[k] / 16, highest constant-index vec4 + 1), and at least 4096 when
//    cbuf_dynamic has bit k (the renderer binds up to 64 KB). Register-indexed reads are clamped to N - 1.
//  - global memory (LDG/STG) -> binding GMEM_BUFFER_INDEX (17):
//    `layout(std430, set=S, binding=17) [readonly] buffer GMem { uint w[]; } gmem_;`, 32-bit words relative to
//    maxwell_gmem_base. `readonly` unless the shader stores (needs vertexPipeline/fragmentStoresAndAtomics then);
//    byte / short stores are atomicAnd + atomicOr on the containing word.
//  - rscale table -> binding 18: `uniform RScale { vec4 rscale[65]; };` (std140, the MSL buffer 18 contents).
//  - per-draw tint -> binding 19: `uniform Tint { vec4 ltint[4]; };` (fragment, when uses_tint).
//  - texture slot i (ShaderInfo.tex[i]) -> binding 32 + i, a combined image sampler: sampler1D/2D/3D/Cube/
//    1DArray/2DArray/CubeArray, or its *Shadow variant when tex[i].shadow.
//  - vertex inputs `layout(location=i) in vec4|ivec4|uvec4 a<i>;` (key->attr_kind); varyings: location i =
//    generic attribute i, `vec4 v<i>` (fragment side flat / noperspective as in MSL); `invariant gl_Position`;
//    gl_PointSize when writes_point_size. Fragment outputs `layout(location=rt) out vec4|ivec4|uvec4 c<rt>;`,
//    gl_FragDepth when writes_depth.
//  - clip space exactly as the MSL output (key->flip_y / depth_minus_one epilogue unchanged): the renderer uses
//    a negative-height viewport so Vulkan matches Metal's y-up NDC, clip z in [0, 1].
//  - compute: `layout(local_size_x_id = 0, local_size_y_id = 1, local_size_z_id = 2) in;` (spec constants 0..2).
//  - extensions: GL_EXT_shader_explicit_arithmetic_types_int64 (64-bit carry / address math -> shaderInt64),
//    GL_KHR_shader_subgroup_basic/_shuffle/_shuffle_relative (SHFL, FSWZADD lane: fragment/compute subgroup
//    support), GL_EXT_texture_shadow_lod (explicit-LOD array / cube shadow lookups).
//  - not in GLSL: the maxwell_dbg_vs position dump (buffer 29) is MSL only.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { STAGE_VERTEX = 0, STAGE_FRAGMENT = 1, STAGE_GEOMETRY = 2, STAGE_TESS_CTRL = 3, STAGE_TESS_EVAL = 4,
       STAGE_COMPUTE = 5 };

enum { TEXTYPE_1D, TEXTYPE_2D, TEXTYPE_3D, TEXTYPE_CUBE, TEXTYPE_2D_ARRAY, TEXTYPE_CUBE_ARRAY, TEXTYPE_1D_ARRAY,
       TEXTYPE_BUFFER, TEXTYPE_2D_MS };

typedef struct {
    uint8_t attr_kind[32];  // vertex inputs: 0 float, 1 signed int, 2 unsigned int
    uint8_t rt_kind[8];     // fragment outputs: 0 float, 1 signed int, 2 unsigned int
    bool depth_minus_one;   // NVN depth mode [-1,1]: remap clip z
    bool flip_y;            // lower-left window origin
    bool flip_x;            // mirror the image left to right (mirror mode's scene composite). (In the padding
                            // after flip_y: keys without it hash as before - shader caches stay valid.)
    uint32_t vs_out_mask;   // fragment: varyings the vertex shader provides
    uint8_t glsl;           // emit Vulkan GLSL (see the contract above) instead of MSL
} ShaderKey;

typedef struct {
    uint32_t handle_offset;  // byte offset of the texture handle in the bound texture cbuf
    uint8_t type;            // TEXTYPE_*
    bool shadow, is_array, is_image, bindless;
    uint32_t bindless_cbuf, bindless_offset;
} ShaderTexture;

typedef struct {
    int stage;
    char *msl;              // complete MSL or GLSL source (MSL entry "main0", GLSL "main"); NULL on failure
    uint32_t cbuf_mask;     // hardware constant buffers read
    uint32_t cbuf_size[18];
    uint32_t cbuf_used[18]; // bytes read at fixed offsets (the block's declared end; 0 when indexed with a register)
    uint32_t cbuf_dynamic;  // cbufs indexed with a register: bind the whole buffer
    int ntex;
    ShaderTexture tex[64];
    uint32_t attr_mask;     // vertex: input attributes; fragment: input varyings
    uint32_t out_mask;      // vertex: output varyings; fragment: render targets written
    bool writes_depth, uses_discard, writes_point_size;
    bool uses_gmem;         // global memory access: bind the guest heap at GMEM_BUFFER_INDEX
    bool uses_gmem_map;     // (GLSL compute only) gmem loads look their address up in GMap (uniform, binding
                            // GMAP_BUFFER_INDEX) and read GFast (storage, GFAST_BUFFER_INDEX) - a device-local copy of the
                            // dispatch's storage buffers - when found, stores too (copied back after the dispatch).
                            // runtime/nvn/vulkan/exec.c
    bool uses_gmem_store;   // writes global memory (STG)
    bool uses_tint;        // fragment: reads the per-draw tint (buffer 19, float4[4]) applied to color target 0
    uint16_t ssbo_read;     // storage buffer slots whose binding (address) the shader reads from the driver constants
                            // (c0 0x110 + 16 * i vertex, 0x510 + 16 * i fragment): the slots it actually uses
    bool uses_rscale;       // reads the resolution-scale table (fragment/compute buffer 18): float4 [0] = render
                            // target scale, [1 + i] = allocation scale of texture i
    bool uses_ao_taps;      // (fragment) reads rscale[65].y, the AO blur's tap scale, or .z, AO Off (translate.c ao_grid_fix): 66 rows
    uint32_t local_mem;     // bytes of local memory
    uint32_t num_insts;
    // (GLSL fragment, LARECOMP_VK_PUSH_CB=1) constant buffer words moved into push constants (pcw[k]: the word at byte
    // push_off[k] of cbuf push_cb[k]): the most read, loops first - kept in fast uniform registers where a driver
    // doesn't promote uniform buffer words itself (Mesa's PanVK)
    uint8_t npush, push_cb[64];
    uint16_t push_off[64], push_base;  // (push_base: the block's offset in the push range, bytes)
    char error[256];        // set when translation fails
} ShaderInfo;

// Global memory (LDG/STG) is addressed through one buffer that wraps the guest heap.
#define GMEM_BUFFER_INDEX 17
// (MSL) Metal's sampler slots a stage. A shader with more textures takes its samplers as an array of all the slots
// and the slot of each texture from a table of uints at SMAP_BUFFER_INDEX (fragment, compute; [i] = texture i's slot).
#define MSL_MAX_SAMPLERS 16
#define SMAP_BUFFER_INDEX 22
// (GLSL compute, Vulkan) the fast copy of a dispatch's storage buffers: its address table and its data
#define GMAP_BUFFER_INDEX 20
#define GFAST_BUFFER_INDEX 21
#define GMAP_MAX 16  // ranges in the table (GMap { uvec4 gmap[GMAP_MAX + 1]; }: [i].x = heap offset, .y = size, .z = word
                     // offset in GFast, .w = the bound bytes (from the entry's start: their first byte in the low 8 bits,
                     // their end in words above); [GMAP_MAX].x = count, .y = the dispatch's stamp)
// (GLSL compute) A store into table entry i's bound bytes also writes the dispatch's stamp to GFast word
// GFAST_FLAG_WORD + i: the entries a dispatch stored into, read back by exec.c (gfast_flags_poll) and turned into storage
// slots by the entry's slot bits (exec.c gmap_build) - which slots each program writes.
#define GFAST_FLAG_WORD ((32u << 20) / 4 - 64u)
extern uint64_t maxwell_gmem_base, maxwell_gmem_size;
// (GLSL / Vulkan) The heap reaches shaders in chunks of 1 << maxwell_gmem_chunk_shift bytes in two cases:
// - windows of one import where a storage buffer can't span the heap (issue #8) and lazy chunks aren't possible (or
//   LARECOMP_VK_GMEM_LAZY=0): one binding per window (GMEM_CHUNK_BINDING + k in set GMEM_CHUNK_SET) and plain
//   branches, each word picking its own window (a wide access over a window's end reads both);
// - chunks imported as the game binds them (AMD APUs, Intel: vulkan/exec.c gmem_lazy; maxwell_gmem_lazy): the shader takes
//   the chunk's device address and size from a table (GChunks, binding 0) and goes through a buffer reference after
//   one bounds check per LDG / STG (an aligned 8 or 16 byte access never crosses a chunk). A chunk not imported has
//   size 0: the access reads 0 / drops the store and counts in GMiss (binding 1), with the lowest word index hit.
//   (A per-access switch over constant descriptors, tried first, took the NVIDIA driver ~40 s to compile for the
//   chain chomps' compute shader with 87 access sites, and Intel ran it as a loop over the wave.)
// 0: one buffer.
extern uint32_t maxwell_gmem_chunk_shift;
extern bool maxwell_gmem_lazy;
// Lazy mode, fragment: a shader without discard / depth output / stores declares early fragment tests (its GMiss
// atomics would turn them off); one with discard / depth output (no stores) counts no misses - the
// runtime imports the bound storage buffers' chunks before the draw. true (LARECOMP_VK_GMEM_FS_MISS=1): every shader
// counts, none declares early tests.
extern bool maxwell_gmem_fs_miss;
// (GLSL) The branch state machine's SSY / PBK / PCNT stacks: true 16 named variables each, the index masked; false
// arrays of 16. The runtime picks true on Intel only (exec.c vk_exec_init; LARECOMP_VK_STACK_ARRAYS=1 / =0 overrides):
// Intel's driver (Arc 140T, 101.9150) puts a dynamically indexed array in scratch memory and hung the GPU (device lost)
// in the lit fragment shaders' light loop (#462), while Mali-G610 (libmali g29p1) never finished building the
// variables form's pipelines (#526).
extern bool maxwell_glsl_stack_vars;
extern bool maxwell_glsl_structured;  // (the backend's default for this GPU: LARECOMP_VK_STATIC_STACKS / _STRUCTURE override)
extern bool maxwell_glsl_push;  // (the backend's default: c1 inlined + push constants; LARECOMP_VK_INLINE_C1 / _PUSH_CB override)
// The push constants part of it: the backend's default (exec.c: not on Qualcomm's own driver); LARECOMP_VK_PUSH_CB
// overrides.
extern bool maxwell_glsl_push_cb;
// (GLSL) fmin / fmax / saturate as the GPU's own min / max / clamp instead of the helpers that test for NaN: for GPUs
// whose min / max return the operand that isn't NaN and whose clamp to [0, 1] saturates NaN to 0 (Adreno, as D3D
// requires). The backend's default (exec.c: Android); LARECOMP_VK_FAST_MINMAX=1 / =0 overrides.
extern bool maxwell_glsl_fast_minmax;
// (GLSL) fragment quad xor shuffles (SHFL.BFLY with lane mask 1 / 2 / 3) as the neighbour's value from fine
// derivatives, and the lane as the pixel's place in its quad: for drivers without subgroup operations in fragment
// shaders (Turnip on Adreno 6xx lists compute only; subgroupShuffleXor there hung the GPU). The backend's default
// (exec.c); LARECOMP_VK_QUAD_DERIV overrides.
extern bool maxwell_glsl_quad_deriv;
// (GLSL) fragment quad xor shuffles (SHFL.BFLY with lane mask 1 / 2 / 3) as subgroup quad swaps, which the helper
// invocations take part in (subgroupShuffleXor: not promised; RDNA4 / RADV drew white dots along edges in EoW, ReTri
// #147). Other fragment shuffles stay subgroup shuffles (ReTri: the lane's own value). The backend's default where the driver has quad operations in fragment shaders (exec.c); LARECOMP_VK_QUAD_OPS overrides.
extern bool maxwell_glsl_quad_ops;
// (GLSL) the fragment shaders' HSV recolour (Cosmetics colours: ltint[0].w < 0) behind the specialization constant
// RECOLOUR (false unless the pipeline is built for it, exec.c): unused, its code still cost Turnip on an Adreno 650 40%
// of the house's lit pass. The backend's default (exec.c: Adreno, Mali); LARECOMP_VK_TINT_BRANCH overrides.
extern bool maxwell_glsl_tint_branch;
// Fragment shaders that can discard write gl_FragDepth = gl_FragCoord.z, so the driver runs the depth test and write
// after the shader (exec.c: Turnip on Adreno 7xx and later, where the alpha-tested depth pre-pass otherwise wrote
// depth for discarded pixels and the EQUAL colour pass left black holes along cut-out edges, Retroid Pocket 6).
extern bool maxwell_glsl_late_depth;
#define RECOLOUR_SPEC_ID 100
// The stage's compiler constants (c1: the bytes after its code), set by the caller around maxwell_translate (under its
// lock). GLSL with LARECOMP_VK_INLINE_C1=1: statically indexed c1 reads become literals (no buffer load).
extern const uint8_t *maxwell_const_data;
extern uint32_t maxwell_const_size;
// LARECOMP_VK_PUSH_CB: the fragment shader's push words start at maxwell_push_base (bytes: after the vertex shader's),
// at most maxwell_push_cap words in all (set by the caller around maxwell_translate)
extern uint32_t maxwell_push_base, maxwell_push_cap;
// (GLSL / Vulkan) No heap import (panvk, Honeykrisp: no VK_EXT_external_memory_host, issue #483): every stage reaches
// its storage buffers through the address table (GMap / GFast, as compute does), which points into copies of the
// guest memory they cover (vulkan/exec.c gmir_). Accesses outside the table read 0 and drop their stores.
extern bool maxwell_gmem_mirror;
// Lazy mode, vertex / fragment: the chunks under the draw's storage buffers (where the heap reads are) come as push
// constants, GDirect { uvec4 gd[GMEM_DIRECT_MAX]; } (x = first word, y = words, 0: unused, z, w = device address), and
// as storage buffers GDir<k> at GMEM_DIRECT_BINDING + k of the chunk set: an access in one is a compare and a plain
// storage buffer load (not a buffer reference: on Intel those miss the bindless surface path and the translator's
// dispatch loop can't hoist them), no table read and no miss path (exec.c gmem_direct_pick). The table after them.
#define GMEM_DIRECT_MAX 4
#define GMEM_DIRECT_BINDING 2  // lazy: GDir<k> at 2 + k (k < GMEM_DIRECT_MAX; unused: a small zero buffer)
#define GMEM_CHUNKS_MAX 256  // chunks at most (HEAP_MAX in 16 MB chunks is 208)
#define GMEM_CHUNK_SET(stage) ((stage) == STAGE_COMPUTE ? 1 : 2)
#define GMEM_CHUNK_BINDING 0  // windows: GMem<k> at binding k; lazy: the GChunks table
#define GMEM_MISS_BINDING 1   // lazy: GMiss { uint n[GMEM_CHUNKS_MAX]; uint w[GMEM_CHUNKS_MAX]; } (accesses, lowest word hit)
static inline int maxwell_gmem_chunks(void) {
    return maxwell_gmem_chunk_shift ? (int)((maxwell_gmem_size + (1ull << maxwell_gmem_chunk_shift) - 1) >> maxwell_gmem_chunk_shift) : 1;
}
// Debug: when translating the shader whose code starts at maxwell_dbg_code, output register
// maxwell_dbg_reg as captured after the instruction at maxwell_dbg_pc (greyscale, all targets).
extern const uint8_t *maxwell_dbg_code;
extern uint32_t maxwell_dbg_pc;
extern int maxwell_dbg_reg;
// Debug: the vertex shader at maxwell_dbg_vs writes each vertex's position to buffer 18 (slot iid*8+vid).
extern const uint8_t *maxwell_dbg_vs;
#define DBG_VS_BUFFER_INDEX 29

// code: shader binary (with the 0x50-byte SPH header for graphics stages)
ShaderInfo *maxwell_translate(const uint8_t *code, size_t max_size, int stage, const ShaderKey *key);
void maxwell_free(ShaderInfo *s);
// Disassemble for debugging (writes text to f).
void maxwell_disassemble(const uint8_t *code, size_t max_size, int stage, void *file);
