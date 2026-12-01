#include <sys/mman.h>
#include "paths.h"
#include "settings.h"
#include "ui/menu.h"
// Metal renderer for the NVN layer: window, textures, command execution, presentation.
#include <sys/stat.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#endif
#import <Metal/Metal.h>
#if __has_include(<MetalFX/MetalFX.h>)  // (not in the iOS Simulator SDK)
#import <MetalFX/MetalFX.h>
#define HAVE_METALFX 1
#endif
#include "output_scale.h"
#import <QuartzCore/CAMetalLayer.h>
#import <QuartzCore/CADisplayLink.h>
#include <SDL3/SDL.h>
#include <SDL3/SDL_metal.h>
#include <stdatomic.h>

#include "nvn.h"
#include "rqueue.h"
#include "../game_addresses.h"
#include "../photo.h"
#include "../rando.h"
#include "renderer.h"
#include "pace.h"
#include "texpatch.h"
#include "recolour.h"
#include "tex_hash.h"
#include "screen_filter.h"
#include "present_area.h"
#include "interp.h"

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static CAMetalLayer *layer;
static SDL_Window *window;
static atomic_bool ui_ready;
static id<MTLRenderPipelineState> present_pipe;
static id<MTLSamplerState> present_sampler;
id<MTLBuffer> g_guest_buffer;  // wraps the guest heap so GPU addresses map to buffer offsets
uint64_t g_guest_buffer_base;

// ================================================================== formats
typedef struct { MTLPixelFormat pf; uint8_t expand_rgb; uint8_t force_alpha_one; } MtlFormat;

static MtlFormat mtl_format(uint32_t f) {
    switch (f) {
    case 0x01: return (MtlFormat){MTLPixelFormatR8Unorm};
    case 0x02: return (MtlFormat){MTLPixelFormatR8Snorm};
    case 0x03: return (MtlFormat){MTLPixelFormatR8Uint};
    case 0x04: return (MtlFormat){MTLPixelFormatR8Sint};
    case 0x05: return (MtlFormat){MTLPixelFormatR16Float};
    case 0x06: return (MtlFormat){MTLPixelFormatR16Unorm};
    case 0x07: return (MtlFormat){MTLPixelFormatR16Snorm};
    case 0x08: return (MtlFormat){MTLPixelFormatR16Uint};
    case 0x09: return (MtlFormat){MTLPixelFormatR16Sint};
    case 0x0A: return (MtlFormat){MTLPixelFormatR32Float};
    case 0x0B: return (MtlFormat){MTLPixelFormatR32Uint};
    case 0x0C: return (MtlFormat){MTLPixelFormatR32Sint};
    case 0x0D: return (MtlFormat){MTLPixelFormatRG8Unorm};
    case 0x0E: return (MtlFormat){MTLPixelFormatRG8Snorm};
    case 0x0F: return (MtlFormat){MTLPixelFormatRG8Uint};
    case 0x10: return (MtlFormat){MTLPixelFormatRG8Sint};
    case 0x11: return (MtlFormat){MTLPixelFormatRG16Float};
    case 0x12: return (MtlFormat){MTLPixelFormatRG16Unorm};
    case 0x13: return (MtlFormat){MTLPixelFormatRG16Snorm};
    case 0x14: return (MtlFormat){MTLPixelFormatRG16Uint};
    case 0x15: return (MtlFormat){MTLPixelFormatRG16Sint};
    case 0x16: return (MtlFormat){MTLPixelFormatRG32Float};
    case 0x17: return (MtlFormat){MTLPixelFormatRG32Uint};
    case 0x18: return (MtlFormat){MTLPixelFormatRG32Sint};
    case 0x19: return (MtlFormat){MTLPixelFormatRGBA8Unorm, 1, 1};
    case 0x25: return (MtlFormat){MTLPixelFormatRGBA8Unorm};
    case 0x26: return (MtlFormat){MTLPixelFormatRGBA8Snorm};
    case 0x27: return (MtlFormat){MTLPixelFormatRGBA8Uint};
    case 0x28: return (MtlFormat){MTLPixelFormatRGBA8Sint};
    case 0x29: return (MtlFormat){MTLPixelFormatRGBA16Float};
    case 0x2A: return (MtlFormat){MTLPixelFormatRGBA16Unorm};
    case 0x2B: return (MtlFormat){MTLPixelFormatRGBA16Snorm};
    case 0x2C: return (MtlFormat){MTLPixelFormatRGBA16Uint};
    case 0x2D: return (MtlFormat){MTLPixelFormatRGBA16Sint};
    case 0x2E: return (MtlFormat){MTLPixelFormatRGBA32Float};
    case 0x2F: return (MtlFormat){MTLPixelFormatRGBA32Uint};
    case 0x30: return (MtlFormat){MTLPixelFormatRGBA32Sint};
    case 0x31: return (MtlFormat){MTLPixelFormatStencil8};
    case 0x32: return (MtlFormat){MTLPixelFormatDepth16Unorm};
    case 0x33: return (MtlFormat){MTLPixelFormatDepth32Float};
    case 0x34: return (MtlFormat){MTLPixelFormatDepth32Float};
    case 0x35: return (MtlFormat){MTLPixelFormatDepth32Float_Stencil8};
    case 0x36: return (MtlFormat){MTLPixelFormatDepth32Float_Stencil8};
    case 0x37: return (MtlFormat){MTLPixelFormatRGBA8Unorm_sRGB, 0, 1};
    case 0x38: return (MtlFormat){MTLPixelFormatRGBA8Unorm_sRGB};
    case 0x39: return (MtlFormat){MTLPixelFormatABGR4Unorm};
    case 0x3A: return (MtlFormat){MTLPixelFormatB5G6R5Unorm};
    case 0x3B: return (MtlFormat){MTLPixelFormatA1BGR5Unorm};
    case 0x3C: return (MtlFormat){MTLPixelFormatB5G6R5Unorm};
    case 0x3D: return (MtlFormat){MTLPixelFormatRGB10A2Unorm};
    case 0x3E: return (MtlFormat){MTLPixelFormatRGB10A2Uint};
    case 0x3F: return (MtlFormat){MTLPixelFormatRG11B10Float};
    case 0x40: return (MtlFormat){MTLPixelFormatRGB9E5Float};
    case 0x41: case 0x42: return (MtlFormat){MTLPixelFormatBC1_RGBA};
    case 0x43: return (MtlFormat){MTLPixelFormatBC2_RGBA};
    case 0x44: return (MtlFormat){MTLPixelFormatBC3_RGBA};
    case 0x45: case 0x46: return (MtlFormat){MTLPixelFormatBC1_RGBA_sRGB};
    case 0x47: return (MtlFormat){MTLPixelFormatBC2_RGBA_sRGB};
    case 0x48: return (MtlFormat){MTLPixelFormatBC3_RGBA_sRGB};
    case 0x49: return (MtlFormat){MTLPixelFormatBC4_RUnorm};
    case 0x4A: return (MtlFormat){MTLPixelFormatBC4_RSnorm};
    case 0x4B: return (MtlFormat){MTLPixelFormatBC5_RGUnorm};
    // 0x4C = signed RGTC2 (interior normal maps break if decoded unsigned). LARECOMP_BC5_UNORM=1 decodes it
    // unsigned: that removes the overworld grass hatch/moire (see notes/PLAN.md) but wrecks interiors.
    case 0x4C: {
        static int unorm = -1;  // (per texture lookup: getenv scans the environment)
        if (unorm < 0) unorm = getenv("LARECOMP_BC5_UNORM") != NULL;
        return (MtlFormat){unorm ? MTLPixelFormatBC5_RGUnorm : MTLPixelFormatBC5_RGSnorm};
    }
    case 0x4D: return (MtlFormat){MTLPixelFormatBC7_RGBAUnorm};
    case 0x4E: return (MtlFormat){MTLPixelFormatBC7_RGBAUnorm_sRGB};
    case 0x4F: return (MtlFormat){MTLPixelFormatBC6H_RGBFloat};
    case 0x50: return (MtlFormat){MTLPixelFormatBC6H_RGBUfloat};
    case 0x6D: return (MtlFormat){MTLPixelFormatRGBA8Unorm, 0, 1};
    case 0x71: return (MtlFormat){MTLPixelFormatRGBA16Float, 0, 1};
    case 0x76: return (MtlFormat){MTLPixelFormatRGBA32Float, 0, 1};
    case 0x79: return (MtlFormat){MTLPixelFormatASTC_4x4_LDR};
    case 0x7A: return (MtlFormat){MTLPixelFormatASTC_5x4_LDR};
    case 0x7B: return (MtlFormat){MTLPixelFormatASTC_5x5_LDR};
    case 0x7C: return (MtlFormat){MTLPixelFormatASTC_6x5_LDR};
    case 0x7D: return (MtlFormat){MTLPixelFormatASTC_6x6_LDR};
    case 0x7E: return (MtlFormat){MTLPixelFormatASTC_8x5_LDR};
    case 0x7F: return (MtlFormat){MTLPixelFormatASTC_8x6_LDR};
    case 0x80: return (MtlFormat){MTLPixelFormatASTC_8x8_LDR};
    case 0x81: return (MtlFormat){MTLPixelFormatASTC_10x5_LDR};
    case 0x82: return (MtlFormat){MTLPixelFormatASTC_10x6_LDR};
    case 0x83: return (MtlFormat){MTLPixelFormatASTC_10x8_LDR};
    case 0x84: return (MtlFormat){MTLPixelFormatASTC_10x10_LDR};
    case 0x85: return (MtlFormat){MTLPixelFormatASTC_12x10_LDR};
    case 0x86: return (MtlFormat){MTLPixelFormatASTC_12x12_LDR};
    case 0x87: return (MtlFormat){MTLPixelFormatASTC_4x4_sRGB};
    case 0x88: return (MtlFormat){MTLPixelFormatASTC_5x4_sRGB};
    case 0x89: return (MtlFormat){MTLPixelFormatASTC_5x5_sRGB};
    case 0x8A: return (MtlFormat){MTLPixelFormatASTC_6x5_sRGB};
    case 0x8B: return (MtlFormat){MTLPixelFormatASTC_6x6_sRGB};
    case 0x8C: return (MtlFormat){MTLPixelFormatASTC_8x5_sRGB};
    case 0x8D: return (MtlFormat){MTLPixelFormatASTC_8x6_sRGB};
    case 0x8E: return (MtlFormat){MTLPixelFormatASTC_8x8_sRGB};
    case 0x8F: return (MtlFormat){MTLPixelFormatASTC_10x5_sRGB};
    case 0x90: return (MtlFormat){MTLPixelFormatASTC_10x6_sRGB};
    case 0x91: return (MtlFormat){MTLPixelFormatASTC_10x8_sRGB};
    case 0x92: return (MtlFormat){MTLPixelFormatASTC_10x10_sRGB};
    case 0x93: return (MtlFormat){MTLPixelFormatASTC_12x10_sRGB};
    case 0x94: return (MtlFormat){MTLPixelFormatASTC_12x12_sRGB};
    case 0x95: case 0x97: return (MtlFormat){MTLPixelFormatA1BGR5Unorm};
    case 0x96: return (MtlFormat){MTLPixelFormatA1BGR5Unorm};
    case 0x98: return (MtlFormat){MTLPixelFormatBGRA8Unorm, 0, 1};
    case 0x99: return (MtlFormat){MTLPixelFormatBGRA8Unorm};
    case 0x9A: return (MtlFormat){MTLPixelFormatBGRA8Unorm_sRGB, 0, 1};
    case 0x9B: return (MtlFormat){MTLPixelFormatBGRA8Unorm_sRGB};
    default:
        return (MtlFormat){MTLPixelFormatRGBA8Unorm};
    }
}

bool renderer_format_is_depth(uint32_t f) { return f >= 0x31 && f <= 0x36; }
bool renderer_format_has_stencil(uint32_t f) { return f == 0x31 || f == 0x35 || f == 0x36; }
MTLPixelFormat renderer_pixel_format(uint32_t f) { return mtl_format(f).pf; }
bool renderer_format_alpha_one(uint32_t f) { return mtl_format(f).force_alpha_one; }

// ================================================================== textures
typedef struct {
    __unsafe_unretained id<MTLTexture> tex;  // retained manually (CFBridgingRetain)
    bool gpu_owned;     // written by the GPU (render target / copy dest): never re-uploaded
    bool uploaded;
    bool dynamic;        // contents changed after the first upload: verify fully every frame
    uint64_t data_hash, sample_hash;
    uint64_t checked_frame, full_frame;
    bool scalable;       // screen-shaped render target: allocated at the output resolution
    bool shadow;         // (scalable) the game's shadow map: at its own scale (tex_shadow)
    bool ao;             // (scalable) the game's ambient occlusion: at its own scale (tex_ao)
    float ax, ay;        // allocation scale (the Metal texture's size); sx, sy below: the scale its contents were drawn at
    bool presented;      // has been shown by backend_present (a swapchain image)
    uint64_t touched_frame;  // last frame it was written (cleared at the first write of a frame when reshaped)
    uint32_t level_gen;      // g_level_gen when last used as a render target
    uint64_t frame_cleared;  // LARECOMP_FRAME_CLEAR: frame it was last cleared at first use
    float sx, sy;        // allocation scale relative to the guest's size
    int reg;             // slot in g_reg (live textures, for the "largest textures" dump) + 1
    int tp;              // runtime/nvn/texpatch.c: 0 not checked yet, -1 none, else known UI texture + 1
    uint32_t tp_gen;     // texpatch_generation() it was last uploaded with
    bool format_views;   // allocated with MTLTextureUsagePixelFormatView (NvnTexture.format_views)
} TexBackend;

// Live textures (diagnostics: the overworld slowdown at 32:9 - the same textures used 870 MB and 4x the GPU time
// until a window resize reallocated them; user 2026-10-09). Dumped when the frame rate stays low.
static NvnTexture *g_reg[16384];
static int g_reg_n;
static void reg_add(NvnTexture *t, TexBackend *b) {
    if (b->reg || g_reg_n >= 16384) return;
    g_reg[g_reg_n++] = t;
    b->reg = g_reg_n;
}
static void reg_remove(TexBackend *b) {
    if (!b->reg) return;
    int i = b->reg - 1;
    NvnTexture *last = g_reg[--g_reg_n];
    g_reg[i] = last;
    if (last && last->backend) ((TexBackend *)last->backend)->reg = i + 1;
    b->reg = 0;
}
static void dump_largest_textures(const char *why) {
    int idx[16];
    uint64_t sz[16];
    int n = 0;
    for (int i = 0; i < g_reg_n; i++) {
        TexBackend *b = g_reg[i] ? (TexBackend *)g_reg[i]->backend : NULL;
        if (!b || !b->tex) continue;
        uint64_t a = b->tex.allocatedSize;
        if (n == 16 && a <= sz[15]) continue;  // (full: smaller than the 16th. The check came after the 16th entry
        int k = n < 16 ? n++ : 15;             //  was counted, against an unset sz[15] - an unset idx[15]: #102)
        while (k > 0 && sz[k - 1] < a) { sz[k] = sz[k - 1]; idx[k] = idx[k - 1]; k--; }
        sz[k] = a; idx[k] = i;
    }
    LOG("[texdump] %s: %d live textures, largest:\n", why, g_reg_n);
    for (int k = 0; k < n; k++) {
        NvnTexture *t = g_reg[idx[k]];
        TexBackend *b = (TexBackend *)t->backend;
        LOG("[texdump]   %6.1f MB  guest %ux%u f%#x tgt %u lv %u | mtl %lux%lu lv %lu | scalable %d scale %.2fx%.2f %s\n",
            sz[k] / 1048576.0, t->width, t->height, t->format, t->target, t->levels, (unsigned long)b->tex.width,
            (unsigned long)b->tex.height, (unsigned long)b->tex.mipmapLevelCount, b->scalable, b->sx, b->sy, t->label);
    }
}

static uint64_t frames, total_frames;
uint64_t renderer_present_count(void) { return total_frames; }  // (the game thread's frame: the HLE hooks')
// The frame whose work is being translated (rqueue.h rq_frame): "once per frame" state of the translation. Without the
// render thread, total_frames.
uint64_t renderer_exec_frame(void) { return (rq_current_item() ? rq_frame() : total_frames) + interp_replay_salt(); }

// Output resolution: render targets the game sizes for the 1920x1080 screen are allocated at
// (sx, sy) times their guest size. Shaders and the renderer keep working in guest ("logical") units.
static float g_rs_x = 1, g_rs_y = 1;   // the render scale: what the frame is drawn at
static float g_al_x = 1, g_al_y = 1;   // the allocation scale: the size of scalable textures (Dynamic: the frame uses a part)
void renderer_get_scale(float *sx, float *sy) { *sx = g_rs_x; *sy = g_rs_y; }
void renderer_set_scale(float sx, float sy) { g_rs_x = sx; g_rs_y = sy; }
void renderer_set_alloc_scale(float ax, float ay) { g_al_x = ax; g_al_y = ay; }

// The game's ambient occlusion: its R8 targets (480x270 and the 240x135 blur) and the quarter-size depth-stencil its
// pass tests against (480x270, made from the depth pyramid). They have a scale of their own, output_scale_ao(): the
// Switch's size, or twice it (High), at any render scale. Scaled with the frame they broke (issue #356): the AO shader
// takes its 4x4 sample-rotation pattern from the pixel position it works out from the guest size (uv / texel size), so
// at a render scale other than 1 neighbouring pixels no longer got different rotations: at 25% every pixel got the
// same one (bands of dark AO on flat ground that crawl as the camera moves: the "haze"), above 1 the pattern grew past
// the game's blur and was left as dither. At High the shaders are given the real pixel grid (maxwell/translate.c
// ao_grid_fix). The depth-stencil goes with them: Metal / Vulkan draw a pass only where all its attachments are.
// LARECOMP_AO_SCALED=1 (A/B): scaled with the frame, as before #356.
static bool tex_ao(const NvnTexture *t) {
    if (output_scale_ao(1) <= 0) return false;
    return t->format == 0x1 || (t->format == 0x35 && t->width <= 480);  // R8 unorm / D24S8, 16:9 (checked by the caller)
}

// The game's shadow map (one 2048x2048 depth-stencil, not 16:9, so the frame's scale never reaches it): its own scale,
// output_scale_shadow(). Issue #602.
static bool tex_shadow(const NvnTexture *t) {
    return output_scale_is_shadow_map(t->target, t->samples, t->width, t->height, t->format, (t->flags & 8) != 0);
}

static bool tex_scalable(const NvnTexture *t) {
    if (tex_shadow(t)) return true;  // (its scale can change in the menu: 1 at Default)
    static int off = -1;  // (per texture lookup: cached)
    if (off < 0) off = getenv("LARECOMP_NO_SCALE") != NULL;
    if (off) return false;
    if (t->target != 1 || t->samples > 1 || !(t->flags & 8) || t->width < 32 || t->height < 16) return false;
    float a = (float)t->width / (float)t->height;
    return a > 1.74f && a < 1.81f;  // 16:9 (1920x1080 and its fractions, 704x396, 60x33...)
}
// The scale a scalable texture is allocated and drawn at: the ambient occlusion's own, else the frame's
// (the AO: uniform, by the height's)
static float tex_alloc_x(const TexBackend *b) { if (b->shadow) return output_scale_shadow(); return b->ao ? output_scale_ao(g_al_y) : g_al_x; }
static float tex_alloc_y(const TexBackend *b) { if (b->shadow) return output_scale_shadow(); return b->ao ? output_scale_ao(g_al_y) : g_al_y; }

// First write this frame to a presented image while the output is reshaped: returns true once per frame.
bool renderer_texture_first_write(NvnTexture *t) {
    TexBackend *b = t ? (TexBackend *)t->backend : NULL;
    extern bool g_debug_frame;
    if (g_debug_frame && b && b->presented)
        LOG("[fw] tex %p %ux%u f%#x sx %.2f sy %.2f touched %llu now %llu\n", (void *)t, t->width, t->height, t->format,
            b->sx, b->sy, (unsigned long long)b->touched_frame, (unsigned long long)renderer_exec_frame() + 1);
    if (!b || !b->presented || (b->sx == b->sy) || b->touched_frame == renderer_exec_frame() + 1) return false;
    b->touched_frame = renderer_exec_frame() + 1;
    return true;
}

// A new level gets fresh render-target memory on the Switch (black); ours keep the previous level's pixels, which
// show wherever a level never draws (the phone booth's surroundings). Render targets are cleared at their first
// use after a level change (LARECOMP_KEEP_TARGETS=1 disables).
static uint32_t g_level_gen = 1;
static void level_change_check(void) {
    extern const char *game_level_name(void);
    static char last[64];
    const char *lv = game_level_name();
    if (strncmp(lv, last, sizeof last - 1) != 0) {
        strlcpy(last, lv, sizeof last);
        // only levels that never draw their surroundings: clearing everywhere also wipes targets other rooms
        // carry over (a house lost a band of its walls)
        if (!strncmp(lv, "TelephoneBox", 12) || getenv("LARECOMP_CLEAR_ALL_LEVELS")) g_level_gen++;
    }
}
// Scene render targets are cleared to transparent black at their first use in each frame (LARECOMP_NO_FRAME_CLEAR=1
// disables): pixels a frame never draws (inside pits, around generated rooms) otherwise keep older frames' content
// and smear (moving enemies over a pit left trails, the pit rim repeated downwards). Verified 2026-10-08 on
// rando/DevGen3 Tail Cave 07D: clean dark pit, no trails; overworld / dungeon rooms otherwise unchanged.
bool renderer_texture_frame_fresh(NvnTexture *t) {
    static int on = -1;
    if (on < 0) on = getenv("LARECOMP_NO_FRAME_CLEAR") == NULL;
    TexBackend *b = t ? (TexBackend *)t->backend : NULL;
    if (!on || !b || !b->scalable || b->shadow || b->frame_cleared == renderer_exec_frame() + 1) return false;
    b->frame_cleared = renderer_exec_frame() + 1;
    return true;
}

bool renderer_texture_level_fresh(NvnTexture *t) {
    TexBackend *b = t ? (TexBackend *)t->backend : NULL;
    static int keep = -1;
    if (keep < 0) keep = getenv("LARECOMP_KEEP_TARGETS") != NULL;
    if (!b || keep || b->level_gen == g_level_gen) return false;
    if (!b->scalable || b->shadow) { b->level_gen = g_level_gen; return false; }  // scene buffers only: UI textures the game draws once
                                                                       // and reuses (rupee counter) must keep their contents
    bool fresh = b->level_gen != 0;  // first use ever: nothing stale to hide
    b->level_gen = g_level_gen;
    if (fresh && getenv("LARECOMP_LOG_LEVELCLEAR"))
        LOG("[levelclear] gen %u frame %llu tex %p %ux%u fmt %#x addr %llx\n", g_level_gen, (unsigned long long)renderer_exec_frame(), (void *)t,
            t->width, t->height, t->format, (unsigned long long)t->addr);
    return fresh;
}

void renderer_texture_mark_presented(NvnTexture *t) {
    TexBackend *b = t ? (TexBackend *)t->backend : NULL;
    if (b) b->presented = true;
}

bool renderer_texture_presented(NvnTexture *t) {
    TexBackend *b = t ? (TexBackend *)t->backend : NULL;
    return b && b->presented;
}

void renderer_texture_scale(NvnTexture *t, float *sx, float *sy) {
    TexBackend *b = t ? (TexBackend *)t->backend : NULL;
    if (b && b->scalable) { *sx = b->sx; *sy = b->sy; }
    else { *sx = 1; *sy = 1; }
}

static MTLTextureType mtl_tex_type(uint32_t target, uint32_t samples) {
    switch (target) {
    case 0: return MTLTextureType1D;
    case 2: return MTLTextureType3D;
    case 3: return MTLTextureType1DArray;
    case 4: return MTLTextureType2DArray;
    case 5: return MTLTextureType2DMultisample;
    case 6: return MTLTextureType2DMultisampleArray;
    case 8: return MTLTextureTypeCube;
    case 9: return MTLTextureTypeCubeArray;
    default: return samples > 1 ? MTLTextureType2DMultisample : MTLTextureType2D;
    }
}

static void create_backend_texture(NvnTexture *t, TexBackend *b);
static void release_backend_texture(NvnTexture *t, TexBackend *b);
static void texture_allow_format_views(NvnTexture *t, TexBackend *b);
int g_tex_live;              // (stats: Metal textures alive and their size)
uint64_t g_tex_live_bytes;
void renderer_texture_gone(void *nvn_tex, void *mtl_tex);  // renderer.m

static TexBackend *tex_backend(NvnTexture *t) {
    if (t->backend) {
        TexBackend *b = (TexBackend *)t->backend;
        if (b->scalable && (b->ax != tex_alloc_x(b) || b->ay != tex_alloc_y(b))) {  // output resolution changed: reallocate
            release_backend_texture(t, b);
            create_backend_texture(t, b);
        }
        if (t->format_views && !b->format_views) texture_allow_format_views(t, b);
        return b;
    }
    TexBackend *b = calloc(1, sizeof *b);
    b->scalable = tex_scalable(t);
    b->shadow = tex_shadow(t);
    b->ao = b->scalable && !b->shadow && tex_ao(t);
    if (t->width == 1920 && t->height == 1080 && getenv("LARECOMP_LOG_SCALABLE"))
        LOG("[scale] 1920x1080 tex %p f%#x flags %#x target %u samples %u levels %u -> scalable %d (%s)\n", (void *)t, t->format,
            t->flags, t->target, t->samples, t->levels, b->scalable, t->label);
    create_backend_texture(t, b);
    t->backend = b;
    reg_add(t, b);
    return b;
}

// runtime/nvn/texpatch.c id of a texture already in use (-1: none / not identified yet)
int renderer_texpatch_of(NvnTexture *t) {
    const TexBackend *b = (const TexBackend *)t->backend;
    return b && b->tp > 0 ? b->tp - 1 : -1;
}

// A scalable render target starts cleared in full (Vulkan: textures.c create_image). Dynamic resolution draws into its
// top-left part only, and the game's blurs (bloom, depth of field) sample a few texels past that part's edges, where a
// new texture holds whatever its memory held before - bit patterns that read as NaN / infinity in a float target
// among them. Pulled into the bloom chain they spread and stayed: a pure green band down the right edge (red and blue
// NaN), in some runs from the start and in most after a window resize, which reallocates every scalable target
// (issue #205: switching fullscreen / windowed). Match display and the fixed resolutions draw the whole target, so
// nothing past it is read. Its own command buffer, committed before the frame's that use the texture.
// LARECOMP_NEW_TARGET_FILL=<r>,<g>,<b>,<a> (test): that colour instead (depth 1, stencil 0xff); nan,0,nan,0 shows
// the band every time without this clear's zeros.
static void clear_new_target(id<MTLTexture> tex) {
    static int fill = -1;
    static float fc[4];
    if (fill < 0)
        fill = getenv("LARECOMP_NEW_TARGET_FILL") &&
               sscanf(getenv("LARECOMP_NEW_TARGET_FILL"), "%f,%f,%f,%f", &fc[0], &fc[1], &fc[2], &fc[3]) == 4;
    MTLPixelFormat pf = tex.pixelFormat;
    // (the depth / stencil formats mtl_format gives)
    bool depth = pf == MTLPixelFormatDepth16Unorm || pf == MTLPixelFormatDepth32Float ||
                 pf == MTLPixelFormatDepth32Float_Stencil8;
    bool stencil = pf == MTLPixelFormatStencil8 || pf == MTLPixelFormatDepth32Float_Stencil8;
    @autoreleasepool {
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        for (NSUInteger lv = 0; lv < tex.mipmapLevelCount; lv++) {
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            if (depth || stencil) {
                if (depth) {
                    rp.depthAttachment.texture = tex, rp.depthAttachment.level = lv;
                    rp.depthAttachment.loadAction = MTLLoadActionClear, rp.depthAttachment.clearDepth = fill ? 1 : 0;
                    rp.depthAttachment.storeAction = MTLStoreActionStore;
                }
                if (stencil) {
                    rp.stencilAttachment.texture = tex, rp.stencilAttachment.level = lv;
                    rp.stencilAttachment.loadAction = MTLLoadActionClear, rp.stencilAttachment.clearStencil = fill ? 0xff : 0;
                    rp.stencilAttachment.storeAction = MTLStoreActionStore;
                }
            } else {
                rp.colorAttachments[0].texture = tex, rp.colorAttachments[0].level = lv;
                rp.colorAttachments[0].loadAction = MTLLoadActionClear;
                rp.colorAttachments[0].clearColor = fill ? MTLClearColorMake(fc[0], fc[1], fc[2], fc[3])
                                                         : MTLClearColorMake(0, 0, 0, 0);
                rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            }
            [[cb renderCommandEncoderWithDescriptor:rp] endEncoding];
        }
        [cb commit];
    }
}

static void create_backend_texture(NvnTexture *t, TexBackend *b) {
    MtlFormat mf = mtl_format(t->format);
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = mtl_tex_type(t->target, t->samples);
    d.pixelFormat = mf.pf;
    b->ax = b->scalable ? tex_alloc_x(b) : 1;
    b->ay = b->scalable ? tex_alloc_y(b) : 1;
    b->sx = b->scalable ? (b->ao || b->shadow ? b->ax : g_rs_x) : 1;
    b->sy = b->scalable ? (b->ao || b->shadow ? b->ay : g_rs_y) : 1;
    uint32_t tw = t->width ? t->width : 1, th = t->height ? t->height : 1;
    if (b->scalable) {
        tw = (uint32_t)lroundf(tw * b->ax); th = (uint32_t)lroundf(th * b->ay);
        if (tw < 1) tw = 1;
        if (th < 1) th = 1;
    }
    d.width = tw;
    d.height = (t->target == 0 || t->target == 3) ? 1 : th;
    d.depth = t->target == 2 ? (t->depth ? t->depth : 1) : 1;
    if (t->target == 3) d.arrayLength = t->height ? t->height : 1;
    else if (t->target == 4 || t->target == 6) d.arrayLength = t->depth ? t->depth : 1;
    else if (t->target == 9) d.arrayLength = (t->depth ? t->depth : 6) / 6;
    d.mipmapLevelCount = t->levels ? t->levels : 1;
    if (b->scalable) {
        uint32_t m = 1, sz = tw > th ? tw : th;
        while (sz > 1) { sz >>= 1; m++; }
        if (d.mipmapLevelCount > m) d.mipmapLevelCount = m;
    }
    if (t->samples > 1) { d.sampleCount = t->samples; d.mipmapLevelCount = 1; }
    // No ShaderWrite (images are never bound on Metal) and PixelFormatView only for a texture the game views in another
    // format (backend_texture_view_format): either flag keeps Apple GPUs from compressing the texture losslessly, which
    // cost 6-11% of the GPU time at 5120x1440 (2026-10-18).
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget | (t->format_views ? MTLTextureUsagePixelFormatView : 0);
    b->format_views = t->format_views;
    d.storageMode = MTLStorageModePrivate;
    // Depth stays uncompressed: compressed, the ambient occlusion around walls, trees and furniture disappeared (every
    // lit scene, 2026-10-18), although depth sampled in isolation reads the same values either way.
    if (renderer_format_is_depth(t->format)) d.allowGPUOptimizedContents = NO;
    if (mf.force_alpha_one)
        d.swizzle = MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleGreen,
                                                  MTLTextureSwizzleBlue, MTLTextureSwizzleOne);
    id<MTLTexture> tex = [dev newTextureWithDescriptor:d];
    if (!tex) {
        LOG("[metal] texture creation failed: fmt %#x %ux%ux%u target %u\n", t->format, t->width, t->height, t->depth,
            t->target);
        d.pixelFormat = MTLPixelFormatRGBA8Unorm;
        tex = [dev newTextureWithDescriptor:d];
    }
    tex.label = [NSString stringWithFormat:@"%s fmt%#x", t->label[0] ? t->label : "tex", t->format];
    b->tex = tex;
    if (b->scalable) clear_new_target(tex);
    CFBridgingRetain(tex);
    g_tex_live++;
    g_tex_live_bytes += tex.allocatedSize;
}

bool renderer_view_needs_format_flag(MTLPixelFormat base, MTLPixelFormat view);  // renderer.m
void backend_texture_view_format(NvnTexture *t, uint32_t format) {
    if (!t->format_views && renderer_view_needs_format_flag(mtl_format(t->format).pf, mtl_format(format).pf))
        t->format_views = true;  // (tex_backend: an allocation without the flag is replaced)
}

// A texture first viewed in another format after it was allocated without PixelFormatView (not seen in the game: the
// views come with the pool registration, before the first use): reallocated with the flag. Guest-backed contents are
// uploaded again; GPU-written ones are copied over in a command buffer of their own (it sees the work submitted so
// far, not writes still being recorded).
static void texture_allow_format_views(NvnTexture *t, TexBackend *b) {
    static int nlog;
    if (nlog++ < 10)
        LOG("[metal] texture %ux%u fmt %#x: a view in another format after its first use, reallocated with format views\n",
            t->width, t->height, t->format);
    id<MTLTexture> old = b->tex;  // (a strong reference: alive for the copy)
    release_backend_texture(t, b);
    create_backend_texture(t, b);
    b->uploaded = false;
    if (b->gpu_owned && old.width == b->tex.width && old.height == b->tex.height && old.pixelFormat == b->tex.pixelFormat &&
        old.mipmapLevelCount == b->tex.mipmapLevelCount && old.arrayLength == b->tex.arrayLength &&
        old.sampleCount == b->tex.sampleCount) {
        @autoreleasepool {
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
            [blit copyFromTexture:old toTexture:b->tex];
            [blit endEncoding];
            [cb commit];
        }
    }
}

static void release_backend_texture(NvnTexture *t, TexBackend *b) {  // (also drops the renderer's views of it)
    renderer_texture_gone(NULL, (__bridge void *)b->tex);
    g_tex_live--;
    g_tex_live_bytes -= b->tex.allocatedSize;
    CFBridgingRelease((__bridge CFTypeRef)b->tex);
    (void)t;
}

void backend_texture_destroyed(NvnTexture *t) {
    interp_texture_destroyed();
    TexBackend *b = t->backend;
    renderer_texture_gone(t, NULL);  // its snapshot copy
    if (b) { reg_remove(b); release_backend_texture(t, b); free(b); }
    t->backend = NULL;
}

static uint64_t g_frame_counter;  // presents so far (the game thread)
static uint64_t full_hash_budget, full_hash_budget_frame;

static uint64_t hash_full(const uint8_t *p, uint64_t n) {
    uint64_t h = 0x9E3779B97F4A7C15ull ^ n;
    uint64_t i = 0;
    for (; i + 8 <= n; i += 8) {
        uint64_t v;
        memcpy(&v, p + i, 8);
        h = (h ^ v) * 0x100000001B3ull;
        h ^= h >> 29;
    }
    for (; i < n; i++) h = (h ^ p[i]) * 0x100000001B3ull;
    return h;
}

static uint64_t fnv_sample(const uint8_t *p, uint64_t n) {
    // cheap change detector: hash a strided sample of the data
    uint64_t h = 1469598103934665603ull;
    uint64_t step = n > 4096 ? n / 4096 : 1;
    for (uint64_t i = 0; i < n; i += step) { h ^= p[i]; h *= 1099511628211ull; }
    return h ^ n;
}

// Upload all levels/layers from block-linear guest memory.
static void upload_texture(NvnTexture *t, TexBackend *b, id<MTLBlitCommandEncoder> blit) {
    if (!t->addr || t->target == 10) return;
    // (a frame interpolation replay shows the frame's textures as it uploaded them: checked again there - a "frame" of
    // its own - it uploaded what the game had meanwhile written for the next frame, and spent the check budget)
    if (b->uploaded && g_interp_replaying) return;
    const uint64_t g_frame_counter = renderer_exec_frame();  // (the frame being translated)
    if (b->uploaded && b->checked_frame == g_frame_counter) return;  // (fast exits before any layout math)
    if (b->uploaded && !b->dynamic && ((g_frame_counter + ((uintptr_t)b >> 6)) & 7)) return;
    const FormatInfo *fi = t->layout.fmt;
    MtlFormat mf = mtl_format(t->format);
    uint64_t total = tegra_total_size(&t->layout);
    // CPU-written textures (e.g. font glyph caches) change sparsely, so a strided sample can miss
    // updates. Check at most once per frame; textures seen changing get a full hash every frame,
    // the rest a full hash on a rotating ~16 MB/frame budget plus a cheap sample otherwise.
    if (b->uploaded && b->checked_frame == g_frame_counter) return;
    // Textures that have never changed since upload (almost all: loaded from files) are re-checked every 8th
    // frame, staggered per texture; ones seen changing (glyph caches, video...) every frame.
    if (b->uploaded && !b->dynamic && ((g_frame_counter + ((uintptr_t)b >> 6)) & 7)) return;
    b->checked_frame = g_frame_counter;
    // linear textures are the CPU-written kind (the font glyph cache, 1024x2048 R8, video): checked in full every
    // frame from the start - a strided sample missed newly rasterized glyphs, so characters of new text popped in
    // seconds later (user 2026-10-08: file select "P ease se e t a i e.")
    if (t->flags & 0x10) b->dynamic = true;
    if (full_hash_budget_frame != g_frame_counter) { full_hash_budget_frame = g_frame_counter; full_hash_budget = 4 << 20; }
    const uint8_t *mem = (const uint8_t *)(uintptr_t)t->addr;
    static int always_full = -1;
    if (always_full < 0) always_full = getenv("LARECOMP_TEX_FULLHASH") ? 1 : 0;
    bool full = b->dynamic || !b->uploaded || always_full;
    if (!full && g_frame_counter - b->full_frame >= 120 && full_hash_budget >= total) { full = true; full_hash_budget -= total; }
    bool identified_now = !b->tp;  // (button prompts / Hero Mode icon: re-uploaded when their look changes)
    if (identified_now) b->tp = texpatch_marker(t);
    bool restyle = b->tp > 0 && b->tp <= TEXPATCH_RECOLOUR_BASE && b->uploaded && b->tp_gen != texpatch_generation();
    bool fast = tex_fast_hash();  // (runtime/nvn/tex_hash.h; LARECOMP_TEX_FASTHASH=0: the previous hashes)
    if (!full && !restyle) {
        uint64_t sh = fast ? tex_hash_sample(mem, total) : fnv_sample(mem, total);
        if (sh == b->sample_hash) return;
    }
    extern void slow_note_full_hash(void), slow_note_upload(uint64_t bytes);  // (slowframe.h)
    slow_note_full_hash();
    uint64_t h = fast ? tex_hash_full(mem, total) : hash_full(mem, total);
    b->full_frame = g_frame_counter;
    // (the sample is only compared while the texture isn't dynamic, and a dynamic one stays so: none for those)
    if (!fast) b->sample_hash = fnv_sample(mem, total);
    else if (!b->dynamic && !(b->uploaded && h != b->data_hash)) b->sample_hash = tex_hash_sample(mem, total);
    if (b->uploaded && h == b->data_hash && !restyle) return;
    if (b->uploaded && h != b->data_hash) b->dynamic = true;
    // new contents (the game reused the memory for another image, or the data arrived after the first check): which
    // known texture it is, if any, is decided again before this upload patches it
    if (!identified_now && h != b->data_hash) b->tp = texpatch_marker(t);
    if (b->tp > 0) b->tp_gen = texpatch_generation();
    b->data_hash = h;
    b->uploaded = true;
    slow_note_upload(total);
    // callers without an encoder get a private upload command buffer, created only when needed
    id<MTLCommandBuffer> own_cb = nil;
    if (!blit) { own_cb = [queue commandBuffer]; blit = [own_cb blitCommandEncoder]; }
    uint32_t layers = t->layout.layers ? t->layout.layers : 1;
    uint64_t layer_size = tegra_layer_size(&t->layout);
    bool linear = (t->flags & 0x10) != 0;
    for (uint32_t layer = 0; layer < layers; layer++) {
        for (uint32_t lv = 0; lv < t->layout.levels; lv++) {
            LevelLayout l = tegra_level(&t->layout, lv);
            uint32_t row = l.wb * fi->bpb;
            uint64_t sz = (uint64_t)row * l.hb * l.d;
            uint8_t *lin = malloc(sz);
            const uint8_t *src = (const uint8_t *)(uintptr_t)t->addr + layer * layer_size + l.offset;
            if (linear) {
                for (uint32_t y = 0; y < l.hb; y++) memcpy(lin + (uint64_t)y * row, src + y * t->stride, row);
            } else {
                tegra_deswizzle(src, lin, l.wb, l.hb, l.d, fi->bpb, l.block_height_log2, l.block_depth_log2);
            }
            if (b->tp > 0 && layer == 0) texpatch_apply(b->tp - 1, lv, lin, l.w, l.h, row);
            uint8_t *data = lin;
            uint32_t out_row = row;
            static int bc5log;  // LARECOMP_LOG_BC5: endpoint bytes of BC5 (0x4B/0x4C) textures (unorm ~128 vs snorm ~0)
            if ((t->format == 0x4B || t->format == 0x4C) && lv == 0 && bc5log < 12 && getenv("LARECOMP_LOG_BC5")) {
                bc5log++;
                int hist[4] = {0};
                for (uint64_t i = 0; i + 16 <= sz; i += 16) { hist[lin[i] >> 6]++; hist[lin[i + 8] >> 6]++; }
                LOG("[bc5] fmt %#x %ux%u endpoint0 quartiles (0-63,64-127,128-191,192-255): %d %d %d %d\n", t->format, l.w, l.h,
                    hist[0], hist[1], hist[2], hist[3]);
            }
            if (mf.expand_rgb && fi->bpb == 3) {  // RGB8 -> RGBA8
                uint64_t n = (uint64_t)l.wb * l.hb * l.d;
                data = malloc(n * 4);
                for (uint64_t i = 0; i < n; i++) {
                    data[i * 4] = lin[i * 3]; data[i * 4 + 1] = lin[i * 3 + 1]; data[i * 4 + 2] = lin[i * 3 + 2];
                    data[i * 4 + 3] = 255;
                }
                out_row = l.wb * 4;
                free(lin);
                lin = data;
            }
            uint64_t out_sz = (uint64_t)out_row * l.hb * l.d;
            id<MTLBuffer> staging = [dev newBufferWithBytes:data length:out_sz options:MTLResourceStorageModeShared];
            free(lin);
            // the copy stays inside the texture's level: one allocated at the internal resolution (16:9, render
            // target sized - the save slots' screenshots on the title screen) can still be filled from the CPU, and its
            // full-size data overran the scaled texture (a GPU fault on Windows: runtime/nvn/vulkan/textures.c)
            NSUInteger lw = MAX(b->tex.width >> lv, 1), lh = MAX(b->tex.height >> lv, 1), ld = MAX(b->tex.depth >> lv, 1);
            MTLSize size = MTLSizeMake(MIN((NSUInteger)l.w, lw), MIN((NSUInteger)l.h, lh), MIN((NSUInteger)l.d, ld));
            NSUInteger slice = layer;
            [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:out_row
                 sourceBytesPerImage:(NSUInteger)out_row * l.hb sourceSize:size toTexture:b->tex
                    destinationSlice:slice destinationLevel:lv destinationOrigin:MTLOriginMake(0, 0, 0)];
        }
    }
    if (own_cb) { [blit endEncoding]; [own_cb commit]; }
}

id<MTLTexture> renderer_texture(NvnTexture *t, id<MTLBlitCommandEncoder> blit, bool for_render) {
    TexBackend *b = tex_backend(t);
    if (for_render) b->gpu_owned = true;
    else if (!b->gpu_owned) upload_texture(t, b, blit);
    return b->tex;
}

// A GPU write (render target, copy destination): the contents are at the current render scale from here on.
void renderer_mark_gpu_owned(NvnTexture *t) {
    TexBackend *b = tex_backend(t);
    b->gpu_owned = true;
    if (b->scalable && !b->ao && !b->shadow) { b->sx = g_rs_x; b->sy = g_rs_y; }
}
// The tap scale of the ambient occlusion's own blurs (translate.c ao_grid_fix): the AO's scale for a draw into one of
// its 480x270 targets (the two blurs after the AO pass), 0 for any other target.
float renderer_ao_blur_scale(NvnTexture *t) {
    TexBackend *b = t ? (TexBackend *)t->backend : NULL;
    return b && b->ao && t->format == 0x1 && t->width == 480 ? b->sx : 0;
}
// The part of a scalable texture its contents occupy (Dynamic: the render scale over the allocation scale; 1 otherwise).
void renderer_texture_fraction(NvnTexture *t, float *fx, float *fy) {
    TexBackend *b = t ? (TexBackend *)t->backend : NULL;
    *fx = *fy = 1;
    if (b && b->scalable && b->ax > 0 && b->ay > 0) { *fx = b->sx / b->ax; *fy = b->sy / b->ay; }
}
bool renderer_is_gpu_owned(NvnTexture *t) { return tex_backend(t)->gpu_owned; }

void backend_pool_written(uint64_t addr, uint64_t size) { (void)addr; (void)size; }

// Host-produced texel data (decoded video): upload straight into the Metal texture.
static void upload_rgba_now(NvnTexture *t, const void *rgba, uint32_t w, uint32_t h, uint32_t stride) {
    TexBackend *b = tex_backend(t);
    b->gpu_owned = true;
    @autoreleasepool {
        id<MTLBuffer> staging = [dev newBufferWithBytes:rgba length:(NSUInteger)stride * h options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:stride sourceBytesPerImage:(NSUInteger)stride * h
                  sourceSize:MTLSizeMake(MIN(w, b->tex.width), MIN(h, b->tex.height), 1) toTexture:b->tex
            destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        [cb commit];
    }
}

// Decoded video as NV12 (Y plane, then interleaved UV at uv_off; runtime/hle/movie.c), converted to RGBA on the GPU
// into the game's texture: the CPU conversion (swscale) plus an RGBA upload four times the size of the planes cost
// mid-range CPUs most of a frame at the movies' 60 fps. Limited range BT.601, as swscale did (the movies declare no
// matrix). false: the texture's format isn't one this handles - the caller converts on the CPU.
static bool nv12_raw_format(MTLPixelFormat pf, MTLPixelFormat *raw) {
    if (pf == MTLPixelFormatRGBA8Unorm || pf == MTLPixelFormatRGBA8Unorm_sRGB) *raw = MTLPixelFormatRGBA8Unorm;
    else if (pf == MTLPixelFormatBGRA8Unorm || pf == MTLPixelFormatBGRA8Unorm_sRGB) *raw = MTLPixelFormatBGRA8Unorm;
    else return false;
    return true;
}

// Movie frames (runtime/hle/movie.c, the game thread): queued behind the lists already submitted (rqueue.c), as a
// copy; the decoder reuses its buffers.
void renderer_upload_rgba(NvnTexture *t, const void *rgba, uint32_t w, uint32_t h, uint32_t stride) {
    if (!rq_on()) { upload_rgba_now(t, rgba, w, h, stride); return; }
    size_t n = (size_t)stride * h;
    void *copy = malloc(n);
    memcpy(copy, rgba, n);
    rq_upload(t, RQ_UPLOAD_RGBA, copy, w, h, stride, 0);
}
static bool upload_nv12_now(NvnTexture *t, const void *nv12, uint32_t w, uint32_t h, uint32_t stride, uint32_t uv_off);
bool renderer_upload_nv12(NvnTexture *t, const void *nv12, uint32_t w, uint32_t h, uint32_t stride, uint32_t uv_off) {
    if (!rq_on()) return upload_nv12_now(t, nv12, w, h, stride, uv_off);
    MTLPixelFormat raw;
    if (!nv12_raw_format(mtl_format(t->format).pf, &raw)) return false;
    size_t n = (size_t)stride * h * 3 / 2;  // (the planes: as the caller's buffer, stride * h * 3 / 2 bytes)
    if (uv_off + (size_t)stride * h / 2 > n) n = uv_off + (size_t)stride * h / 2;
    void *copy = malloc(n);
    memcpy(copy, nv12, n);
    rq_upload(t, RQ_UPLOAD_NV12, copy, w, h, stride, uv_off);
    return true;
}
void backend_upload_now(NvnTexture *t, int kind, void *data, uint32_t w, uint32_t h, uint32_t stride, uint32_t uv_off) {
    if (kind == RQ_UPLOAD_RGBA) upload_rgba_now(t, data, w, h, stride);
    else upload_nv12_now(t, data, w, h, stride, uv_off);
    free(data);
}
extern void *objc_autoreleasePoolPush(void);
extern void objc_autoreleasePoolPop(void *);
void *backend_pool_push(void) { return objc_autoreleasePoolPush(); }
void backend_pool_pop(void *p) { objc_autoreleasePoolPop(p); }

static bool upload_nv12_now(NvnTexture *t, const void *nv12, uint32_t w, uint32_t h, uint32_t stride, uint32_t uv_off) {
    TexBackend *b = tex_backend(t);
    MTLPixelFormat pf = b->tex.pixelFormat, raw;  // (the bytes as written, as the RGBA upload did: no sRGB encoding)
    if (!nv12_raw_format(pf, &raw)) return false;
    static id<MTLTexture> ty, tuv;
    static id<MTLRenderPipelineState> pipes[2];
    static id<MTLSamplerState> samp;
    if (!samp) {
        static const char *src =
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "struct V { float4 pos [[position]]; float2 uv; };\n"
            "vertex V vs(uint vid [[vertex_id]]) {\n"
            "  float2 p = float2((vid << 1) & 2, vid & 2);\n"
            "  V o; o.pos = float4(p * 2.0 - 1.0, 0, 1); o.uv = float2(p.x, 1.0 - p.y); return o; }\n"
            "fragment float4 fs(V in [[stage_in]], texture2d<float> ty [[texture(0)]], texture2d<float> tuv [[texture(1)]],\n"
            "                   sampler s [[sampler(0)]]) {\n"
            "  float y = (ty.sample(s, in.uv).r - 16.0 / 255.0) * (255.0 / 219.0);\n"
            "  float2 c = (tuv.sample(s, in.uv).rg - 128.0 / 255.0) * (255.0 / 224.0);\n"
            "  return float4(saturate(float3(y + 1.402 * c.y, y - 0.344136 * c.x - 0.714136 * c.y, y + 1.772 * c.x)), 1.0); }\n";
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:@(src) options:nil error:&err];
        if (!lib) { LOG("[movie] NV12 shader: %s\n", err.localizedDescription.UTF8String); return false; }
        for (int i = 0; i < 2; i++) {
            MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
            pd.vertexFunction = [lib newFunctionWithName:@"vs"];
            pd.fragmentFunction = [lib newFunctionWithName:@"fs"];
            pd.colorAttachments[0].pixelFormat = i ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGBA8Unorm;
            pipes[i] = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
            if (!pipes[i]) { LOG("[movie] NV12 pipeline: %s\n", err.localizedDescription.UTF8String); return false; }
        }
        MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
        sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
        sd.sAddressMode = sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
        samp = [dev newSamplerStateWithDescriptor:sd];
        LOG("[movie] video frames converted to RGBA on the GPU\n");
    }
    if (!ty || ty.width != w || ty.height != h) {  // (the planes, reused: one movie size at a time)
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm width:w
                                                                                    height:h mipmapped:NO];
        d.storageMode = MTLStorageModePrivate;
        d.usage = MTLTextureUsageShaderRead;
        ty = [dev newTextureWithDescriptor:d];
        d.pixelFormat = MTLPixelFormatRG8Unorm;
        d.width = w / 2;
        d.height = h / 2;
        tuv = [dev newTextureWithDescriptor:d];
    }
    b->gpu_owned = true;
    @autoreleasepool {
        id<MTLBuffer> staging = [dev newBufferWithBytes:nv12 length:(NSUInteger)uv_off + (NSUInteger)stride * (h / 2)
                                                options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        [blit copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:stride sourceBytesPerImage:(NSUInteger)stride * h
                  sourceSize:MTLSizeMake(w, h, 1) toTexture:ty destinationSlice:0 destinationLevel:0
           destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit copyFromBuffer:staging sourceOffset:uv_off sourceBytesPerRow:stride sourceBytesPerImage:(NSUInteger)stride * (h / 2)
                  sourceSize:MTLSizeMake(w / 2, h / 2, 1) toTexture:tuv destinationSlice:0 destinationLevel:0
           destinationOrigin:MTLOriginMake(0, 0, 0)];
        [blit endEncoding];
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = pf == raw ? b->tex : [b->tex newTextureViewWithPixelFormat:raw];
        rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
        [enc setRenderPipelineState:pipes[raw == MTLPixelFormatBGRA8Unorm]];
        [enc setViewport:(MTLViewport){0, 0, MIN(w, b->tex.width), MIN(h, b->tex.height), 0, 1}];
        [enc setFragmentTexture:ty atIndex:0];
        [enc setFragmentTexture:tuv atIndex:1];
        [enc setFragmentSamplerState:samp atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        [cb commit];
    }
    return true;
}

// ================================================================== init / window
static const char *present_src =
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct V { float4 pos [[position]]; float2 uv; float4 cr [[flat]]; };\n"
    "vertex V vs(uint vid [[vertex_id]], constant float4 *pv [[buffer(0)]]) {\n"
    "  float2 p = float2((vid << 1) & 2, vid & 2);\n"
    "  V o; o.pos = float4(p * 2.0 - 1.0, 0, 1);\n"
    "  float2 uv = float2(p.x, pv[0].x > 0.5 ? p.y : 1.0 - p.y); o.uv = pv[1].xy + uv * pv[1].zw;\n"
    "  o.cr = float4(pv[1].xy, pv[1].xy + pv[1].zw); return o; }\n"
    "fragment float4 fs(V in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]],\n"
    "                   constant float4 *fb [[buffer(0)]]) {\n"  // (fb[0]: the screen filter + downscale ratio; fb[1]: photo colour)
    "  float3 c; float4 pf = fb[0];\n"
    PRESENT_AREA_SRC("float2", "float3", "int", "t.read(uint2(x, y))", "float2(t.get_width(), t.get_height())",
                     "select(pow((q + 0.055) / 1.055, float3(2.4)), q / 12.92, q <= 0.04045)",
                     "select(1.055 * pow(a, float3(1.0 / 2.4)) - 0.055, a * 12.92, a <= 0.0031308)",
                     "t.sample(s, in.uv)", "in.uv", "in.cr")
    SCREEN_FILTER_SRC("float3")  // (the screen filter: screen_filter.h)
    "  float y = dot(c, float3(0.2126, 0.7152, 0.0722));\n"  // (photo mode exposure / saturation: photo_mode_color)
    "  return float4(clamp(mix(float3(y), c, fb[1].y) * fb[1].x, 0.0, 1.0), 1.0); }\n";

void backend_init(void) {
    while (!atomic_load(&ui_ready)) usleep(1000);
    queue = [dev newCommandQueue];
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:@(present_src) options:nil error:&err];
    if (!lib) FATAL("present shader: %s\n", err.localizedDescription.UTF8String);
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"vs"];
    pd.fragmentFunction = [lib newFunctionWithName:@"fs"];
    pd.colorAttachments[0].pixelFormat = layer.pixelFormat;
    present_pipe = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    present_sampler = [dev newSamplerStateWithDescriptor:sd];
    // Wrap the guest heap: memory pools live there, and GPU addresses are guest addresses.
    g_guest_buffer_base = HEAP_BASE;
    g_guest_buffer = [dev newBufferWithBytesNoCopy:(void *)HEAP_BASE length:HEAP_MAX
                                           options:MTLResourceStorageModeShared deallocator:nil];
    if (!g_guest_buffer) FATAL("cannot wrap guest heap in a Metal buffer (max %llu)\n", (uint64_t)dev.maxBufferLength);
    renderer_init(dev);
    if (getenv("LARECOMP_ASPECT_TEST") && g_ga) {  // (g_ga: a game version selected - not on the start screen)  // experiment: widen the game's 16:9 aspect constant
        float *k = (float *)(uintptr_t)GA(ASPECT_LITERAL);
        mprotect((void *)((uintptr_t)k & ~0x3fffull), 0x4000, PROT_READ | PROT_WRITE);
        LOG("[aspect] constant %f -> %f\n", *k, (float)atof(getenv("LARECOMP_ASPECT_TEST")));
        *k = (float)atof(getenv("LARECOMP_ASPECT_TEST"));
    }
    LOG("[metal] %s, heap buffer %llu MB\n", dev.name.UTF8String, (uint64_t)HEAP_MAX >> 20);
}

id<MTLCommandQueue> renderer_queue(void) { return queue; }

// ---- in-place reboot (runtime/main.c teardown; main thread, guest threads stopped)
static NvnTexture *g_last_presented;
// Every game texture goes (the NvnTexture structs themselves are leaked: guest memory pointed at them), the
// renderer drops what is keyed by guest addresses / objects, and the heap wrapper is let go: guest memory is
// about to be replaced (backend_guest_memory_reset wraps the new pages).
static void ip_stop(void);
void backend_reset(void) {
    if (!queue) return;  // the game never initialised NVN
    ip_stop();  // (frame interpolation's presenter: the start screen draws the window next)
    rq_drain();  // (the render thread: everything queued ran; it idles while the game is down)
    extern void renderer_reset(void);
    extern void renderer_flush(void);
    renderer_flush();  // (everything submitted has completed)
    int n = g_reg_n;
    while (g_reg_n > 0) backend_texture_destroyed(g_reg[g_reg_n - 1]);
    renderer_reset();
    g_last_presented = NULL;
    g_guest_buffer = nil;
    LOG("[metal] reboot: %d textures released (%d left alive, %.0f MB)\n", n, g_tex_live, g_tex_live_bytes / 1048576.0);
}

void backend_guest_memory_reset(void) {
    if (!queue) return;
    g_guest_buffer = [dev newBufferWithBytesNoCopy:(void *)HEAP_BASE length:HEAP_MAX
                                           options:MTLResourceStorageModeShared deallocator:nil];
    if (!g_guest_buffer) FATAL("cannot wrap guest heap in a Metal buffer\n");
}

// The window goes black while the game is down (instead of holding its last frame).
void backend_clear_window(void) {
    if (!layer || !dev || rq_stopping()) return;
    ip_stop();
    rq_drain();
    @autoreleasepool {
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        if (!drawable) return;
        id<MTLCommandQueue> q = queue ? queue : [dev newCommandQueue];
        id<MTLCommandBuffer> cb = [q commandBuffer];
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = drawable.texture;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        [[cb renderCommandEncoderWithDescriptor:rp] endEncoding];
        [cb presentDrawable:drawable];
        [cb commit];
        [cb waitUntilCompleted];
    }
}

// ================================================================== screenshots
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

void renderer_save_texture(id<MTLTexture> tex, const char *path);

// Scanout shows the bytes the game wrote: sample sRGB textures through a non-sRGB view so the
// present/screenshot shaders pass them through instead of decoding to linear.
static id<MTLTexture> raw_view(id<MTLTexture> t) {
    MTLPixelFormat pf = t.pixelFormat;
    MTLPixelFormat raw = pf == MTLPixelFormatRGBA8Unorm_sRGB ? MTLPixelFormatRGBA8Unorm
                       : pf == MTLPixelFormatBGRA8Unorm_sRGB ? MTLPixelFormatBGRA8Unorm : pf;
    if (raw == pf) return t;
    id<MTLTexture> v = [t newTextureViewWithPixelFormat:raw];
    return v ? v : t;
}

static void save_png(id<MTLTexture> tex, const char *path) { renderer_save_texture(tex, path); }

// MetalFX spatial upscaling (Video tab "Upscaler" = MetalFX). metalfx_upscale() decides (and sets up the scaler for
// this input / output size); metalfx_encode() runs it and returns the upscaled image.
#ifndef HAVE_METALFX
static id<MTLTexture> metalfx_upscale(id<MTLCommandBuffer> cb, id<MTLTexture> in, float fx, float fy, double ow_d, double oh_d) {
    (void)cb; (void)in; (void)fx; (void)fy; (void)ow_d; (void)oh_d;
    return nil;
}
#else
static id<MTLFXSpatialScaler> g_fx;
static id<MTLTexture> g_fx_out;
static NSUInteger g_fx_iw, g_fx_ih, g_fx_ow, g_fx_oh;
static MTLPixelFormat g_fx_fmt;
static id<MTLTexture> metalfx_upscale(id<MTLCommandBuffer> cb, id<MTLTexture> in, float fx, float fy, double ow_d, double oh_d) {
    (void)cb;
    if (g_settings.upscaler != UPSCALE_METALFX) return nil;
    static int supported = -1;
    if (supported < 0) {
        supported = [MTLFXSpatialScalerDescriptor supportsDevice:dev] ? 1 : 0;
        LOG("[metalfx] spatial scaler %s\n", supported ? "available" : "not supported on this GPU");
    }
    if (!supported) return nil;
    NSUInteger ow = (NSUInteger)lround(ow_d), oh = (NSUInteger)lround(oh_d);
    if (ow <= in.width * fx + 1 && oh <= in.height * fy + 1) return nil;  // not an upscale: plain sampling is right
    if (ow > 16384) ow = 16384;
    if (oh > 16384) oh = 16384;
    if (!g_fx || g_fx_iw != in.width || g_fx_ih != in.height || g_fx_ow != ow || g_fx_oh != oh || g_fx_fmt != in.pixelFormat) {
        MTLFXSpatialScalerDescriptor *d = [MTLFXSpatialScalerDescriptor new];
        d.inputWidth = in.width; d.inputHeight = in.height;
        d.outputWidth = ow; d.outputHeight = oh;
        d.colorTextureFormat = in.pixelFormat;
        d.outputTextureFormat = in.pixelFormat;
        d.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;  // (gamma-encoded 8-bit image)
        g_fx = [d newSpatialScalerWithDevice:dev];
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:in.pixelFormat width:ow height:oh mipmapped:NO];
        td.usage = g_fx ? g_fx.outputTextureUsage | MTLTextureUsageShaderRead : MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModePrivate;
        g_fx_out = [dev newTextureWithDescriptor:td];
        g_fx_iw = in.width; g_fx_ih = in.height; g_fx_ow = ow; g_fx_oh = oh; g_fx_fmt = in.pixelFormat;
        LOG("[metalfx] %lux%lu -> %lux%lu (%s)\n", (unsigned long)in.width, (unsigned long)in.height, (unsigned long)ow,
            (unsigned long)oh, g_fx ? "ok" : "FAILED");
    }
    return g_fx && g_fx_out ? g_fx_out : nil;
}
#endif
// SMAA 1x (Video tab "Anti-aliasing"; third_party/smaa, MIT; as runtime/nvn/vulkan/shaders.c / exec.c): luma edges ->
// blending weights -> neighbourhood blending, at the game image's size, before the present / MetalFX. The reference
// SMAA.hlsl has no Metal mode: it is built through its SMAA_CUSTOM_SL porting macros, with a few textual fixes for
// MSL (out / inout parameters and array parameters as references, no swizzles bound to them, no discard in a
// helper). The render-target size is a literal in the source (SMAA's preferred form): the library is compiled for
// each new image size, on first use - a problem there is logged once and turns SMAA off. Metal's texture origin is
// top-left, as SMAA expects.
static NSString *smaa_msl(NSUInteger w, NSUInteger h) {
    extern const char smaa_hlsl_src[];
    NSMutableString *s = [NSMutableString stringWithUTF8String:smaa_hlsl_src];
    struct { const char *from, *to; } fix[] = {
        {"inout float2 variable", "thread float2 &variable"},
        {"inout float4 variable", "thread float4 &variable"},
        {"SMAAMovc(cond.xy, variable.xy, value.xy);", "variable = select(variable, value, cond);"},
        {"SMAAMovc(cond.zw, variable.zw, value.zw);", ""},
        {"out float4 offset[3]", "thread float4 (&offset)[3]"},
        {"float4 offset[3]", "thread float4 (&offset)[3]"},
        {"thread thread float4 (&offset)[3]", "thread float4 (&offset)[3]"},
        {"out float2 pixcoord", "thread float2 &pixcoord"},
        {"out float4 offset)", "thread float4 &offset)"},
        {"out float2 e)", "thread float2 &e)"},
        {"inout float2 weights", "thread float2 &weights"},
        {"SMAADetectHorizontalCornerPattern(SMAATexturePass2D(edgesTex), weights.rg, coords.xyzy, d);",
         "{ float2 w_ = weights.rg; SMAADetectHorizontalCornerPattern(SMAATexturePass2D(edgesTex), w_, coords.xyzy, d); weights.rg = w_; }"},
        {"SMAADetectVerticalCornerPattern(SMAATexturePass2D(edgesTex), weights.ba, coords.xyxz, d);",
         "{ float2 w_ = weights.ba; SMAADetectVerticalCornerPattern(SMAATexturePass2D(edgesTex), w_, coords.xyxz, d); weights.ba = w_; }"},
        {"        discard;", "        return float2(0.0, 0.0);"},
    };
    for (size_t i = 0; i < sizeof fix / sizeof fix[0]; i++)
        [s replaceOccurrencesOfString:@(fix[i].from) withString:@(fix[i].to) options:0 range:NSMakeRange(0, s.length)];
    NSString *head = [NSString stringWithFormat:
        @"#include <metal_stdlib>\n"
        "using namespace metal;\n"
        "#define SMAA_CUSTOM_SL\n"
        "#define SMAA_PRESET_HIGH\n"
        "#define SMAA_RT_METRICS float4(%.9g, %.9g, %.1f, %.1f)\n"
        "constexpr sampler LinearSampler(filter::linear, address::clamp_to_edge);\n"
        "constexpr sampler PointSampler(filter::nearest, address::clamp_to_edge);\n"
        "#define SMAATexture2D(tex) texture2d<float> tex\n"
        "#define SMAATexturePass2D(tex) tex\n"
        "#define SMAASampleLevelZero(tex, coord) tex.sample(LinearSampler, coord, level(0.0))\n"
        "#define SMAASampleLevelZeroPoint(tex, coord) tex.sample(PointSampler, coord, level(0.0))\n"
        "#define SMAASampleLevelZeroOffset(tex, coord, offset) tex.sample(LinearSampler, coord, level(0.0), offset)\n"
        "#define SMAASample(tex, coord) tex.sample(LinearSampler, coord)\n"
        "#define SMAASamplePoint(tex, coord) tex.sample(PointSampler, coord)\n"
        "#define SMAASampleOffset(tex, coord, offset) tex.sample(LinearSampler, coord, offset)\n"
        "#define SMAA_FLATTEN\n"
        "#define SMAA_BRANCH\n"
        "#define lerp(a, b, t) mix(a, b, t)\n"
        "#define mad(a, b, c) fma(a, b, c)\n",
        1.0 / w, 1.0 / h, (double)w, (double)h];
    NSString *tail =
        @"struct V { float4 pos [[position]]; };\n"
        "vertex V smaa_vs(uint vid [[vertex_id]]) {\n"
        "  float2 p = float2((vid << 1) & 2, vid & 2);\n"
        "  V o; o.pos = float4(p * 2.0 - 1.0, 0, 1); return o; }\n"
        "fragment float4 smaa_edge(V in [[stage_in]], texture2d<float> t0 [[texture(0)]]) {\n"
        "  float2 uv = in.pos.xy * SMAA_RT_METRICS.xy;\n"
        "  float4 off[3];\n"
        "  SMAAEdgeDetectionVS(uv, off);\n"
        "  return float4(SMAALumaEdgeDetectionPS(uv, off, t0), 0.0, 0.0); }\n"
        "fragment float4 smaa_weight(V in [[stage_in]], texture2d<float> t0 [[texture(0)]], texture2d<float> t1 [[texture(1)]],\n"
        "                            texture2d<float> t2 [[texture(2)]]) {\n"
        "  float2 uv = in.pos.xy * SMAA_RT_METRICS.xy, pix;\n"
        "  float4 off[3];\n"
        "  SMAABlendingWeightCalculationVS(uv, pix, off);\n"
        "  return SMAABlendingWeightCalculationPS(uv, pix, off, t0, t1, t2, float4(0.0)); }\n"
        "fragment float4 smaa_blend(V in [[stage_in]], texture2d<float> t0 [[texture(0)]], texture2d<float> t1 [[texture(1)]]) {\n"
        "  float2 uv = in.pos.xy * SMAA_RT_METRICS.xy;\n"
        "  float4 off;\n"
        "  SMAANeighborhoodBlendingVS(uv, off);\n"
        "  return float4(SMAANeighborhoodBlendingPS(uv, off, t0, t1).rgb, 1.0); }\n";
    return [NSString stringWithFormat:@"%@%@%@", head, s, tail];
}

static id<MTLTexture> smaa_target(id<MTLTexture> old, NSUInteger w, NSUInteger h, MTLPixelFormat f) {
    if (old && old.width == w && old.height == h && old.pixelFormat == f) return old;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    td.storageMode = MTLStorageModePrivate;
    return [dev newTextureWithDescriptor:td];
}

static NSUInteger smaa_area_w, smaa_area_h;  // the part of the image the passes cover (0: all of it)
static void smaa_pass(id<MTLCommandBuffer> cb, id<MTLRenderPipelineState> p, id<MTLTexture> dst, bool clear,
                      id<MTLTexture> t0, id<MTLTexture> t1, id<MTLTexture> t2) {
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dst;
    if (smaa_area_w) rp.renderTargetWidth = smaa_area_w, rp.renderTargetHeight = smaa_area_h;
    rp.colorAttachments[0].loadAction = clear ? MTLLoadActionClear : MTLLoadActionDontCare;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
    [e setRenderPipelineState:p];
    [e setFragmentTexture:t0 atIndex:0];
    if (t1) [e setFragmentTexture:t1 atIndex:1];
    if (t2) [e setFragmentTexture:t2 atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

// fx, fy: the part of `in` its contents occupy (Dynamic resolution: the top-left part)
static id<MTLTexture> smaa_encode(id<MTLCommandBuffer> cb, id<MTLTexture> in, float fx, float fy) {
    static bool failed;  // (shader / pipeline error: logged once, SMAA stays off)
    static NSUInteger lw, lh;
    static MTLPixelFormat lf;
    static id<MTLRenderPipelineState> pe, pw, pb;
    static id<MTLTexture> area, search, edges, weights, out;
    if (failed) return in;
    if (!area) {  // the lookup textures (runtime/nvn/smaa_data.c), uploaded once
        extern const unsigned char *smaa_area_tex(void);
        extern const unsigned char *smaa_search_tex(void);
        MTLTextureDescriptor *ad = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG8Unorm width:160 height:560 mipmapped:NO];
        area = [dev newTextureWithDescriptor:ad];
        [area replaceRegion:MTLRegionMake2D(0, 0, 160, 560) mipmapLevel:0 withBytes:smaa_area_tex() bytesPerRow:160 * 2];
        MTLTextureDescriptor *sd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR8Unorm width:64 height:16 mipmapped:NO];
        search = [dev newTextureWithDescriptor:sd];
        [search replaceRegion:MTLRegionMake2D(0, 0, 64, 16) mipmapLevel:0 withBytes:smaa_search_tex() bytesPerRow:64];
    }
    if (!pe || lw != in.width || lh != in.height || lf != in.pixelFormat) {
        NSError *err = nil;
        id<MTLLibrary> lib = [dev newLibraryWithSource:smaa_msl(in.width, in.height) options:nil error:&err];
        if (!lib) { LOG("[smaa] shader: %s\n", err.localizedDescription.UTF8String); failed = true; return in; }
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [lib newFunctionWithName:@"smaa_vs"];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        pd.fragmentFunction = [lib newFunctionWithName:@"smaa_edge"];
        pe = [dev newRenderPipelineStateWithDescriptor:pd error:&err];
        pd.fragmentFunction = [lib newFunctionWithName:@"smaa_weight"];
        pw = pe ? [dev newRenderPipelineStateWithDescriptor:pd error:&err] : nil;
        pd.fragmentFunction = [lib newFunctionWithName:@"smaa_blend"];
        pd.colorAttachments[0].pixelFormat = in.pixelFormat;
        pb = pw ? [dev newRenderPipelineStateWithDescriptor:pd error:&err] : nil;
        if (!pb) { LOG("[smaa] pipeline: %s\n", err.localizedDescription.UTF8String); failed = true; return in; }
        lw = in.width; lh = in.height; lf = in.pixelFormat;
        LOG("[smaa] %lux%lu\n", (unsigned long)in.width, (unsigned long)in.height);
    }
    edges = smaa_target(edges, in.width, in.height, MTLPixelFormatRGBA8Unorm);
    weights = smaa_target(weights, in.width, in.height, MTLPixelFormatRGBA8Unorm);
    out = smaa_target(out, in.width, in.height, in.pixelFormat);
    // Dynamic resolution: only the contents' part, and 64 pixels past it (the edge searches reach 2 x 16 pixels, so
    // the contents' pixels never read past it) - the window step's cost then scales with the factor like the game's
    NSUInteger aw = MIN(in.width, (NSUInteger)ceilf(in.width * fx) + 64), ah = MIN(in.height, (NSUInteger)ceilf(in.height * fy) + 64);
    smaa_area_w = aw < in.width || ah < in.height ? aw : 0, smaa_area_h = ah;
    smaa_pass(cb, pe, edges, true, in, nil, nil);
    smaa_pass(cb, pw, weights, true, edges, area, search);
    smaa_pass(cb, pb, out, false, in, weights, nil);
    smaa_area_w = smaa_area_h = 0;
    return out;
}

static id<MTLTexture> metalfx_encode(id<MTLCommandBuffer> cb, id<MTLTexture> in, float fx, float fy) {
#ifdef HAVE_METALFX
    g_fx.colorTexture = in;
    g_fx.inputContentWidth = (NSUInteger)lround(in.width * fx);
    g_fx.inputContentHeight = (NSUInteger)lround(in.height * fy);
    g_fx.outputTexture = g_fx_out;
    [g_fx encodeToCommandBuffer:cb];
    return g_fx_out;
#else
    (void)cb; (void)fx; (void)fy;
    return in;  // (never reached: metalfx_upscale() returned nil)
#endif
}



// The part of the next saved texture its contents occupy (renderer_save_game_texture: Dynamic resolution draws into
// the top-left part of screen-sized textures; the rest holds older frames)
static float g_save_part[2] = {1, 1};

// Debug: dump an 8-bit-per-channel 2D texture's raw bytes (alpha kept, written as a separate grey PNG).
void renderer_save_texture_alpha(id<MTLTexture> tex, const char *path) {
    if (tex.pixelFormat != MTLPixelFormatRGBA8Unorm && tex.pixelFormat != MTLPixelFormatRGBA8Unorm_sRGB &&
        tex.pixelFormat != MTLPixelFormatBGRA8Unorm)
        return;
    NSUInteger w = tex.width, h = tex.height;
    if (g_save_part[0] < 1 || g_save_part[1] < 1) {  // (a game texture's contents: the top-left part, Dynamic resolution)
        w = MAX((NSUInteger)lroundf(w * g_save_part[0]), 1); h = MAX((NSUInteger)lroundf(h * g_save_part[1]), 1);
    }
    id<MTLBuffer> buf = [dev newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLBlitCommandEncoder> b = [cb blitCommandEncoder];
    [b copyFromTexture:tex sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
              toBuffer:buf destinationOffset:0 destinationBytesPerRow:w * 4 destinationBytesPerImage:w * h * 4];
    [b endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    const uint8_t *px = buf.contents;
    uint8_t *a = malloc(w * h);
    unsigned amax = 0;
    for (NSUInteger i = 0; i < w * h; i++) { a[i] = px[i * 4 + 3]; if (a[i] > amax) amax = a[i]; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceGray();
    CGContextRef ctx = CGBitmapContextCreate(a, w, h, 8, w, cs, kCGImageAlphaNone);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), false);
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    if (dest) {  // (NULL: the folder isn't there)
        CGImageDestinationAddImage(dest, img, NULL);
        CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CFRelease(url); CGImageRelease(img); CGContextRelease(ctx); CGColorSpaceRelease(cs);
    free(a);
    LOG("[metal] saved alpha %s (%lux%lu, max %u)\n", path, (unsigned long)w, (unsigned long)h, amax);
}
static float g_shot_crop[4] = {0, 0, 1, 1};  // presented crop of the current frame (screenshots match it)
static float g_shot_frac[2] = {1, 1};        // the part of the game image its contents occupy (Dynamic: shots take that part)
static bool g_save_upright;  // (set around saves of the window image: test shots under any name)
void renderer_save_texture(id<MTLTexture> tex, const char *path) {
    NSUInteger w = tex.width, h = tex.height;
    float shot_crop[4] = {0, 0, 1, 1};
    if (strstr(path, "frame_")) {
        memcpy(shot_crop, g_shot_crop, sizeof shot_crop);
        shot_crop[0] *= g_shot_frac[0]; shot_crop[1] *= g_shot_frac[1]; shot_crop[2] *= g_shot_frac[0]; shot_crop[3] *= g_shot_frac[1];
        w = (NSUInteger)(w * shot_crop[2]); h = (NSUInteger)(h * shot_crop[3]);
    } else if (g_save_part[0] < 1 || g_save_part[1] < 1) {
        shot_crop[2] = g_save_part[0]; shot_crop[3] = g_save_part[1];
        w = MAX((NSUInteger)lroundf(w * shot_crop[2]), 1); h = MAX((NSUInteger)lroundf(h * shot_crop[3]), 1);
    }
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                 width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> dst = [dev newTextureWithDescriptor:d];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dst;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    static id<MTLRenderPipelineState> pipe;
    if (!pipe) {
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        id<MTLLibrary> lib = [dev newLibraryWithSource:@(present_src) options:nil error:nil];
        pd.vertexFunction = [lib newFunctionWithName:@"vs"];
        pd.fragmentFunction = [lib newFunctionWithName:@"fs"];
        pd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        pipe = [dev newRenderPipelineStateWithDescriptor:pd error:nil];
    }
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
    float flip = renderer_origin_lower_left() ? 1.0f : 0.0f;
    [e setRenderPipelineState:pipe];
    if (g_save_upright || strstr(path, "window")) flip = 0;  // the window image is already upright
    float pv[8] = {flip, 0, 0, 0, shot_crop[0], shot_crop[1], shot_crop[2], shot_crop[3]};
    [e setVertexBytes:pv length:sizeof pv atIndex:0];
    float pf[8] = {0, 0, 0, 0, 1, 1, 0, 0};  // (neutral photo colour: the window image already has it)
    if (strstr(path, "frame_")) screen_filter_params(pf);  // (shots of the game image: as shown)
    [e setFragmentBytes:pf length:sizeof pf atIndex:0];
    [e setFragmentTexture:raw_view(tex) atIndex:0];
    [e setFragmentSamplerState:present_sampler atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    uint8_t *px = malloc(w * h * 4);
    [dst getBytes:px bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedLast);
    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), false);
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    if (dest) {  // (NULL: the folder isn't there)
        CGImageDestinationAddImage(dest, img, NULL);
        CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CFRelease(url); CGImageRelease(img); CGContextRelease(ctx); CGColorSpaceRelease(cs);
    free(px);
    LOG("[metal] saved %s (%lux%lu)\n", path, (unsigned long)w, (unsigned long)h);
}
// (debug dumps of the game's textures) only the part of t's texture its contents occupy; alpha: also the alpha PNG
void renderer_save_game_texture(NvnTexture *t, id<MTLTexture> tex, const char *path, const char *alpha_path) {
    renderer_texture_fraction(t, &g_save_part[0], &g_save_part[1]);
    renderer_save_texture(tex, path);
    if (alpha_path) renderer_save_texture_alpha(tex, alpha_path);
    g_save_part[0] = g_save_part[1] = 1;
}

// ================================================================== present

static double last_fps_time;
static pthread_mutex_t menu_mx = PTHREAD_MUTEX_INITIALIZER;  // menu_render: the render thread or the interpolation presenter

void backend_present(NvnTexture *t);
static bool direct_repeat;  // (render thread off) backend_represent's present

#if TARGET_OS_IPHONE
// ---- the app in the background (iOS): no drawing (a Metal drawable there is a crash), and the game waits in its next
// present - it pauses where it is, no CPU, no battery - until the app is in front again. The settings are saved on
// the way out: iOS ends backgrounded apps without exit(), so the exit handlers never run.
// (SDL 3 never queues these events: they reach an event watcher only, on the main thread as UIKit posts them)
static atomic_bool g_background;
extern void audio_set_background(bool bg);  // runtime/services/audio.c
static bool SDLCALL background_watch(void *ud, SDL_Event *e) {
    (void)ud;
    if (e->type == SDL_EVENT_WILL_ENTER_BACKGROUND || e->type == SDL_EVENT_DID_ENTER_BACKGROUND) {
        if (!atomic_exchange(&g_background, true)) {
            LOG("[metal] in the background: game paused\n");
            audio_set_background(true);
            input_rumble_stop();
            settings_save();
            plat_touch_shortcuts_sync();  // (the seed list as the Home Screen will offer it)
        }
    } else if ((e->type == SDL_EVENT_WILL_ENTER_FOREGROUND || e->type == SDL_EVENT_DID_ENTER_FOREGROUND) && atomic_load(&g_background)) {
        atomic_store(&g_background, false);
        audio_set_background(false);
        LOG("[metal] in the foreground: game resumed\n");
    }
    return true;
}
// the start screen's own loop (runtime/ui/launcher.mm): no drawing in the background
bool ui_in_background(void) { return atomic_load(&g_background); }
static void background_watch_install(void) {
    SDL_AddEventWatch(background_watch, NULL);
    extern void kernel_hang_paused_hook(bool (*)(void));
    kernel_hang_paused_hook(ui_in_background);  // (the kernel's hang watchdog: a backgrounded game isn't hung)
}
static void wait_foreground(void) {  // (the presenting thread)
    while (atomic_load(&g_background)) SDL_Delay(50);
}
#else
static void background_watch_install(void) {}
static void wait_foreground(void) {}
bool ui_in_background(void) { return false; }
#endif

// Present the last frame again (the game thread waits in a host dialog, e.g. the software keyboard): the overlay
// keeps drawing and taking input.
void backend_represent(void) {
    if (!g_last_presented) { SDL_Delay(16); return; }
    if (rq_on()) rq_present(g_last_presented, total_frames, false);
    else { direct_repeat = true; backend_present_now(g_last_presented, total_frames); direct_repeat = false; }
}

static int g_presents_inflight;  // present command buffers committed and not yet completed (each holds a drawable)

// The game image's placement in the window, set once per game frame (compose with update) and kept for that frame's
// in-between images.
static double pl_vx, pl_vy, pl_vw, pl_vh;
static float pl_crop[4] = {0, 0, 1, 1};
// The game image compose last drew and its sampled part (for the menu: menu_set_scene).
static id<MTLTexture> cmp_scene;
static float cmp_scene_uv[4] = {0, 0, 1, 1};

// The present pass: the game image t into dst (cleared) as the window shows it - SMAA, MetalFX, scaled and cropped.
// update: a new game frame - its placement in the window (and the next frame's render scale) is worked out here.
static void compose(id<MTLCommandBuffer> cb, NvnTexture *t, id<MTLTexture> dst, uint64_t frame, bool update) {
    TexBackend *b = t ? t->backend : NULL;
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dst;
    rp.colorAttachments[0].loadAction = MTLLoadActionClear;
    rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
    double dw = dst.width, dh = dst.height;
    extern uint64_t renderer_gpu_busy(id<MTLCommandBuffer> done, bool win);
    extern uint64_t g_gpu_interp_ns;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {  // (the upscale / scaling draw and the menu: the window's part)
        uint64_t ns = renderer_gpu_busy(done, true);
        if (!update) {  // (an in-between's)
            __atomic_add_fetch(&g_gpu_interp_ns, ns, __ATOMIC_RELAXED);
            interp_compose_gpu(ns / 1e6);
        }
    }];
    if (update) {
        // Next frame's render resolution follows the window: the 1920x1080 image scaled to fit.
        extern void widescreen_frame_end(uint64_t frame);
        widescreen_frame_end(frame);
        extern void widescreen_set_factor(float f);
        extern bool widescreen_allowed(void);
        // render scale + placement in the window: runtime/nvn/output_scale.c (Video tab "Resolution")
        // GPU busy time since the last frame (renderer.m renderer_gpu_busy: the union of the command buffers' spans): the
        // game's command buffers and the window image's (LARECOMP_DYNRES_COUNT_PRESENT=0: the game's only, as before).
        // With frame interpolation the frame's in-betweens are in it too - their replays in the game's part (they scale
        // with the resolution as the game's frame does), their present passes in the window's - so Dynamic budgets a game
        // frame and its in-betweens together, as they have to fit before the next game frame.
        extern uint64_t g_gpu_total_ns, g_gpu_win_ns, g_gpu_sum_ns;
        static uint64_t gpu_prev, win_prev, sum_prev;
        static int count_present = -1;
        if (count_present < 0) count_present = !getenv("LARECOMP_DYNRES_COUNT_PRESENT") || atoi(getenv("LARECOMP_DYNRES_COUNT_PRESENT"));
        uint64_t gpu_now = __atomic_load_n(&g_gpu_total_ns, __ATOMIC_RELAXED), win_now = __atomic_load_n(&g_gpu_win_ns, __ATOMIC_RELAXED);
        uint64_t sum_now = __atomic_load_n(&g_gpu_sum_ns, __ATOMIC_RELAXED);
        double game_ms = gpu_prev ? (gpu_now - gpu_prev) / 1e6 : -1, win_ms = count_present ? (win_now - win_prev) / 1e6 : -1;
        if (gpu_prev) output_scale_note_sum((sum_now - sum_prev) / 1e6);  // (the [dynres] line: the spans' plain sum too)
        gpu_prev = gpu_now, win_prev = win_now, sum_prev = sum_now;
        OutScale os;
        output_scale(dw, dh, widescreen_allowed(), SDL_GetTicksNS() / 1e9, game_ms, win_ms, &os);
        double vx = os.vx, vy = os.vy, vw = os.vw, vh = os.vh, shape = os.shape;
        // interiors / dungeons: their 16:9 centre, or the part inside a room wider than one screen
        extern void widescreen_present_crop(uint64_t, double, float *, double *, double *, double *, double *);
        float crop[4];  // uv origin and size
        widescreen_present_crop(frame, shape, crop, &vx, &vy, &vw, &vh);
        photo_mode_compose(crop, dw, dh, &vx, &vy, &vw, &vh);
        widescreen_set_factor((float)shape);
        output_scale_log((unsigned long long)frame, dw, dh, &os);  // (diagnostics: [scale] on a change)
        extern void renderer_set_alloc_scale(float ax, float ay);
        renderer_set_alloc_scale((float)os.ax, (float)os.ay);
        renderer_set_scale((float)os.sx, (float)os.sy);
        pl_vx = vx, pl_vy = vy, pl_vw = vw, pl_vh = vh;
        memcpy(pl_crop, crop, sizeof crop);
    }
    double vx = pl_vx, vy = pl_vy, vw = pl_vw, vh = pl_vh;
    float crop[4];
    memcpy(crop, pl_crop, sizeof crop);
    if (b && b->tex) {
        id<MTLTexture> src = raw_view(b->tex);
        // Dynamic: the image occupies the top-left part of the texture (its contents' scale over the allocation's)
        extern void renderer_texture_fraction(NvnTexture *t, float *fx, float *fy);
        float fx, fy;
        renderer_texture_fraction(t, &fx, &fy);
        g_shot_frac[0] = fx; g_shot_frac[1] = fy;
        // SMAA (Video tab "Anti-aliasing"): first, at the game image's size (MetalFX then upscales its result)
        if (g_settings.antialias == AA_SMAA) {
            [enc endEncoding];
            src = smaa_encode(cb, src, fx, fy);
            MTLRenderPassDescriptor *rp2 = [MTLRenderPassDescriptor renderPassDescriptor];
            rp2.colorAttachments[0].texture = dst;
            rp2.colorAttachments[0].loadAction = MTLLoadActionLoad;
            rp2.colorAttachments[0].storeAction = MTLStoreActionStore;
            enc = [cb renderCommandEncoderWithDescriptor:rp2];
        }
        // MetalFX (Video tab "Upscaler"): when the game image is smaller than its place in the window, Apple's
        // spatial upscaler brings it to the window's size first (the whole image, so the interior crop below
        // still applies); the present pass then samples it about 1:1. Its own pass: the window image's pass is
        // ended and resumed (load) around it.
        id<MTLTexture> up = metalfx_upscale(cb, src, fx, fy, vw / crop[2], vh / crop[3]);
        if (up) {
            [enc endEncoding];
            up = metalfx_encode(cb, src, fx, fy);  // (the scaler maps the content part to its whole output)
            MTLRenderPassDescriptor *rp2 = [MTLRenderPassDescriptor renderPassDescriptor];
            rp2.colorAttachments[0].texture = dst;
            rp2.colorAttachments[0].loadAction = MTLLoadActionLoad;
            rp2.colorAttachments[0].storeAction = MTLStoreActionStore;
            enc = [cb renderCommandEncoderWithDescriptor:rp2];
            src = up;
        }
        memcpy(g_shot_crop, crop, sizeof crop);  // (shots of the game image: the presented crop, of the content part)
        if (!up) { crop[0] *= fx; crop[1] *= fy; crop[2] *= fx; crop[3] *= fy; }  // (sampled directly: the content part)
        float flip = renderer_origin_lower_left() ? 1.0f : 0.0f;
        [enc setViewport:(MTLViewport){vx, vy, vw, vh, 0, 1}];
        [enc setRenderPipelineState:present_pipe];
        float pv[8] = {flip, 0, 0, 0, crop[0], crop[1], crop[2], crop[3]};
        [enc setVertexBytes:pv length:sizeof pv atIndex:0];
        float pf[8];
        screen_filter_params(pf);
        present_area_params(pf, crop[2] * src.width, crop[3] * src.height, vw, vh);
        photo_mode_color(pf + 4);
        [enc setFragmentBytes:pf length:sizeof pf atIndex:0];
        [enc setFragmentTexture:src atIndex:0];
        [enc setFragmentSamplerState:present_sampler atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        cmp_scene = src;
        memcpy(cmp_scene_uv, crop, sizeof cmp_scene_uv);
    } else {
        cmp_scene = nil;
    }
    [enc endEncoding];
}

// Without frame interpolation: the window's next image, the game image and the overlay. False: no window image.
static bool present_direct(NvnTexture *t, uint64_t frame) {
    TexBackend *b = t ? t->backend : NULL;
    @autoreleasepool {
        // Photos read the drawable back; ordinary play keeps Metal's framebuffer-only optimisation.
        static int window_shot = -1;
        if (window_shot < 0) window_shot = getenv("LARECOMP_WINDOW_SHOT") != NULL;
        BOOL framebuffer_only = !photo_mode_active() && !window_shot;
        if (layer.framebufferOnly != framebuffer_only) layer.framebufferOnly = framebuffer_only;
        uint64_t nd0 = SDL_GetTicksNS();
        rq_watch("nextDrawable", frame);
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        rq_watch(NULL, 0);
        uint64_t nd = SDL_GetTicksNS() - nd0;
        extern __thread uint64_t g_blocked_ns;  // (kernel.c: waiting, not work - for the frame pacer, as Vulkan's acquire)
        g_blocked_ns += nd;
        if (nd > 30000000) {
            static int warned, warned_long;  // (a block of half a second or more - the layer's timeout - has its own cap)
            if (warned++ < 20 || (nd >= 500000000 && warned_long++ < 20)) LOG("[metal] nextDrawable blocked %llums%s (frame %llu, %d presents still on the GPU)\n",
                                   (unsigned long long)(nd / 1000000), drawable ? "" : ", none (timed out)", (unsigned long long)frame,
                                   __atomic_load_n(&g_presents_inflight, __ATOMIC_RELAXED));
        }
        if (!drawable) return false;  // (timed out: this frame isn't shown; the window keeps the last one)
        __atomic_add_fetch(&g_presents_inflight, 1, __ATOMIC_RELAXED);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        compose(cb, t, drawable.texture, frame, true);
        menu_set_scene(cmp_scene, cmp_scene_uv);
        const char *photo_path = photo_mode_capture_path();  // (before the overlay: it hides itself for the photo)
        pthread_mutex_lock(&menu_mx);
        menu_render(dev, cb, drawable.texture);
        pthread_mutex_unlock(&menu_mx);
        static long win_shot = -1;  // LARECOMP_WINDOW_SHOT=<frame>: save the final window image (game + menu)
        if (win_shot < 0) win_shot = getenv("LARECOMP_WINDOW_SHOT") ? atol(getenv("LARECOMP_WINDOW_SHOT")) : 0;
        id<MTLTexture> shot_tex = nil;
        extern char g_window_shot_request[256];  // test hooks (runtime/hle/hookshot.c): save the next frame here
        if (photo_path || (win_shot && (long)frame + 1 == win_shot) || g_window_shot_request[0]) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:drawable.texture.pixelFormat
                                         width:drawable.texture.width height:drawable.texture.height mipmapped:NO];
            td.usage = MTLTextureUsageShaderRead;
            shot_tex = [dev newTextureWithDescriptor:td];
            id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
            [bl copyFromTexture:drawable.texture toTexture:shot_tex];
            [bl endEncoding];
        }
#if !TARGET_OS_SIMULATOR  // (the simulator SDK's MTLDrawable has no presented handler)
        if (!direct_repeat && !rq_present_is_repeat()) {
            static int lat = -1;
            if (lat < 0) lat = getenv("LARECOMP_LOG_LATENCY") != NULL;
            if (lat) [drawable addPresentedHandler:^(id<MTLDrawable> d) { interp_latency_shown(frame, d.presentedTime, false); }];
        }
#endif
        // The GPU clock and the game's 30 fps mode (macOS). The system runs the GPU at the lowest clock that meets the
        // presentation deadline it can infer. A plain present carries none, so once a 5120x1440 frame misses 60 and
        // the game takes its 30 fps mode (presents every 33 ms), the clock settles on its floor (338 MHz on an M3 Max,
        // powermetrics 2026-10-18), where the same frame takes 20 ms instead of 7: the game's counters keep reading a
        // slow frame and the 30 mode never ends, at 15 ms of GPU time per frame and 60% utilisation. Presenting with
        // an explicit time one 60 Hz frame ahead gives the system the deadline the game actually has, in both modes:
        // the clock follows it (mid-range at 60 fps, measured 0.4-0.6 ms on a 0.3-1.8 ms calibration pass), the frame
        // fits again and the game returns to 60. presentDrawable:afterMinimumDuration: and showing the image a second
        // time at 60 Hz in the 30 mode did not move the clock. LARECOMP_PRESENT_DEADLINE=0: a plain present (as before).
        // (Frame interpolation's presenter presents each image for its own vsync: a deadline every display frame.)
        static int deadline = -1;
        if (deadline < 0) {
            deadline = !getenv("LARECOMP_PRESENT_DEADLINE") || atoi(getenv("LARECOMP_PRESENT_DEADLINE"));
            LOG("[metal] presents %s\n", deadline ? "carry a one-frame deadline (GPU clock)" : "without a deadline");
        }
        // (debug) LARECOMP_ASYNC_SHOTS=<from>,<every>,<count>: the window image of those frames -> build/aframes/, copied
        // on the GPU inside this command buffer and encoded to PNG on a background thread once it has completed: no CPU
        // wait, so the frames show what overlapping CPU / GPU work really produced (a waited shot hides it)
        {
            static long af_from = -2, af_every, af_count;
            if (af_from == -2) {
                const char *e = getenv("LARECOMP_ASYNC_SHOTS");
                af_from = -1;
                if (e && sscanf(e, "%ld,%ld,%ld", &af_from, &af_every, &af_count) == 3) mkdir("build/aframes", 0755);
                else af_from = -1;
            }
            if (af_from >= 0 && (long)frame >= af_from && af_every > 0 && ((long)frame - af_from) % af_every == 0 && ((long)frame - af_from) / af_every < af_count) {
                MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:drawable.texture.pixelFormat
                                             width:drawable.texture.width height:drawable.texture.height mipmapped:NO];
                td.usage = MTLTextureUsageShaderRead;
                td.storageMode = MTLStorageModeShared;
                id<MTLTexture> at = [dev newTextureWithDescriptor:td];
                id<MTLBlitCommandEncoder> bl = [cb blitCommandEncoder];
                [bl copyFromTexture:drawable.texture toTexture:at];
                [bl endEncoding];
                uint64_t fno = frame;
                static dispatch_queue_t bg;
                if (!bg) bg = dispatch_queue_create("larecomp.aframes", DISPATCH_QUEUE_SERIAL);
                [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
                    (void)done;
                    dispatch_async(bg, ^{
                        NSUInteger w = at.width, h = at.height;
                        uint8_t *px = malloc(w * h * 4);
                        [at getBytes:px bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
                        bool bgra = at.pixelFormat == MTLPixelFormatBGRA8Unorm || at.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB;
                        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
                        CGContextRef ctx = CGBitmapContextCreate(px, w, h, 8, w * 4, cs,
                            bgra ? (kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst) : (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
                        CGImageRef img = CGBitmapContextCreateImage(ctx);
                        char path[256];
                        static int raw = -1;  // LARECOMP_ASYNC_RAW=1: RGBA8 rows as they are (frame_N_WxH.raw), no encoding - keeps up at 60 fps
                        if (raw < 0) raw = getenv("LARECOMP_ASYNC_RAW") != NULL;
                        if (raw) {
                            snprintf(path, sizeof path, "build/aframes/frame_%05llu_%lux%lu%s.raw", (unsigned long long)fno, (unsigned long)w, (unsigned long)h, bgra ? "_bgra" : "");
                            FILE *rf = fopen(path, "wb"); if (rf) { fwrite(px, 1, w * h * 4, rf); fclose(rf); }
                            CGImageRelease(img); CGContextRelease(ctx); CGColorSpaceRelease(cs); free(px);
                            return;
                        }
                        snprintf(path, sizeof path, "build/aframes/frame_%05llu.png", (unsigned long long)fno);
                        CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), false);
                        CGImageDestinationRef dest = CGImageDestinationCreateWithURL(url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
                        if (dest) { CGImageDestinationAddImage(dest, img, NULL); CGImageDestinationFinalize(dest); CFRelease(dest); }
                        CFRelease(url); CGImageRelease(img); CGContextRelease(ctx); CGColorSpaceRelease(cs);
                        free(px);
                    });
                }];
            }
        }
        if (!(b && b->tex)) {  // (nothing drawn into the cleared drawable: a black frame would show)
            static int n;
            if (n++ < 20) LOG("[metal] present of frame %llu without an image (texture %p backend %p)\n", (unsigned long long)frame, t, b);
        }
        [cb addCompletedHandler:^(id<MTLCommandBuffer> done) { (void)done; __atomic_sub_fetch(&g_presents_inflight, 1, __ATOMIC_RELAXED); }];
        if (deadline) [cb presentDrawable:drawable atTime:CACurrentMediaTime() + 1.0 / 60.0];
        else [cb presentDrawable:drawable];
        [cb commit];
        if (shot_tex) {
            [cb waitUntilCompleted];
            // LARECOMP_SHOT_PATH: where (parallel test runs each write their own; default build/window.png)
            g_save_upright = true;
            if (photo_path) {
                renderer_save_texture(shot_tex, photo_path);
                photo_mode_capture_done();
            } else if (g_window_shot_request[0]) {
                renderer_save_texture(shot_tex, g_window_shot_request);
                g_window_shot_request[0] = 0;
            } else {
                renderer_save_texture(shot_tex, getenv("LARECOMP_SHOT_PATH") ? getenv("LARECOMP_SHOT_PATH") : "build/window.png");
                if (getenv("LARECOMP_EXIT_AFTER_SHOT")) { fflush(stderr); _exit(0); }
            }
            g_save_upright = false;
        }
    }
    return true;
}

// After a game frame's image: periodic shots of the game image, the fps line.
static void present_tail(NvnTexture *t, uint64_t frame) {
    TexBackend *b = t ? t->backend : NULL;
    frames++;
    static long shot_every = -1;
    if (shot_every < 0) { const char *e = getenv("LARECOMP_SCREENSHOT_EVERY"); shot_every = e ? atol(e) : 0; }
    if (b && b->tex) {  // LARECOMP_SHOT_AT=<frame>,<frame>,... (ascending): the game image at those frames -> build/frames/frame_N.png
        static const char *next;
        static int init;
        if (!init) { init = 1; next = getenv("LARECOMP_SHOT_AT"); if (next) mkdir("build/frames", 0755); }
        while (next && *next) {
            long at = strtol(next, (char **)&next, 10);
            if ((long)frame < at) { while (next > getenv("LARECOMP_SHOT_AT") && next[-1] != ',') next--; break; }
            if ((long)frame == at) {
                char path[256];
                snprintf(path, sizeof path, "build/frames/frame_%05llu.png", (unsigned long long)frame);
                save_png(b->tex, path);
            }
            if (*next == ',') next++;
        }
    }
    static long shot_from = -1;  // LARECOMP_SCREENSHOT_FROM=<frame>: periodic shots start there (into build/frames/)
    if (shot_from < 0) { const char *e = getenv("LARECOMP_SCREENSHOT_FROM"); shot_from = e ? atol(e) : 0; }
    if (shot_every && b && b->tex && frame % shot_every == 0 && (long)frame >= shot_from) {
        char path[256];
        if (shot_from) mkdir("build/frames", 0755);
        snprintf(path, sizeof path, shot_from ? "build/frames/frame_%05llu.png" : "build/frame_%05llu.png", frame);
        save_png(b->tex, path);
        if (getenv("LARECOMP_EXIT_AFTER_SHOT")) { fflush(stderr); _exit(0); }
    }
    double now = SDL_GetTicks() / 1000.0;
    static double fps_iv = -1, prev_present, max_gap;  // LARECOMP_FPS_INTERVAL=<s>: fps line period (default 2)
    if (fps_iv < 0) fps_iv = getenv("LARECOMP_FPS_INTERVAL") ? atof(getenv("LARECOMP_FPS_INTERVAL")) : 2.0;
    if (prev_present > 0 && now - prev_present > max_gap) max_gap = now - prev_present;
    static double hitch_ms = -1;  // LARECOMP_LOG_HITCH_MS=<ms>: every present gap over that (tests: hitches per run)
    if (hitch_ms < 0) hitch_ms = getenv("LARECOMP_LOG_HITCH_MS") ? atof(getenv("LARECOMP_LOG_HITCH_MS")) : 0;
    if (hitch_ms > 0 && prev_present > 0 && (now - prev_present) * 1000 > hitch_ms)
        LOG("[hitch] t=%.2f frame %llu gap %.0f ms\n", now, (unsigned long long)frame, (now - prev_present) * 1000);
    prev_present = now;
    if (now - last_fps_time >= fps_iv) {
        extern const char *game_level_name(void);
        if (last_fps_time > 0) LOG("[metal] t=%.1f frame %llu %.1f fps max %.0fms level %s (%s)\n", now, (unsigned long long)frame,
                                   frames / (now - last_fps_time), max_gap * 1000.0, game_level_name(), renderer_stats());
        {   // (diagnostics) frame rate low for two periods in a row: what's allocated (at most once a minute)
            static int slow;
            static double last_dump = -100;
            double fps = last_fps_time > 0 ? frames / (now - last_fps_time) : 60;
            slow = fps < 40 ? slow + 1 : 0;
            if (slow >= 2 && now - last_dump > 60) { last_dump = now; dump_largest_textures("low frame rate"); }
            if (now - last_dump > 300 && now > 30) { last_dump = now; dump_largest_textures("periodic"); }
        }
        max_gap = 0;
        frames = 0;
        last_fps_time = now;
    }
}

// ---------------------------------------------------------------- frame interpolation (runtime/nvn/interp.c)
// The render thread makes the images - the game's own frame and its in-betweens, each the full present pass into an
// image of the window's size ("slot") with the time it's due on screen - and a presenter thread driven by the
// display (CADisplayLink) shows, at every vsync, the newest slot that's due, with the overlay (menu, FPS, tracker)
// drawn on top of each image. The game's frame pacing is untouched: its frames reach the render thread as before.
//   LARECOMP_INTERP_SEQ=<from>:<count>:<dir>  save every image shown for game frames from..from+count-1
//                                             (<dir>/<n>_f<frame>_<g|m|r>.png: game / in-between / repeated)
enum { SL_FREE, SL_RENDER, SL_READY };
enum { K_GAME, K_MID, K_REPEAT };
#define NSLOT 16
static id<MTLTexture> sl_tex[NSLOT];
static uint64_t sl_at[NSLOT], sl_frame[NSLOT];
static float sl_uv[NSLOT][4];  // (the game image's place in the slot's image, for the menu: not the bars beside it)
static int sl_state[NSLOT], sl_kind[NSLOT], sl_readers[NSLOT];
static int ip_shown = -1;  // the slot on screen (the presenter's latest)
// LARECOMP_INTERP_TRACE=1 (debug): a line for each image shown and anything out of the ordinary on its way to the
// screen ("[trace]")
static int ip_trace = -1;
static bool trace_on(void) { if (ip_trace < 0) ip_trace = getenv("LARECOMP_INTERP_TRACE") && atoi(getenv("LARECOMP_INTERP_TRACE")); return ip_trace; }
static pthread_mutex_t sl_mx = PTHREAD_MUTEX_INITIALIZER;
static _Atomic bool ip_on;           // the presenter shows slots
static _Atomic uint64_t ip_phase, ip_period, ip_last_cb;  // the display: a vsync's time, its period; the latest callback
static uint64_t ip_on_since, ip_prev_stamp;
static id<MTLCommandQueue> ip_queue;
static uint64_t ip_wake_ns = 6000000, ip_wake_tp;
static pthread_mutex_t ip_wake_mx = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t ip_wake_cv = PTHREAD_COND_INITIALIZER;
static double ip_lead_ms;
static _Atomic int64_t ip_late_ns;  // how long after the vsync it was made for an image reaches the screen (smoothed)  // (stats) how long before its vsync the presenter is asked for an image

// A slot for an image of w x h; force (the game's own frame): take the oldest one not on screen if none is free.
static int slot_claim(NSUInteger w, NSUInteger h, bool force) {
    int got = -1;
    for (int tries = 0; got < 0 && tries < (force ? 50 : 1); tries++) {
        if (tries) usleep(1000);
        pthread_mutex_lock(&sl_mx);
        for (int i = 0; i < NSLOT && got < 0; i++) if (sl_state[i] == SL_FREE) got = i;
        if (got < 0 && force) {
            for (int i = 0; i < NSLOT; i++)
                if (sl_state[i] == SL_READY && i != ip_shown && !sl_readers[i] && (got < 0 || sl_at[i] < sl_at[got])) got = i;
            if (got >= 0 && trace_on() && ip_shown >= 0 && sl_at[got] > sl_at[ip_shown])
                LOG("[trace] game frame takes slot %d: its image (frame %llu, kind %d) was never shown\n", got,
                    (unsigned long long)sl_frame[got], sl_kind[got]);
        }
        if (got >= 0) sl_state[got] = SL_RENDER;
        pthread_mutex_unlock(&sl_mx);
    }
    if (got < 0) return -1;
    if (!sl_tex[got] || sl_tex[got].width != w || sl_tex[got].height != h) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:layer.pixelFormat width:w height:h
                                                                                  mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModePrivate;
        sl_tex[got] = [dev newTextureWithDescriptor:td];
    }
    return got;
}

static void slot_commit(id<MTLCommandBuffer> cb, int i, uint64_t at, uint64_t frame, int kind) {
    sl_at[i] = at, sl_frame[i] = frame, sl_kind[i] = kind;
    double w = sl_tex[i].width, h = sl_tex[i].height;
    sl_uv[i][0] = (float)(pl_vx / w), sl_uv[i][1] = (float)(pl_vy / h), sl_uv[i][2] = (float)(pl_vw / w), sl_uv[i][3] = (float)(pl_vh / h);
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        if (done.error) LOG("[trace] image's command buffer error (slot %d, frame %llu): %s\n", i, (unsigned long long)frame,
                            done.error.localizedDescription.UTF8String);
        if (trace_on() && plat_now_ns() > at)
            LOG("[trace] slot %d (frame %llu, kind %d) ready %.2f ms after it was due\n", i, (unsigned long long)frame, kind,
                (plat_now_ns() - at) / 1e6);
        pthread_mutex_lock(&sl_mx);
        if (sl_state[i] == SL_RENDER) sl_state[i] = SL_READY;
        pthread_mutex_unlock(&sl_mx);
    }];
    [cb commit];
}

static void slots_drop(void) {  // (the presenter stops / restarts: nothing old shows again)
    pthread_mutex_lock(&sl_mx);
    for (int i = 0; i < NSLOT; i++) if (sl_state[i] == SL_READY && !sl_readers[i]) sl_state[i] = SL_FREE;
    ip_shown = -1;
    pthread_mutex_unlock(&sl_mx);
}

// ---- what reached the screen (presented handlers): images per second, their spacing
static pthread_mutex_t st_mx = PTHREAD_MUTEX_INITIALIZER;
// The FPS counter's number with frame interpolation on: different images on screen per second (game frames and
// in-betweens, not repeats), over half-second windows. The overlay itself is drawn on every vsync, so its own rate
// would be the display's.
static _Atomic double ip_fps_val;
static _Atomic uint64_t ip_fps_when;  // (plat_now_ns of the last window; 0: none)
double ui_interp_fps(void) {
    uint64_t w = atomic_load(&ip_fps_when);
    if (!atomic_load(&ip_on) || !w || plat_now_ns() - w > 1000000000ull) return -1;
    return atomic_load(&ip_fps_val);
}
static void ip_presented(double t, double target, int kind) {
    static double last, win0, sum, sum2, dmin = 1e9, dmax, late, period_ms, f_t0;
    static uint64_t nd, shown[3], dropped, even, f_n;
    pthread_mutex_lock(&st_mx);
    if (t > 0) {
        if (!f_t0 || t < f_t0) f_t0 = t, f_n = 0;
        if (kind != K_REPEAT) f_n++;
        if (t - f_t0 >= 0.5) {
            atomic_store(&ip_fps_val, f_n / (t - f_t0));
            atomic_store(&ip_fps_when, plat_now_ns());
            f_t0 = t, f_n = 0;
        }
    }
    if (t <= 0) dropped++;
    else {
        if (last > 0 && t > last) {
            double d = (t - last) * 1000;
            sum += d, sum2 += d * d, nd++;
            if (d < dmin) dmin = d;
            if (d > dmax) dmax = d;
            period_ms = atomic_load(&ip_period) / 1e6;
            if (period_ms > 0 && fabs(d - period_ms) < 1.0) even++;
        }
        last = t;
        shown[kind]++;
        late += (t - target) * 1000;
        if (!win0) win0 = t;
    }
    static double every = -1;
    if (every < 0) { const char *e = getenv("LARECOMP_INTERP_LOG"); every = e ? atof(e) : 2.0; }
    if (every > 0 && win0 && t - win0 >= every) {
        double dt = t - win0, n = (double)(shown[0] + shown[1] + shown[2]), mean = nd ? sum / nd : 0;
        LOG("[interp] screen: %.1f images/s (game %.1f, in-between %.1f, repeated %.1f), dropped %llu | spacing %.2f ms avg, "
            "sd %.2f, min %.2f, max %.2f; %.1f%% within 1 ms of the display's %.2f ms | on screen vs due %+.2f ms, asked %.1f ms ahead\n",
            n / dt, shown[0] / dt, shown[1] / dt, shown[2] / dt, (unsigned long long)dropped, mean,
            nd ? sqrt(fmax(0, sum2 / nd - mean * mean)) : 0, nd ? dmin : 0, dmax, nd ? 100.0 * even / nd : 0, period_ms,
            n ? late / n : 0, ip_lead_ms);
        win0 = t, sum = sum2 = dmax = late = 0, dmin = 1e9, nd = dropped = even = 0;
        memset(shown, 0, sizeof shown);
    }
    pthread_mutex_unlock(&st_mx);
}

// ---- shots of the window image (overlay included), written off the presenter thread
static dispatch_queue_t shot_q;
static void shot_write(id<MTLTexture> tex, const char *path, bool exit_after) {
    if (!shot_q) shot_q = dispatch_queue_create("interp.shots", DISPATCH_QUEUE_SERIAL);
    char *p = strdup(path);
    dispatch_async(shot_q, ^{
        NSUInteger w = tex.width, h = tex.height;
        uint8_t *px = malloc(w * h * 4);
        [tex getBytes:px bytesPerRow:w * 4 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
        for (NSUInteger i = 0; i < w * h; i++) { uint8_t c = px[i * 4]; px[i * 4] = px[i * 4 + 2]; px[i * 4 + 2] = c; px[i * 4 + 3] = 255; }
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGImageRef img = CGBitmapContextCreateImage(ctx);
        CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)p, strlen(p), false);
        CGImageDestinationRef dest = CGImageDestinationCreateWithURL(url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
        bool ok = false;
        if (dest) { CGImageDestinationAddImage(dest, img, NULL); ok = CGImageDestinationFinalize(dest); CFRelease(dest); }
        CFRelease(url); CGImageRelease(img); CGContextRelease(ctx); CGColorSpaceRelease(cs);
        free(px);
        LOG(ok ? "[interp] saved %s\n" : "[interp] couldn't save %s\n", p);
        free(p);
        if (exit_after) { fflush(stderr); _exit(0); }
    });
}

// ---- the presenter (a display link's thread, CADisplayLink: CAMetalDisplayLink forbids the plain present's
// nextDrawable on the same window): one image per vsync, shown on the vsync it was made for
static void ip_tick(uint64_t tp) {
    uint64_t cb_now = plat_now_ns(), period = atomic_load(&ip_period);
    ip_lead_ms += ((tp > cb_now ? (tp - cb_now) / 1e6 : 0) - ip_lead_ms) * 0.02;
    if (!atomic_load(&ip_on) || ui_in_background()) return;  // (a tick queued before the app left: no drawable now)
    double P = period ? (double)period : 16666667.0;
    // The window's presents can queue up behind each other (seen: images on screen 1 to 4 vsyncs after the one they
    // were made for, steady for a whole run): each vsync of that queue is latency. One vsync without a present lets
    // it shrink by one - a single repeated image - until images reach the screen one vsync after theirs.
    static int drain_wait, drain_on = -1;  // LARECOMP_INTERP_DRAIN=0: no skipped vsyncs (tests)
    if (drain_on < 0) drain_on = !getenv("LARECOMP_INTERP_DRAIN") || atoi(getenv("LARECOMP_INTERP_DRAIN"));
    if (drain_wait > 0) drain_wait--;
    else if (drain_on && atomic_load(&ip_late_ns) > 1.8 * P) {  // (a whole extra vsync, not single late images)
        drain_wait = 60;
        static int nlog;
        if (nlog++ < 10 || trace_on()) LOG("[interp] window presents %.1f ms behind: one vsync skipped\n", atomic_load(&ip_late_ns) / 1e6);
        atomic_store(&ip_late_ns, (int64_t)P);
        return;
    }
    pthread_mutex_lock(&sl_mx);
    int best = -1;
    // the newest game frame's latest image that's due (a newer frame's images win over an older one's: a frame that
    // came early replaces the previous one's extrapolated images)
#define NEWER(i, j) (sl_frame[i] != sl_frame[j] ? sl_frame[i] > sl_frame[j] : sl_at[i] > sl_at[j])
    for (int i = 0; i < NSLOT; i++)
        if (sl_state[i] == SL_READY && sl_at[i] <= tp + P * 0.25 && (best < 0 || NEWER(i, best))) best = i;
    if (best < 0 && ip_shown >= 0 && sl_state[ip_shown] == SL_READY) best = ip_shown;
    if (best < 0) { pthread_mutex_unlock(&sl_mx); return; }  // (nothing made yet: the window keeps what it shows)
    for (int i = 0; i < NSLOT; i++)  // (older than what's shown now: done with)
        if (i != best && sl_state[i] == SL_READY && !sl_readers[i] && NEWER(best, i)) sl_state[i] = SL_FREE;
#undef NEWER
    int kind = best == ip_shown ? K_REPEAT : sl_kind[best];
    static uint64_t tr_frame, tr_at;  // (the last new image shown)
    if (trace_on() && kind != K_REPEAT) {
        if (sl_frame[best] < tr_frame || (sl_frame[best] == tr_frame && sl_at[best] < tr_at))
            LOG("[trace] OUT OF ORDER: slot %d frame %llu due %.2f after frame %llu due %.2f\n", best,
                (unsigned long long)sl_frame[best], sl_at[best] / 1e6, (unsigned long long)tr_frame, tr_at / 1e6);
        tr_frame = sl_frame[best], tr_at = sl_at[best];
    }
    uint64_t tr_due = sl_at[best];
    ip_shown = best;
    sl_readers[best]++;
    id<MTLTexture> src = sl_tex[best];
    uint64_t frame = sl_frame[best];
    float scene_uv[4];
    memcpy(scene_uv, sl_uv[best], sizeof scene_uv);
    pthread_mutex_unlock(&sl_mx);

    // the window's next image (up to 3 in flight: waits for one to come off screen at most)
    uint64_t tr_t0 = plat_now_ns();
    id<CAMetalDrawable> drawable = [layer nextDrawable];
    if (trace_on() && plat_now_ns() - tr_t0 > (uint64_t)(P / 2))
        LOG("[trace] nextDrawable waited %.2f ms\n", (plat_now_ns() - tr_t0) / 1e6);
    if (!drawable) {
        pthread_mutex_lock(&sl_mx);
        sl_readers[best]--;
        pthread_mutex_unlock(&sl_mx);
        return;
    }
    id<MTLTexture> target = drawable.texture;
    // shots: LARECOMP_WINDOW_SHOT=<frame> (the game frame's own image), hookshot.c's request, LARECOMP_INTERP_SEQ
    static long win_shot = -1, seq_from, seq_n, seq_i;
    static char seq_dir[200];
    if (win_shot < 0) {
        win_shot = getenv("LARECOMP_WINDOW_SHOT") ? atol(getenv("LARECOMP_WINDOW_SHOT")) : 0;
        const char *e = getenv("LARECOMP_INTERP_SEQ");
        if (e) sscanf(e, "%ld:%ld:%199s", &seq_from, &seq_n, seq_dir);
    }
    extern char g_window_shot_request[256];
    char path[300] = "";
    bool exit_after = false;
    if (win_shot && kind == K_GAME && (long)frame + 1 == win_shot) {
        snprintf(path, sizeof path, "%s", getenv("LARECOMP_SHOT_PATH") ? getenv("LARECOMP_SHOT_PATH") : "build/window.png");
        exit_after = getenv("LARECOMP_EXIT_AFTER_SHOT") != NULL;
    } else if (g_window_shot_request[0]) {
        snprintf(path, sizeof path, "%s", g_window_shot_request);
        g_window_shot_request[0] = 0;
    } else if (seq_n && (long)frame >= seq_from && (long)frame < seq_from + seq_n) {
        snprintf(path, sizeof path, "%s/%04ld_f%llu_%c.png", seq_dir, seq_i++, (unsigned long long)frame, "gmr"[kind]);
    }
    id<MTLCommandBuffer> cb = [ip_queue commandBuffer];
    id<MTLTexture> shot = nil;
    if (path[0]) {  // (drawn into an image of our own first: the window's can't be read back)
        static int seq_div = -1;  // LARECOMP_INTERP_SEQ_DIV=<k>: sequence images at 1/k of the window's size (a 5K window's PNGs)
        if (seq_div < 0) { const char *e = getenv("LARECOMP_INTERP_SEQ_DIV"); seq_div = e && atoi(e) > 1 ? atoi(e) : 1; }
        NSUInteger dv = seq_n && !win_shot ? (NSUInteger)seq_div : 1;
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:target.pixelFormat
                                     width:target.width / dv height:target.height / dv mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeShared;
        shot = [dev newTextureWithDescriptor:td];
        target = shot;
    }
    for (int pass = 0; pass < (shot ? 2 : 1); pass++) {
        id<MTLTexture> dst = pass ? drawable.texture : target, from = pass && shot.width == drawable.texture.width ? shot : src;
        MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
        rp.colorAttachments[0].texture = dst;
        rp.colorAttachments[0].loadAction = MTLLoadActionClear;
        rp.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        rp.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
        [enc setViewport:(MTLViewport){0, 0, dst.width, dst.height, 0, 1}];
        [enc setRenderPipelineState:present_pipe];
        float pv[8] = {0, 0, 0, 0, 0, 0, 1, 1};
        [enc setVertexBytes:pv length:sizeof pv atIndex:0];
        float pf[8] = {0, 0, 0, 0, 1, 1, 0, 0};  // (no screen filter or photo colour: compose drew the slot's image with them)
        [enc setFragmentBytes:pf length:sizeof pf atIndex:0];
        [enc setFragmentTexture:from atIndex:0];
        [enc setFragmentSamplerState:present_sampler atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        if (!pass) {
            // (the menu's copy of the game image: this slot's, the game's part of it - the whole image held the black
            // bars of a 16:9 game on a 32:9 display, and the open menu's glare guard took the scene for dark: a shade darker)
            menu_set_scene(from, scene_uv);
            pthread_mutex_lock(&menu_mx);
            menu_render(dev, cb, dst);
            pthread_mutex_unlock(&menu_mx);
        }
    }
    {   // LARECOMP_INTERP_RING=<seconds> (debug): the images shown recently, at 1/4 of the window's size
        // (LARECOMP_INTERP_RING_DIV), kept on the GPU; F10 saves them (interp_ring/<time>/<n>_f<frame>_<g|m|r>.png in the data folder) -
        // what was on screen when a glitch showed, without slowing the run down the way saving every image does
        static int ring_n = -1, ring_div, ring_i, ring_saving;
        static id<MTLTexture> ring_tex[1200];
        static uint64_t ring_frame[1200];
        static int ring_kind[1200];
        if (ring_n < 0) {
            const char *e = getenv("LARECOMP_INTERP_RING");
            ring_n = e ? (int)(atof(e) * 120) : 0;
            if (ring_n > 1200) ring_n = 1200;
            e = getenv("LARECOMP_INTERP_RING_DIV");
            ring_div = e && atoi(e) > 0 ? atoi(e) : 4;
        }
        extern volatile int g_interp_ring_request;
        static long ring_at = -1;  // LARECOMP_INTERP_RING_AT=<frame> (test): as if F10 was pressed then
        if (ring_at < 0) ring_at = getenv("LARECOMP_INTERP_RING_AT") ? atol(getenv("LARECOMP_INTERP_RING_AT")) : 0;
        if (ring_at && (long)frame >= ring_at) ring_at = 0, g_interp_ring_request = 1;
        if (ring_n > 0 && g_interp_ring_request && !atomic_load((_Atomic int *)&ring_saving)) {
            g_interp_ring_request = 0;
            atomic_store((_Atomic int *)&ring_saving, 1);
            char dir_buf[128];
            mkdir("interp_ring", 0755);  // (in the data folder: the game's working folder)
            snprintf(dir_buf, sizeof dir_buf, "interp_ring/%ld", (long)time(NULL));
            if (mkdir(dir_buf, 0755) != 0) LOG("[interp] can't make %s: %s\n", dir_buf, strerror(errno));
            const char *dir = strdup(dir_buf);
            LOG("[interp] saving the last %d images to %s\n", ring_n, dir);
            int start = ring_i;
            [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
                (void)done;
                for (int k = 0, n = 0; k < ring_n; k++) {
                    int j = (start + k) % ring_n;
                    if (!ring_tex[j]) continue;
                    char p[200];
                    snprintf(p, sizeof p, "%s/%04d_f%llu_%c.png", dir, n++, (unsigned long long)ring_frame[j], "gmr"[ring_kind[j]]);
                    shot_write(ring_tex[j], p, false);
                }
                if (!shot_q) shot_q = dispatch_queue_create("interp.shots", DISPATCH_QUEUE_SERIAL);
                dispatch_async(shot_q, ^{ atomic_store((_Atomic int *)&ring_saving, 0); LOG("[interp] ring saved\n"); free((void *)dir); });
            }];
        }
        if (ring_n > 0 && !atomic_load((_Atomic int *)&ring_saving)) {
            NSUInteger rw = drawable.texture.width / ring_div, rh = drawable.texture.height / ring_div;
            if (!ring_tex[ring_i] || ring_tex[ring_i].width != rw || ring_tex[ring_i].height != rh) {
                MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:drawable.texture.pixelFormat
                                             width:rw height:rh mipmapped:NO];
                td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
                td.storageMode = MTLStorageModeShared;
                ring_tex[ring_i] = [dev newTextureWithDescriptor:td];
            }
            MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
            rp.colorAttachments[0].texture = ring_tex[ring_i];
            rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
            rp.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
            [enc setViewport:(MTLViewport){0, 0, rw, rh, 0, 1}];
            [enc setRenderPipelineState:present_pipe];
            float pv[8] = {0, 0, 0, 0, 0, 0, 1, 1};
            [enc setVertexBytes:pv length:sizeof pv atIndex:0];
            float pf[8] = {0, 0, 0, 0, 1, 1, 0, 0};
            [enc setFragmentBytes:pf length:sizeof pf atIndex:0];
            [enc setFragmentTexture:src atIndex:0];
            [enc setFragmentSamplerState:present_sampler atIndex:0];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            [enc endEncoding];
            ring_frame[ring_i] = frame, ring_kind[ring_i] = kind;
            ring_i = (ring_i + 1) % ring_n;
        }
    }
    int b = best;
    [cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
        pthread_mutex_lock(&sl_mx);
        sl_readers[b]--;
        pthread_mutex_unlock(&sl_mx);
        if (done.GPUEndTime > done.GPUStartTime) interp_present_gpu((done.GPUEndTime - done.GPUStartTime) * 1e3);  // (the budget)
    }];
    if (shot) {
        id<MTLTexture> s = shot;
        char *p = strdup(path);
        [cb addCompletedHandler:^(id<MTLCommandBuffer> done) { (void)done; shot_write(s, p, exit_after); free(p); }];
    }
    double target_s = tp / 1e9;
#if !TARGET_OS_SIMULATOR
    [drawable addPresentedHandler:^(id<MTLDrawable> d) {
        ip_presented(d.presentedTime, target_s, kind);
        if (trace_on()) {
            static double last;
            double t = d.presentedTime, gap = last > 0 && t > 0 ? (t - last) * 1e3 : 0;
            bool odd = t <= 0 || (last > 0 && t < last) || (gap > 0 && (gap < P / 2e6 || gap > P * 1.5 / 1e6));
            LOG("[trace] %s %c frame %llu slot %d due %.2f vsync %.2f shown %.3f gap %.2f%s\n", odd ? "!!" : "  ", "gmr"[kind],
                (unsigned long long)frame, b, tr_due / 1e6, target_s * 1e3, t * 1e3, gap,
                t <= 0 ? " NOT SHOWN" : last > 0 && t < last ? " BEFORE THE PREVIOUS" : "");
            if (t > 0) last = t;
        }
        if (d.presentedTime > 0) {
            int64_t late = (int64_t)((d.presentedTime - target_s) * 1e9), e = atomic_load(&ip_late_ns);
            atomic_store(&ip_late_ns, e + (late - e) / 8);
        }
        if (kind == K_GAME) interp_latency_shown(frame, d.presentedTime, true);
    }];
#endif
    // (at the vsync it was made for: presented as soon as drawn instead, half the images doubled up and the other half
    // were never seen)
    [cb presentDrawable:drawable atTime:target_s];
    [cb commit];
}


// The display link: the window's CADisplayLink (it follows the display the window is on; the screen's on iOS), on a run
// loop thread of its own. It calls after each vsync with the next one's time.
#if !TARGET_OS_IPHONE
static NSWindow *ip_window(void) {
    return (__bridge NSWindow *)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
}
#endif
@interface InterpLink : NSObject
- (void)tick:(CADisplayLink *)link;
@end
@implementation InterpLink
- (void)tick:(CADisplayLink *)link {
    if (ui_in_background()) return;  // (iOS: no drawable in the background)
    double per = link.targetTimestamp - link.timestamp;
    if (per <= 0) per = link.duration;
    if (per <= 0) per = 1.0 / 60;
    // The image goes to the vsync after targetTimestamp (the next one, a period away). A present for the next one
    // doesn't make it: the compositor takes a present for a vsync about 1.4 periods ahead (CVDisplayLink called that
    // early), later ones are dropped for the one after - every image made for targetTimestamp went unshown
    // (presentedTime 0), and with the presenter's wait the margin would be 2 ms. (CACurrentMediaTime's clock: plat_now_ns's)
    uint64_t tp = (uint64_t)((link.targetTimestamp + per) * 1e9);
    {   // the display's period changed (the window was moved to another display): logged
        static uint64_t last_per;
        uint64_t p = (uint64_t)(per * 1e9);
        if (last_per && (p > last_per + 200000 || p + 200000 < last_per)) {
#if TARGET_OS_IPHONE
            LOG("[interp] display period %.2f -> %.2f ms\n", last_per / 1e6, per * 1e3);
#else
            double was = last_per / 1e6, ms = per * 1e3;
            dispatch_async(dispatch_get_main_queue(), ^{  // (AppKit)
                NSScreen *s = ip_window().screen;
                LOG("[interp] display period %.2f -> %.2f ms (display %u, %ld Hz)\n", was, ms,
                    [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue], (long)s.maximumFramesPerSecond);
            });
#endif
        }
        last_per = p;
    }
    atomic_store(&ip_period, (uint64_t)(per * 1e9));
    atomic_store(&ip_phase, tp);
    atomic_store(&ip_last_cb, plat_now_ns());
    if (!ip_wake_ns) { @autoreleasepool { ip_tick(tp); } return; }
    pthread_mutex_lock(&ip_wake_mx);  // (the presenter's own thread does it, ip_wake_ns before the vsync)
    ip_wake_tp = tp;
    pthread_cond_signal(&ip_wake_cv);
    pthread_mutex_unlock(&ip_wake_mx);
}
@end

static CADisplayLink *ip_link;
static InterpLink *ip_link_target;
static CFRunLoopRef ip_link_loop;
static _Atomic int ip_link_state;  // 0 not started, 2 starting, 1 running, -1 couldn't be made
static _Atomic bool ip_link_paused;
static void *ip_link_thread(void *arg) {
    (void)arg;
    pthread_setname_np("interp display link");
    plat_thread_realtime(8333333);  // (its calls aren't coalesced when the app isn't frontmost)
    @autoreleasepool {
        ip_link_target = [InterpLink new];
#if TARGET_OS_IPHONE
        ip_link = [CADisplayLink displayLinkWithTarget:ip_link_target selector:@selector(tick:)];
        long hz = UIScreen.mainScreen.maximumFramesPerSecond;
        ip_link.preferredFrameRateRange = CAFrameRateRangeMake(60, hz, hz);  // (ProMotion: 60 unless asked for more)
        if (ip_link) LOG("[interp] frame interpolation presenter: display 0, %ld Hz\n", hz);
#else
        // (AppKit: the window is the main thread's. This thread waits for it, the render thread doesn't.)
        dispatch_sync(dispatch_get_main_queue(), ^{
            NSWindow *w = ip_window();
            ip_link = [w displayLinkWithTarget:ip_link_target selector:@selector(tick:)];
            if (ip_link) LOG("[interp] frame interpolation presenter: display %u, %ld Hz\n",
                             [w.screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue], (long)w.screen.maximumFramesPerSecond);
        });
#endif
        if (!ip_link) { LOG("[interp] no display link for the window\n"); atomic_store(&ip_link_state, -1); return NULL; }
        [ip_link addToRunLoop:NSRunLoop.currentRunLoop forMode:NSRunLoopCommonModes];
        ip_link_loop = CFRunLoopGetCurrent();
        atomic_store(&ip_link_state, 1);
        ip_link.paused = atomic_load(&ip_link_paused);  // (stopped while it was starting)
    }
    for (;;) CFRunLoopRun();
    return NULL;
}
static void ip_link_pause(bool paused) {  // (the link's own thread sets it)
    atomic_store(&ip_link_paused, paused);
    if (atomic_load(&ip_link_state) != 1) return;  // (still starting: it reads ip_link_paused)
    CADisplayLink *l = ip_link;
    CFRunLoopPerformBlock(ip_link_loop, kCFRunLoopCommonModes, ^{ l.paused = paused; });
    CFRunLoopWakeUp(ip_link_loop);
}

// The display link calls after a vsync with the next one's time; the presenter waits until ip_wake_ns before it and
// takes the newest image then: images can be made that much later (less latency). LARECOMP_INTERP_WAKE_MS (default 6:
// 4 missed vsyncs now and then; 0: at once).
static void *ip_presenter(void *arg) {
    (void)arg;
    pthread_setname_np("interp presenter");
    plat_thread_realtime(8333333);
    uint64_t done = 0;
    for (;;) {
        pthread_mutex_lock(&ip_wake_mx);
        while (ip_wake_tp == done) pthread_cond_wait(&ip_wake_cv, &ip_wake_mx);
        uint64_t tp = ip_wake_tp;
        pthread_mutex_unlock(&ip_wake_mx);
        done = tp;
        if (tp > ip_wake_ns) plat_sleep_until_ns(tp - ip_wake_ns);
        @autoreleasepool { ip_tick(tp); }
    }
    return NULL;
}

static bool ip_link_start(void) {
    if (atomic_load(&ip_link_state) == 0) {
        if (getenv("LARECOMP_INTERP_WAKE_MS")) ip_wake_ns = (uint64_t)(atof(getenv("LARECOMP_INTERP_WAKE_MS")) * 1e6);
        if (ip_wake_ns) { pthread_t th; pthread_create(&th, NULL, ip_presenter, NULL); }
        ip_queue = [dev newCommandQueue];
        atomic_store(&ip_link_state, 2);
        pthread_t th;
        pthread_create(&th, NULL, ip_link_thread, NULL);
    } else if (atomic_load(&ip_link_state) > 0) {
        ip_link_pause(false);
    }
    return atomic_load(&ip_link_state) > 0;  // (ip_start waits for the link's first call)
}
static void ip_link_stop(void) { if (atomic_load(&ip_link_state) > 0) ip_link_pause(true); }

// The presenter runs and shows slots: true once its display link calls.
static bool ip_start(void) {
    uint64_t now = plat_now_ns();
    if (!atomic_load(&ip_on)) {
        if (!ip_link_start()) {
            static bool said;
            if (!said) { said = true; LOG("[interp] no display link: frames shown without interpolation\n"); }
            return false;
        }
        slots_drop();
        ip_prev_stamp = 0;
        ip_on_since = now;
        atomic_store(&ip_on, true);
        LOG("[interp] frame interpolation on\n");
    }
    uint64_t last = atomic_load(&ip_last_cb);
    return last && last > ip_on_since && now - last < 250000000ull;
}

static void ip_stop(void) {
    if (!atomic_load(&ip_on)) return;
    atomic_store(&ip_on, false);
    ip_link_stop();
    slots_drop();
    LOG("[interp] frame interpolation off\n");
}

// LARECOMP_INTERP_TAPE_CHECK=<frame> (tests): the first in-between from that frame on is made from the tape and by
// translating the lists again, both composed into images of their own and compared (logged; build/tape_{a,b}.png).
static void tape_check(NvnTexture *t, uint64_t frame, NSUInteger w, NSUInteger h) {
    extern bool renderer_interp_tape_replay(void);
    extern void renderer_interp_replay(void);
    id<MTLTexture> img[2];
    for (int k = 0; k < 2; k++) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:layer.pixelFormat width:w height:h mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeShared;
        img[k] = [dev newTextureWithDescriptor:td];
        bool ok = k == 0 ? renderer_interp_tape_replay() : (renderer_interp_replay(), true);
        if (!ok) { LOG("[interp] tape check: no tape at frame %llu\n", (unsigned long long)frame); return; }
        id<MTLCommandBuffer> c = [queue commandBuffer];
        compose(c, t, img[k], frame, false);
        [c commit];
        [c waitUntilCompleted];
    }
    NSUInteger bpp = layer.pixelFormat == MTLPixelFormatRGBA16Float ? 8 : 4, row = w * bpp;
    uint8_t *a = malloc(row * h), *b = malloc(row * h);
    [img[0] getBytes:a bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    [img[1] getBytes:b bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    uint64_t px = 0, maxd = 0;
    for (NSUInteger i = 0; i < w * h; i++) {
        bool d = false;
        for (NSUInteger c = 0; c < bpp; c++) {
            int dd = abs((int)a[i * bpp + c] - (int)b[i * bpp + c]);
            if (dd) { d = true; if ((uint64_t)dd > maxd) maxd = (uint64_t)dd; }
        }
        px += d;
    }
    LOG("[interp] tape check at frame %llu: %llu of %lu pixels differ (%.3f%%), largest byte difference %llu\n",
        (unsigned long long)frame, (unsigned long long)px, (unsigned long)(w * h), 100.0 * px / (w * h), (unsigned long long)maxd);
    free(a); free(b);
    save_png(img[0], "build/tape_a.png");
    save_png(img[1], "build/tape_b.png");
}

// The present with frame interpolation (render thread). False: not possible now (the plain present shows the frame).
static bool ip_present(NvnTexture *t, uint64_t frame, bool repeat) {
    TexBackend *b = t ? t->backend : NULL;
    if (!b || !b->tex || !ip_start()) return false;
    if (repeat) { usleep(16000); return true; }  // (the game waits in a dialog: the presenter keeps the image + overlay)
    uint64_t now = plat_now_ns();
    {   // a level change is a cut
        extern const char *game_level_name(void);
        static char last[64];
        const char *lv = game_level_name();
        if (strncmp(lv, last, sizeof last - 1) != 0) { strlcpy(last, lv, sizeof last); interp_force_cut(); }
    }
    CGSize ds = layer.drawableSize;
    NSUInteger dw = ds.width >= 16 ? (NSUInteger)ds.width : 16, dh = ds.height >= 16 ? (NSUInteger)ds.height : 16;
    g_interp_present_frame = frame;
    bool blend = interp_frame_end(true);
    if (blend && !interp_replays_allowed(frame, total_frames, now)) blend = false;
    uint64_t s1 = interp_stamp_of(frame), s0 = ip_prev_stamp;
    ip_prev_stamp = s1;
    if (!s0) blend = false;
    InterpShot sh[10];
    uint64_t per = atomic_load(&ip_period);
    int n = interp_schedule(s0, s1, now, atomic_load(&ip_phase), per, ip_wake_ns ? ip_wake_ns + 1000000 : (uint64_t)((ip_lead_ms > 0 ? ip_lead_ms : 33.3) * 1e6) + 1000000, blend, sh, 10);
    float rsx, rsy, rax = g_al_x, ray = g_al_y;  // (the scale this frame was drawn at: compose sets the next one's)
    renderer_get_scale(&rsx, &rsy);
    int own = n - 1;  // (the game's own image: last when interpolating, first when extrapolating)
    for (int i = 0; i < n; i++) if (sh[i].t == 1.0f) own = i;
    int gi = slot_claim(dw, dh, true);
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    if (gi >= 0) {
        compose(cb, t, sl_tex[gi], frame, true);
        slot_commit(cb, gi, sh[own].at, frame, K_GAME);
    } else {
        static id<MTLTexture> spare;  // (no slot: the placement still has to be worked out)
        if (!spare || spare.width != dw || spare.height != dh) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:layer.pixelFormat width:dw
                                                                                        height:dh mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget;
            td.storageMode = MTLStorageModePrivate;
            spare = [dev newTextureWithDescriptor:td];
        }
        compose(cb, t, spare, frame, true);
        [cb commit];
    }
    present_tail(t, frame);
    int mids = 0;
    for (int i = 0; i < n; i++) mids += sh[i].t != 1.0f;
    // The GPU's time goes to the game's frames first: in-betweens only in what a game frame leaves of its interval
    // (interp.c interp_gpu_allowed). Too few fit: spread evenly over the interval.
    int allowed = interp_gpu_allowed(mids, s1 > s0 ? (s1 - s0) / 1e6 : 16.667);
    if (mids && interp_replay_lock()) {
        int mid_i = 0;
        float nsx, nsy, nax = g_al_x, nay = g_al_y;
        renderer_get_scale(&nsx, &nsy);
        renderer_set_scale(rsx, rsy);
        renderer_set_alloc_scale(rax, ray);
        for (int i = 0; i < n; i++) {
            if (sh[i].t == 1.0f) continue;
            int m = mid_i++;  // (the k-th of `allowed` evenly through the mids: 1 of 3 is the middle one)
            if (allowed < mids && (m * allowed + mids / 2) / mids == ((m + 1) * allowed + mids / 2) / mids) {
                interp_note_no_gpu();
                continue;
            }
            // The game's own frames come first: while a game thread waits for this thread (a fence, a full queue,
            // the next present), the rest of this frame's in-betweens are left out - made anyway, they held the game
            // back and it fell to 30 or 20 frames a second, with more in-betweens per frame to make at that rate
            static int give_way = -1;  // LARECOMP_INTERP_GIVE_WAY=0: made anyway (research)
            if (give_way < 0) { const char *e = getenv("LARECOMP_INTERP_GIVE_WAY"); give_way = !e || atoi(e); }
            if (give_way && rq_game_waiting()) { interp_note_given_way(); continue; }
            int si = slot_claim(dw, dh, false);
            if (si < 0) { interp_note_skipped(); continue; }
            interp_prepare(sh[i].t);
            static long check_at = -1;
            if (check_at < 0) { const char *e = getenv("LARECOMP_INTERP_TAPE_CHECK"); check_at = e ? atol(e) : 0; }
            if (check_at > 0 && (long)frame >= check_at) { check_at = 0; tape_check(t, frame, dw, dh); }
            extern bool renderer_interp_tape_replay(void);
            extern void renderer_interp_replay(void);
            if (!renderer_interp_tape_replay()) renderer_interp_replay();
            id<MTLCommandBuffer> c2 = [queue commandBuffer];
            compose(c2, t, sl_tex[si], frame, false);
            slot_commit(c2, si, sh[i].at, frame, K_MID);
        }
        renderer_set_scale(nsx, nsy);
        renderer_set_alloc_scale(nax, nay);
        interp_replay_unlock();
    }
    interp_frame_rotate();
    interp_log_stats();
    return true;
}

// The GPU side of a present (the render thread when it's on, rqueue.c): the present pass, the overlay, shots.
// frame: the number of this present (the game thread's frame when it was queued).
void backend_present_now(NvnTexture *t, uint64_t frame) {
    extern void renderer_tape_close(void);
    renderer_tape_close();  // (frame interpolation: the frame's tape is complete)
    if (rq_stopping()) return;  // quitting: no drawable after the window closed (#40, as Vulkan)
    wait_foreground();  // (iOS: the app in the background - the game pauses here)
    photo_mode_frame(frame);
    interp_latency_lag(frame, plat_now_ns());
    extern void renderer_submit(void);
    extern void renderer_texture_will_read(NvnTexture *t);
    renderer_texture_will_read(t);  // (a recorded clear of the image becomes its pass first)
    renderer_submit();  // same queue: the present pass runs after the frame's work
    TexBackend *b = t->backend;
    if (b) b->presented = true;
    static long menu_at = -1;  // test hook: open the menu at this frame (LARECOMP_MENU_AT)
    if (menu_at < 0) menu_at = getenv("LARECOMP_MENU_AT") ? atol(getenv("LARECOMP_MENU_AT")) : 0;
    if (menu_at && (long)frame + 1 == menu_at) { extern void menu_test_open(void); menu_test_open(); }
    bool repeat = rq_on() ? rq_present_is_repeat() : direct_repeat;
    // (photo mode: the held scene and its capture go through the direct present, without in-betweens)
    int want = photo_mode_active() ? INTERP_OFF : interp_wanted();
    if (want == INTERP_ON && ip_present(t, frame, repeat)) return;
    if (want != INTERP_ON) ip_stop();
    if (!repeat) {  // (measure, or on without a presenter: matched and logged only)
        interp_frame_end(want != INTERP_OFF);
        interp_frame_rotate();
        if (want != INTERP_OFF) interp_log_stats();
    }
    if (present_direct(t, frame)) {
        present_tail(t, frame);
        photo_mode_presented(frame + 1);
    }
}

// The game thread's side of a present: the frame counters and the per-frame hooks (input, pacing, test hooks).
static void present_hooks(void) {
    total_frames++;
    g_frame_counter++;
    pace_frame();  // (pace.c: the game's 30 fps mode when frames don't fit 60)
    extern void input_frame(uint64_t frame);
    input_frame(total_frames);
    static long slow_ms = -1;  // LARECOMP_SIM_SLOW_FRAME_MS=<ms>: sleep per presented frame (simulate a slow machine)
    if (slow_ms < 0) slow_ms = getenv("LARECOMP_SIM_SLOW_FRAME_MS") ? atol(getenv("LARECOMP_SIM_SLOW_FRAME_MS")) : 0;
    static long slow_until = -1;  // LARECOMP_SLOW_FRAME_UNTIL=<frame>: the stall ends there (frame pacing recovery tests)
    if (slow_until < 0) slow_until = getenv("LARECOMP_SLOW_FRAME_UNTIL") ? atol(getenv("LARECOMP_SLOW_FRAME_UNTIL")) : 0;
    if (slow_ms > 0 && total_frames > 2600 && (!slow_until || (long)total_frames < slow_until)) usleep((useconds_t)slow_ms * 1000);
    extern void fnprof_frame(uint64_t frame);
    fnprof_frame(total_frames);
    extern void warp_frame(uint64_t frame);
    warp_frame(total_frames);
    extern void reboot_test_frame(uint64_t frame);  // runtime/main.c (LARECOMP_REBOOT_AT)
    reboot_test_frame(total_frames);
    extern void save_editor_frame(uint64_t frame);
    save_editor_frame(total_frames);
    extern bool g_debug_frame;
    static long debug_at = -1;
    if (debug_at < 0) { const char *e = getenv("LARECOMP_DEBUG_FRAME"); debug_at = e ? atol(e) : 0; }
    level_change_check();
    extern volatile int g_debug_frame_request;
    if (g_debug_frame_request) { g_debug_frame_request = 0; debug_at = (long)total_frames + 1; }
    g_debug_frame = debug_at && total_frames == (uint64_t)debug_at;
    if (g_debug_frame) LOG("===== debug frame %llu =====\n", total_frames);
}

void backend_present(NvnTexture *t) {
    g_last_presented = t;
    uint64_t frame = total_frames, t0 = plat_now_ns();
    extern volatile uint64_t g_vsync_ns;  // (runtime/hle/vi.c: the emulated vsync this frame was made in - frame interpolation)
    interp_stamp(frame, g_vsync_ns ? g_vsync_ns : t0, t0);
    if (rq_on()) rq_present(t, frame, true);
    else backend_present_now(t, frame);
    uint64_t t1 = plat_now_ns();
    g_present_ns += t1 - t0;  // (LARECOMP_LOG_PACE, pace.c)
    present_hooks();
    g_hooks_ns += plat_now_ns() - t1;
}

// ================================================================== UI thread
// The window + Metal layer, created once: by the launcher (runtime/ui/launcher.mm, start screen before the game
// boots) or by ui_run; the game reuses the launcher's window.
void ui_window_init(void) {
    if (window) return;
    settings_load();
    // controllers in the background: only when the player turned on "Allow background inputs" (Controls tab) - on
    // macOS reading them in the background makes the system ask for Input Monitoring ("receive keystrokes from any
    // application"), so it isn't the default
    input_apply_background();
    if (!SDL_Init(SDL_INIT_VIDEO | SDL_INIT_GAMEPAD)) FATAL("SDL_Init: %s\n", SDL_GetError());
    input_load_user_mappings();
    int win_w = 1280, win_h = 720;
    if (getenv("LARECOMP_WINDOW")) sscanf(getenv("LARECOMP_WINDOW"), "%dx%d", &win_w, &win_h);
    else rt_window_size(&win_w, &win_h);
    // LARECOMP_HIDDEN=1: never shown (automated test runs render off screen without taking the user's focus)
    SDL_WindowFlags wflags = SDL_WINDOW_METAL | SDL_WINDOW_RESIZABLE | SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (PLAT_IOS) wflags |= SDL_WINDOW_BORDERLESS;  // (SDL hides the status bar only for a borderless / fullscreen window)
    if (getenv("LARECOMP_HIDDEN")) wflags |= SDL_WINDOW_HIDDEN;
    // (tests) LARECOMP_NO_ACTIVATE=1: a visible window that doesn't take the focus; LARECOMP_WINDOW_POS=<x>,<y>
    if (getenv("LARECOMP_NO_ACTIVATE")) SDL_SetHint(SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN, "0");
    window = SDL_CreateWindow("ReAwakening", win_w, win_h, wflags);
    if (!window) FATAL("SDL_CreateWindow: %s\n", SDL_GetError());
    if (getenv("LARECOMP_WINDOW_POS")) {
        int x = 0, y = 0;
        sscanf(getenv("LARECOMP_WINDOW_POS"), "%d,%d", &x, &y);
        SDL_SetWindowPosition(window, x, y);
    }
    background_watch_install();  // (iOS: the app in the background pauses the game)
    rt_window_icon(window);
    rt_window_remember(window);
    // the Fullscreen setting applies from the start screen on (not only once the game runs); test windows stay windows
    if (g_settings.fullscreen && !getenv("LARECOMP_WINDOW") && !getenv("LARECOMP_HIDDEN")) SDL_SetWindowFullscreen(window, true);
    SDL_MetalView view = SDL_Metal_CreateView(window);
    layer = (__bridge CAMetalLayer *)SDL_Metal_GetLayer(view);
    dev = MTLCreateSystemDefaultDevice();
    // The game's textures are mostly BC (metal_format): on iOS every Apple9 GPU (A17 Pro, M3) and newer has it, an
    // Apple7 / Apple8 one (A14-A16, M1, M2) only some (Metal Feature Set Tables), older ones none. Say so instead of
    // failing at the first texture. Not on macOS: every Mac it runs on has them. Not in the Simulator
    // either: its GPU has no BC on any Mac, and only the start screen runs there.
    if (TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR && !dev.supportsBCTextureCompression && !getenv("LARECOMP_NO_BC_CHECK")) {
        static const char msg[] = "This iPhone or iPad can't run ReAwakening: its graphics chip has no support for the "
                                  "game's texture formats (BC).";
        fprintf(stderr, "FATAL: %s (the GPU has no BC texture formats)\n", msg);
        SDL_ShowSimpleMessageBox(SDL_MESSAGEBOX_ERROR, "ReAwakening", msg, window);
        exit(1);
    }
    settings_resolve_defaults(false);  // (Apple GPUs keep MetalFX as the default upscaler)
    layer.device = dev;
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    // The display's vsync stays on: without it frames show as soon as they're done, which tears (seen on a 5120x1440
    // display), for ~2-3 fps near the limit at most (the game paces itself to vi.c's emulated 60 Hz vsync, and the two
    // clocks drift). LARECOMP_DISPLAY_SYNC=0: off (tests).
#if !TARGET_OS_IPHONE
    layer.displaySyncEnabled = !getenv("LARECOMP_DISPLAY_SYNC") || atoi(getenv("LARECOMP_DISPLAY_SYNC")) != 0;
#endif  // (iOS: always synced to the display)
    layer.framebufferOnly = getenv("LARECOMP_WINDOW_SHOT") ? NO : YES;  // (frame interpolation's shots: their own image)
}

// The Metal HUD setting (Video tab): Apple's performance overlay, shown and hidden at once through the layer. The
// system draws it into the drawable at present, so our own screenshots (their own textures) never show it. Its
// library is only there when the app started with MTL_HUD_ENABLED=1 (runtime/main.c metal_hud_relaunch); without it
// the layer's properties do nothing until a restart. MTL_HUD_ENABLED=1 set by hand: the HUD stays as Apple shows it
// until the setting changes. Called on the main thread by the start screen and the game's event loops.
void ui_metal_hud_apply(void) {
    static int applied = -1;
    static double applied_scale;
    bool on = g_settings.metal_hud;
    // Apple sizes the HUD as a share of the drawable's width (0.2), which on a 5120x1440 window is ~1000 px wide:
    // the share a 16:9 window of the same height would get instead (the key only takes a number, not a string)
    CGSize ds = layer ? layer.drawableSize : CGSizeZero;
    double scale = ds.width > ds.height * 16 / 9 ? 0.2 * (ds.height * 16 / 9) / ds.width : 0.2;
    if (!layer || (on == applied && (!on || fabs(scale - applied_scale) < 0.001))) return;
    bool first = applied < 0, toggled = on != applied;
    applied = on;
    applied_scale = scale;
    if (first && !on && !getenv("LARECOMP_METAL_HUD")) return;
    layer.developerHUDProperties = @{@"mode": on ? @"default" : @"disabled", @"logging": @"disabled",
                                     @"MTL_HUD_SCALE": @(scale)};
    if (toggled && (!first || on))
        LOG("[metal] HUD %s%s\n", on ? "on" : "off", on && !getenv("MTL_HUD_ENABLED") ? " (after a restart)" : "");
}

SDL_Window *ui_window(void) { return window; }
bool ui_window_focused(void) { return window && (SDL_GetWindowFlags(window) & SDL_WINDOW_INPUT_FOCUS); }  // (any thread, for a log)
void *ui_metal_layer(void) { return (__bridge void *)layer; }
void *ui_metal_device(void) { return (__bridge void *)dev; }

// Quitting, before exit() (the window closed): the render thread stops between items (no nextDrawable / present
// any more), then the GPU finishes what it was given - before exit()'s handlers and destructors run under it.
void backend_quit(void) {
    static atomic_flag once = ATOMIC_FLAG_INIT;
    if (atomic_flag_test_and_set(&once)) return;
    rq_stop();
    ip_stop();  // (frame interpolation's presenter: no drawable after the window closed either)
    if (!queue) return;
    @autoreleasepool {
        id<MTLCommandBuffer> cb = [queue commandBuffer];  // (one queue, in order: done when everything before it is)
        [cb commit];
        [cb waitUntilCompleted];
    }
}

#if TARGET_OS_IPHONE
// A Home Screen quick action while the game runs: its seed boots in place, as the Randomizer tab's Play (the seed
// being played: nothing); one deleted since: the start screen
static void quick_action_in_game(void) {
    char seed[128];
    if (!plat_touch_play_request(seed, sizeof seed)) return;
    if (!strcmp(seed, g_settings.rando_seed)) return;
    if (seed[0] && !rando_seed_there(seed)) {
        LOG("[metal] quick action: seed %s is gone\n", seed);
        rt_request_reboot(RT_REBOOT_TITLE);
        return;
    }
    LOG("[metal] quick action: playing %s\n", seed[0] ? seed : "vanilla");
    rando_select(seed);
    rt_request_reboot(RT_REBOOT_GAME);
}
#endif

// The device's thermal state (NSProcessInfo): logged at start and at every change, and handed to Dynamic resolution
// (output_scale_thermal: its step lines, and its heat rules at serious / critical). A phone that warms up throttles its
// GPU - the same scene costs more minutes in (an iPhone 15 Pro held 1.00 at 60 fps for 78 s, then never again) - and the
// log couldn't say so.
static volatile int g_thermal = -1;
static const char *thermal_name(int s) {
    return s == NSProcessInfoThermalStateNominal ? "nominal" : s == NSProcessInfoThermalStateFair ? "fair" :
           s == NSProcessInfoThermalStateSerious ? "serious" : s == NSProcessInfoThermalStateCritical ? "critical" : "unknown";
}
static void thermal_note(void) {
    g_thermal = (int)NSProcessInfo.processInfo.thermalState;
    LOG("[thermal] %s\n", thermal_name(g_thermal));
    output_scale_thermal(g_thermal);  // (Dynamic's heat rules: NSProcessInfoThermalStateNominal .. Critical are 0 .. 3)
}
static void thermal_watch(void) {
    thermal_note();
    [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) { (void)n; thermal_note(); }];
}

int ui_run(void) {
    // The emulated vsync/timer threads need precise sleeps; App Nap timer coalescing
    // otherwise stretches 16ms sleeps to ~100ms whenever the window isn't frontmost.
    static id activity;
    if (!activity) {
        activity = [[NSProcessInfo processInfo]
            beginActivityWithOptions:NSActivityUserInitiated | NSActivityLatencyCritical
                              reason:@"Game emulation"];
        thermal_watch();
    }
    ui_window_init();
    atomic_store(&ui_ready, true);
    for (;;) {
        if (rt_reboot_requested()) return rt_reboot_requested();  // (runtime/main.c tears the game down)
#if TARGET_OS_IPHONE
        quick_action_in_game();
#endif
        SDL_Event e;
        while (SDL_WaitEventTimeout(&e, 16)) {
            input_rumble_poll();
            if (e.type == SDL_EVENT_QUIT) { input_rumble_stop(); input_led_stop(); LOG("window closed\n"); backend_quit(); exit(0); }
            if (input_user_blocked(&e)) continue;  // scripted test runs: the real keyboard / mouse / pads do nothing
            input_cursor_event(&e);
            if (menu_handle_event(&e)) continue;
            input_handle_event(&e);
        }
        menu_apply_window_requests(window);
        ui_metal_hud_apply();
        input_rumble_poll();
        input_led_poll();
        input_pad_poll();
        int w, h;
        SDL_GetWindowSizeInPixels(window, &w, &h);
        layer.drawableSize = CGSizeMake(w, h);
    }
}
