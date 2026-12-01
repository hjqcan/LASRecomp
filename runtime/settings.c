#include "settings.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <math.h>
#include "platform.h"  // (PLAT_TOUCH, before the blocks below)
#if PLAT_TOUCH
#include <stdatomic.h>
#endif
#if defined(__APPLE__)
#include <CoreFoundation/CoreFoundation.h>
#elif defined(_WIN32)
#include <windows.h>
#endif

#include "hle.h"
#include "i18n_mark.h"
#include "input_bind.h"

#define SETTINGS_FILE settings_file()

// LARECOMP_SETTINGS=<path>: another settings file (test runs never touch the player's larecomp.ini)
static const char *settings_file(void) {
    const char *e = getenv("LARECOMP_SETTINGS");
    return e && *e ? e : "larecomp.ini";
}

const char *const g_enemy_colour_modes[N_ENEMY_COLOUR_MODES] = {LN("Off"), LN("Random per seed"), LN("Random every load")};
static const char *const k_enemy_colour_keys[N_ENEMY_COLOUR_MODES] = {"off", "seed", "load"};  // (larecomp.ini)
const char *const g_screen_filters[N_SCREEN_FILTERS] = {LN("Off"), LN("Game Boy"), LN("Game Boy Color"),
                                                        LN("Grayscale")};
static const char *const k_screen_filter_keys[N_SCREEN_FILTERS] = {"off", "gameboy", "gameboy_color", "grayscale"};  // (else: off)
const char *const g_audio_outs[N_AUDIO_OUTS] = {LN("Stereo"), LN("5.1")};
static const char *const k_audio_out_keys[N_AUDIO_OUTS] = {"stereo", "5.1"};  // (else: stereo)
const char *const g_weathers[N_WEATHERS] = {LN("Off"), LN("Rain"), LN("Snow"), LN("Storm"), LN("Blizzard"), LN("Random")};
static const char *const k_weather_keys[N_WEATHERS] = {"off", "rain", "snow", "storm", "blizzard", "random"};  // (else: off)
const char *const g_text_speeds[N_TEXT_SPEEDS] = {LN("Normal"), LN("Fast"), LN("Instant")};
static const char *const k_text_speed_keys[N_TEXT_SPEEDS] = {"normal", "fast", "instant"};  // (else: normal)

// the on-screen controls' ini names (touch_ctl_<name>; runtime/ui/mobile/touch_controls.mm's order)
const char *touch_control_name(int i) {
    static const char *const names[TOUCH_NCTL] = {"stick", "a", "b", "x", "y", "l", "r", "zl", "zr", "plus", "minus", "menu", "start", "edit"};
    return i >= 0 && i < TOUCH_NCTL ? names[i] : "";
}

Settings g_settings = {
    .aspect = ASPECT_UNLOCKED,
    .hud_pos = PLAT_TOUCH ? HUD_EDGES : HUD_CENTERED,  // (phones and tablets: as before the setting, clear of the thumbs)
    .dyn_min = 540,
    .fullscreen = false,
    .volume = 1.0f,
    .reverb = true,
    .movie_audio = true,
    .powerup_music = true,
    .menu_sounds = true,
    .rumble = true,
    .rumble_strength = 100,
    .controller_light = true,
    .show_fps = FPS_OFF,
    .fps_corner = FPS_TOP_LEFT,
    .touch_opacity = 0.6f,
    .touch_edit_button = true,
    .touch_hide_xy_hud = true,  // (the on-screen X / Y show the items)
    .touch_size = 1.0f,
    .inv_keys = true,
    .tracker = true,
    .tracker_filters = -1,
    .chaos_letters = CHAOS_LETTERS_MAP,
    .diff_damage = 1.0f,
    .walk_speed = 1.0f,
    .walk_speed_dungeons = false,
    .upscaler = UPSCALE_SHARP,  // (MetalFX on macOS, AMD FSR 1 on Windows)
    .upscaler_auto = true,
    .shadow_quality = SHADOW_DEFAULT,
    .res_auto = true,
    .livesplit_host = "localhost:16834",
#ifndef __APPLE__
    .bg_input = true,  // (as before the setting; on macOS it needs Input Monitoring permission, so Off there)
#endif
};

// The game's own text languages: its RomFS carries these per region (regionUS/USen|USes|USfr, regionEU/EUen|EUes|...,
// regionJP/JPja, regionKR/KRkr, regionTW/TWch, regionCN/CNch), and the game picks one from the system language it
// reads back (runtime/services/am.c), exactly as it does on the console. Codes as the Switch reports them, except for
// the Chinese ones: the game only recognizes zh-Hans / zh-Hant and falls back to Japanese when told zh-CN / zh-TW.
// Then the menus' own (N_GAME_LANGUAGES on): the game has no text in them, its text stays English.
const char *const g_language_codes[N_LANGUAGES] = {"auto", "ja", "en-US", "es", "fr", "de", "it", "nl", "ru", "ko",
                                                   "zh-Hans", "zh-Hant", "pt-BR"};
const char *const g_language_names[N_LANGUAGES] = {"Auto", "Japanese", "English", "Spanish", "French", "German",
                                                   "Italian", "Dutch", "Russian", "Korean", "Chinese (Simplified)",
                                                   "Chinese (Traditional)", "Portuguese (Brazil)"};
const char *const g_language_endonyms[N_LANGUAGES] = {"Auto", "日本語", "English", "Español", "Français", "Deutsch",
                                                      "Italiano", "Nederlands", "Русский", "한국어", "简体中文", "繁體中文",
                                                      "Português (Brasil)"};

// A locale name ("es_ES.UTF-8", "zh-Hans-CN", "ja-JP", "zh_TW") -> one of the game's codes, NULL for none of its
// languages.
static const char *match_locale(const char *e) {
    if (!e || !*e || !strcmp(e, "C") || !strcmp(e, "POSIX")) return NULL;
    if (!strncmp(e, "zh", 2) && (!e[2] || strchr("_-.@", e[2]))) {
        char locale[64];
        snprintf(locale, sizeof locale, "%s", e);
        locale[strcspn(locale, ".@")] = 0;
        for (char *p = locale; *p; ++p) *p = (char)tolower((unsigned char)*p);
        bool traditional = false;
        char *next;
        for (char *part = strtok_r(locale, "_-", &next); part; part = strtok_r(NULL, "_-", &next)) {
            // An explicit script takes precedence over the region, e.g. zh-Hans-HK.
            if (!strcmp(part, "hant")) return "zh-Hant";
            if (!strcmp(part, "hans")) return "zh-Hans";
            if (!strcmp(part, "tw") || !strcmp(part, "hk") || !strcmp(part, "mo")) traditional = true;
        }
        return traditional ? "zh-Hant" : "zh-Hans";
    }
    char l[8] = {0};
    size_t n = 0;
    for (const char *p = e; *p && !strchr(".@_-", *p) && n < sizeof l - 1; p++) l[n++] = (char)tolower((unsigned char)*p);
    static const struct { const char *loc, *code; } map[] = {{"ja", "ja"}, {"ko", "ko"}, {"ru", "ru"}, {"nl", "nl"},
                                                             {"de", "de"}, {"it", "it"}, {"fr", "fr"}, {"es", "es"},
                                                             {"en", "en-US"}, {"pt", "pt-BR"}};
    for (size_t i = 0; i < sizeof map / sizeof *map; i++)
        if (!strcmp(l, map[i].loc)) return map[i].code;
    return NULL;
}

// LANG_AUTO: the host's own language, en-US when it is none of the menus'. Linux: the locale variables
// (LANG=es_ES.UTF-8 -> es); macOS / Windows: the first of the user's preferred languages that the game has (apps get
// no locale variables there).
static const char *host_language(void) {
    static const char *lang;
    if (lang) return lang;
#if defined(__APPLE__)
    CFArrayRef prefs = CFLocaleCopyPreferredLanguages();
    for (CFIndex i = 0; prefs && i < CFArrayGetCount(prefs) && !lang; i++) {
        char buf[64];
        if (CFStringGetCString((CFStringRef)CFArrayGetValueAtIndex(prefs, i), buf, sizeof buf, kCFStringEncodingUTF8))
            lang = match_locale(buf);
    }
    if (prefs) CFRelease(prefs);
#elif defined(_WIN32)
    ULONG count = 0, len = 0;
    if (GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &count, NULL, &len) && len) {
        WCHAR *w = (WCHAR *)calloc(len, sizeof *w);
        if (w && GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &count, w, &len))
            for (WCHAR *p = w; *p && !lang; p += wcslen(p) + 1) {
                char buf[64];
                if (WideCharToMultiByte(CP_UTF8, 0, p, -1, buf, sizeof buf, NULL, NULL)) lang = match_locale(buf);
            }
        free(w);
    }
#else
    const char *e = getenv("LC_ALL");
    if (!e || !*e) e = getenv("LC_MESSAGES");
    if (!e || !*e) e = getenv("LANG");
    lang = match_locale(e);
#endif
    if (!lang) lang = "en-US";
    return lang;
}

const char *settings_menu_language(void) {
    int i = g_settings.language;
    return i > LANG_AUTO && i < N_LANGUAGES ? g_language_codes[i] : host_language();
}

const char *settings_language(void) {
    const char *c = settings_menu_language();
    for (int i = N_GAME_LANGUAGES; i < N_LANGUAGES; i++)
        if (!strcmp(c, g_language_codes[i])) return "en-US";  // (the menus' only)
    return c;
}

const char *settings_language_name(void) {
    const char *c = settings_menu_language();
    for (int i = 0; i < N_LANGUAGES; i++)
        if (!strcmp(c, g_language_codes[i])) return g_language_names[i];
    return "English";
}

int g_default_upscaler = UPSCALE_SHARP;
int g_default_res_mode = RES_MATCH;
bool g_gpu_integrated;

static const char *res_name(int m) {
    static char n[8];
    if (m >= 1 && m <= 8) { snprintf(n, sizeof n, "%dx", m); return n; }
    return m == RES_Q75 ? "75%" : m == RES_Q50 ? "50%" : m == RES_Q25 ? "25%" : "match";
}

void settings_resolve_defaults(bool integrated) {
    const char *e = getenv("LARECOMP_INTEGRATED");
    if (e && *e) integrated = atoi(e) != 0;
    g_gpu_integrated = integrated;
    g_default_upscaler = integrated ? UPSCALE_BILINEAR : UPSCALE_SHARP;
    g_default_res_mode = RES_MATCH;  // (Dynamic is not a default until it is reliable: user 2026-10-18)
    if (g_settings.upscaler_auto) g_settings.upscaler = g_default_upscaler;
    if (g_settings.res_auto) g_settings.res_mode = g_default_res_mode;
    LOG("[settings] %s GPU: upscaler %s (%s), resolution %s (%s)%s, anti-aliasing %s\n", integrated ? "integrated" : "discrete / other",
        g_settings.upscaler == UPSCALE_BILINEAR ? "bilinear" : g_settings.upscaler == UPSCALE_FSR1 ? "fsr1" : "metalfx",
        g_settings.upscaler_auto ? "default" : "chosen", res_name(g_settings.res_mode), g_settings.res_auto ? "default" : "chosen",
        g_settings.dyn_res ? ", dynamic" : "", g_settings.antialias == AA_SMAA ? "smaa" : "off");
}

// Keys whose value may be empty (the rest: a line without one is skipped)
static bool value_optional(const char *key) {
    return !strcmp(key, "rando_seed") || !strcmp(key, "rando_last") || !strcmp(key, "cosmetics_seed");
}

// One setting from a larecomp.ini line (or --set / LARECOMP_SET). false: not a key this version knows.
static bool settings_apply(const char *key, const char *val) {
    if (!strcmp(key, "rando_seed")) {
        strlcpy(g_settings.rando_seed, val, sizeof g_settings.rando_seed);
        return true;
    }
    if (!strcmp(key, "rando_last")) {
        strlcpy(g_settings.rando_last, val, sizeof g_settings.rando_last);
        return true;
    }
    if (!strcmp(key, "cosmetics_seed")) {
        strlcpy(g_settings.cosmetics_seed, val, sizeof g_settings.cosmetics_seed);
        return true;
    }
    if (!strcmp(key, "aspect")) g_settings.aspect = !strcmp(val, "original") ? ASPECT_ORIGINAL : ASPECT_UNLOCKED;
    else if (!strcmp(key, "fullscreen")) g_settings.fullscreen = atoi(val) != 0;
    else if (!strcmp(key, "volume")) g_settings.volume = (float)atof(val);
    else if (!strcmp(key, "audio_output")) {
        g_settings.audio_out = AUDIO_OUT_STEREO;
        for (int i = 0; i < N_AUDIO_OUTS; i++) if (!strcmp(val, k_audio_out_keys[i])) g_settings.audio_out = i;
    }
    else if (!strcmp(key, "reverb")) g_settings.reverb = atoi(val) != 0;
    else if (!strcmp(key, "movie_audio")) g_settings.movie_audio = atoi(val) != 0;
    else if (!strcmp(key, "powerup_music")) g_settings.powerup_music = atoi(val) != 0;
    else if (!strcmp(key, "menu_sounds")) g_settings.menu_sounds = atoi(val) != 0;
    else if (!strcmp(key, "show_fps")) {  // (older files: 0 / 1, and 1 was the top right)
        static const char *const corners[] = {"off", "top_left", "top_right", "bottom_left", "bottom_right"};
        g_settings.show_fps = atoi(val) ? FPS_TOP_RIGHT : FPS_OFF;
        for (int i = 0; i < N_FPS_CORNERS; i++)
            if (!strcmp(val, corners[i])) g_settings.show_fps = i;
    }
    else if (!strcmp(key, "fps_advanced")) g_settings.fps_advanced = atoi(val) != 0;
    else if (!strcmp(key, "fps_corner")) {
        static const char *const corners[] = {"off", "top_left", "top_right", "bottom_left", "bottom_right"};
        for (int i = 1; i < N_FPS_CORNERS; i++)
            if (!strcmp(val, corners[i])) g_settings.fps_corner = i;
    }
    else if (!strcmp(key, "frame_interp")) g_settings.frame_interp = atoi(val) != 0;
    else if (!strcmp(key, "metal_hud")) g_settings.metal_hud = atoi(val) != 0;
    else if (!strcmp(key, "resolution")) {  // (auto: never chosen, the GPU's default)
        int n = atoi(val);
        g_settings.res_auto = !strcmp(val, "auto");
        if (g_settings.res_auto) { g_settings.res_mode = g_default_res_mode; return true; }
        // ("dynamic": older files, when Dynamic was one of these - its toggle now, over Match display)
        if (!strcmp(val, "dynamic")) { g_settings.dyn_res = true, g_settings.res_mode = RES_MATCH; return true; }
        g_settings.res_mode = (!strcmp(val, "75%") || !strcmp(val, "67%")) ? RES_Q75 :
                              !strcmp(val, "50%") ? RES_Q50 : !strcmp(val, "25%") ? RES_Q25 :
                              (n >= 1 && n <= 4) ? n : n > 4 ? 4 : RES_MATCH;  // (5x-8x were removed)
    }
    else if (!strcmp(key, "upscaler")) {  // (metalfx / fsr1: this OS's; auto: never chosen, the GPU's default)
        g_settings.upscaler_auto = !strcmp(val, "auto");
        if (!g_settings.upscaler_auto) g_settings.upscaler = !strcmp(val, "bilinear") ? UPSCALE_BILINEAR : UPSCALE_SHARP;
        else g_settings.upscaler = g_default_upscaler;
    }
    else if (!strcmp(key, "antialias")) g_settings.antialias = !strcmp(val, "off") ? AA_OFF : AA_SMAA;  // ("fxaa": SMAA now)
    else if (!strcmp(key, "shadows"))  // ("high": test builds of #602 before 3x and 4x, the same as 2x)
        g_settings.shadow_quality = !strcmp(val, "2x") || !strcmp(val, "high") ? SHADOW_2X
                                  : !strcmp(val, "3x") ? SHADOW_3X : !strcmp(val, "4x") ? SHADOW_4X : !strcmp(val, "off") ? SHADOW_OFF
                                  : !strcmp(val, "0.5x") ? SHADOW_HALF : SHADOW_DEFAULT;
    else if (!strcmp(key, "dynamic_resolution")) g_settings.dyn_res = atoi(val) != 0;
    else if (!strcmp(key, "dynamic_min")) {
        int m = atoi(val);  // (anything else, the old 25 / 50 / 75%: 540)
        g_settings.dyn_min = m == 360 || m == 720 ? m : 540;
    }
    else if (!strcmp(key, "fps_target")) g_settings.fps_target = !strcmp(val, "30") ? FPS_TARGET_30 : !strcmp(val, "mixed") ? FPS_TARGET_MIXED : FPS_TARGET_60;
    else if (!strcmp(key, "ambient_occlusion")) g_settings.ao_quality = !strcmp(val, "high") ? AO_HIGH : !strcmp(val, "off") ? AO_OFF : AO_SWITCH;
    else if (!strcmp(key, "inv_keys")) g_settings.inv_keys = atoi(val) != 0;
    else if (!strcmp(key, "dpad_mode")) g_settings.dpad_mode = !strcmp(val, "items") ? DPAD_ITEMS : !strcmp(val, "move") ? DPAD_MOVE : DPAD_NOTHING;
    else if (!strcmp(key, "dpad_move")) g_settings.dpad_mode = atoi(val) ? DPAD_MOVE : DPAD_NOTHING;  // (older settings: a toggle)
    else if (!strcmp(key, "touch_controls")) g_settings.touch_mode = !strcmp(val, "always") ? 1 : !strcmp(val, "off") ? 2 : 0;
    else if (!strcmp(key, "touch_opacity")) g_settings.touch_opacity = (float)atof(val);
    else if (!strcmp(key, "touch_stick_fixed")) g_settings.touch_stick_fixed = atoi(val) != 0;
    else if (!strcmp(key, "touch_edit_button")) g_settings.touch_edit_button = atoi(val) != 0;
    else if (!strcmp(key, "touch_hide_xy_hud")) g_settings.touch_hide_xy_hud = atoi(val) != 0;
    else if (!strcmp(key, "touch_dpad")) g_settings.touch_dpad = atoi(val) != 0;
    else if (!strcmp(key, "touch_size")) g_settings.touch_size = (float)atof(val);
    else if (!strncmp(key, "touch_ctl_", 10)) {  // (the layout editor: x, y, size, hidden)
        for (int i = 0; i < TOUCH_NCTL; i++) {
            if (strcmp(key + 10, touch_control_name(i))) continue;
            float x = -1, y = -1, s = 1;
            int hid = 0;
            if (sscanf(val, "%f , %f , %f , %d", &x, &y, &s, &hid) >= 3) {
                g_settings.touch_moved[i] = x >= 0 && y >= 0;
                g_settings.touch_pos[i][0] = x, g_settings.touch_pos[i][1] = y;
                g_settings.touch_scale[i] = s, g_settings.touch_hidden[i] = hid != 0;
            }
        }
    }
    else if (!strcmp(key, "rumble")) g_settings.rumble = atoi(val) != 0;
    else if (!strcmp(key, "rumble_strength")) g_settings.rumble_strength = atoi(val);
    else if (!strcmp(key, "controller_light")) g_settings.controller_light = atoi(val) != 0;
    else if (!strcmp(key, "background_input")) g_settings.bg_input = atoi(val) != 0;
    else if (!strcmp(key, "move_360")) g_settings.move_360 = atoi(val) != 0;
    else if (!strcmp(key, "hookshot_8way")) g_settings.hookshot_8way = atoi(val) != 0;
    else if (!strcmp(key, "blur_removal")) g_settings.blur_removal = atoi(val) != 0;
    else if (!strcmp(key, "hud")) g_settings.hud_pos = !strcmp(val, "edges") ? HUD_EDGES : HUD_CENTERED;
    else if (!strcmp(key, "hide_hero_icon")) g_settings.hide_hero_icon = atoi(val) != 0;
    else if (!strcmp(key, "pause_unfocused")) g_settings.pause_unfocused = atoi(val) != 0;
    else if (!strcmp(key, "remember_window")) g_settings.remember_window = atoi(val) != 0;
    else if (!strcmp(key, "window_size")) sscanf(val, "%dx%d", &g_settings.window_w, &g_settings.window_h);
    else if (!strcmp(key, "mirror_mode")) g_settings.mirror_mode = atoi(val) != 0;
    else if (!strcmp(key, "prompts")) g_settings.prompts = !strcmp(val, "nintendo") ? PROMPTS_NINTENDO : !strcmp(val, "xbox") ?
                                                          PROMPTS_XBOX : !strcmp(val, "playstation") ? PROMPTS_PLAYSTATION : PROMPTS_AUTO;
    else if (!strcmp(key, "face_buttons_by_label")) g_settings.face_by_label = atoi(val) != 0;
    else if (!strcmp(key, "language")) {  // ("auto" or one of the game's codes; anything else: auto)
        // (zh-CN / zh-TW: what a settings file from before this wrote; the game reads zh-Hans / zh-Hant)
        const char *v = !strcmp(val, "zh-CN") ? "zh-Hans" : !strcmp(val, "zh-TW") ? "zh-Hant" : val;
        g_settings.language = LANG_AUTO;
        for (int i = 1; i < N_LANGUAGES; i++)
            if (!strcmp(v, g_language_codes[i])) g_settings.language = i;
    }
    else if (!strcmp(key, "tracker")) g_settings.tracker = atoi(val) != 0;
    else if (!strcmp(key, "tracker_filters")) g_settings.tracker_filters = atoi(val);
    else if (!strcmp(key, "menu_tip_seen")) g_settings.menu_tip_seen = atoi(val) != 0;
    else if (!strcmp(key, "aspect_asked")) g_settings.aspect_asked = atoi(val) != 0;
    else if (!strcmp(key, "onedrive_kept")) g_settings.onedrive_kept = atoi(val) != 0;
    else if (!strcmp(key, "old_app_asked")) g_settings.old_app_asked = atoi(val) != 0;
    else if (!strcmp(key, "chaos_letters"))
        g_settings.chaos_letters = !strcmp(val, "off") ? CHAOS_LETTERS_OFF : !strcmp(val, "explored") ? CHAOS_LETTERS_EXPLORED : CHAOS_LETTERS_MAP;
    else if (!strcmp(key, "cheat_hearts")) g_settings.cheat_hearts = atoi(val) != 0;
    else if (!strcmp(key, "cheat_ammo")) g_settings.cheat_ammo = atoi(val) != 0;
    else if (!strcmp(key, "cheat_rupees")) g_settings.cheat_rupees = atoi(val) != 0;
    else if (!strcmp(key, "cheat_hookshot")) g_settings.cheat_hookshot = atoi(val) != 0;
    else if (!strcmp(key, "no_buff_drops")) g_settings.no_buff_drops = atoi(val) != 0;
    else if (!strcmp(key, "diff_damage")) g_settings.diff_damage = (float)atof(val);
    else if (!strcmp(key, "walk_speed")) g_settings.walk_speed = (float)atof(val);
    else if (!strcmp(key, "walk_speed_dungeons")) g_settings.walk_speed_dungeons = atoi(val) != 0;
    else if (!strcmp(key, "text_speed")) {
        g_settings.text_speed = TEXT_SPEED_NORMAL;
        for (int i = 0; i < N_TEXT_SPEEDS; i++) if (!strcmp(val, k_text_speed_keys[i])) g_settings.text_speed = i;
    }
    else if (!strcmp(key, "diff_ohko")) g_settings.diff_ohko = atoi(val) != 0;
    else if (!strcmp(key, "diff_hero")) g_settings.diff_hero = atoi(val) != 0;
    else if (!strcmp(key, "timer")) g_settings.timer = atoi(val) != 0;
    else if (!strcmp(key, "timer_position")) g_settings.timer_pos = !strcmp(val, "right") ? TIMER_POS_RIGHT : TIMER_POS_LEFT;
    else if (!strcmp(key, "livesplit")) g_settings.livesplit = atoi(val) != 0;
    else if (!strcmp(key, "rando_options")) strlcpy(g_settings.rando_options, val, sizeof g_settings.rando_options);
    else if (!strcmp(key, "rando_preset")) {  // (in order; past the cap: dropped)
        for (int i = 0; i < RANDO_PRESETS_MAX; i++)
            if (!g_settings.rando_presets[i][0]) { strlcpy(g_settings.rando_presets[i], val, sizeof g_settings.rando_presets[i]); break; }
    }
    else if (!strcmp(key, "livesplit_host")) strlcpy(g_settings.livesplit_host, val, sizeof g_settings.livesplit_host);
    else if (!strcmp(key, "tunic")) col_parse(&g_settings.tunic, val);  // (colour rows: runtime/cosmetic_colour.c)
    else if (!strcmp(key, "hearts")) col_parse(&g_settings.hearts, val);
    else if (!strcmp(key, "hair")) col_parse(&g_settings.hair, val);
    else if (!strcmp(key, "shield")) col_parse(&g_settings.shield, val);
    else if (!strcmp(key, "skin")) col_parse(&g_settings.skin, val);
    else if (!strcmp(key, "leaves")) col_parse(&g_settings.leaves, val);
    else if (!strcmp(key, "grass")) col_parse(&g_settings.grass, val), col_fix(&g_settings.grass, COL_SLOT_GRASS);
    else if (!strcmp(key, "sand")) col_parse(&g_settings.sand, val);
    else if (!strcmp(key, "water")) col_parse(&g_settings.water, val);
    else if (!strcmp(key, "fences")) col_parse(&g_settings.fences, val);
    else if (!strcmp(key, "walls")) col_parse(&g_settings.walls, val), col_fix(&g_settings.walls, COL_SLOT_WALLS);
    else if (!strcmp(key, "houses")) col_parse(&g_settings.houses, val);
    else if (!strcmp(key, "screen_filter")) {
        for (int i = 0; i < N_SCREEN_FILTERS; i++) if (!strcmp(val, k_screen_filter_keys[i])) g_settings.screen_filter = i;
    }
    else if (!strcmp(key, "weather")) {
        for (int i = 0; i < N_WEATHERS; i++) if (!strcmp(val, k_weather_keys[i])) g_settings.weather = i;
    }
    else if (!strcmp(key, "enemy_colours")) {
        for (int i = 0; i < N_ENEMY_COLOUR_MODES; i++) if (!strcmp(val, k_enemy_colour_keys[i])) g_settings.enemy_colours = i;
    }
    else return bind_settings_load(key, val);  // bind_pad_* / bind_key_*: runtime/hle/bindings.c
    return true;
}

// ---- Settings for one run: --set key=value, --fullscreen / --windowed (runtime/main.c), LARECOMP_SET="k=v;k=v"
// Applied after larecomp.ini and never saved: settings_save writes the file's own lines for those keys, unless the
// setting was changed in the menu during the run (then that change is saved, as usual).
enum { MAX_OVERRIDES = 64 };
static struct { char key[64], val[128]; char *file_lines, *run_lines; bool active; } g_ovr[MAX_OVERRIDES];
static int g_novr;

static char *str_dup(const char *s) { size_t n = strlen(s) + 1; char *d = malloc(n); if (d) memcpy(d, s, n); return d; }
static void str_add(char **dst, const char *line) {  // (appends line and a line end)
    size_t a = *dst ? strlen(*dst) : 0, b = strlen(line);
    char *d = realloc(*dst, a + b + 2);
    if (!d) return;
    memcpy(d + a, line, b), d[a + b] = '\n', d[a + b + 1] = 0;
    *dst = d;
}
// A settings line's key ("" for comments and blank lines)
static void line_key(const char *line, char key[64]) {
    key[0] = 0;
    if (sscanf(line, " %63[^= \r\n]", key) != 1 || key[0] == '#') key[0] = 0;
}
static int find_override(const char *key) {
    for (int i = 0; i < g_novr; i++) if (!strcmp(g_ovr[i].key, key)) return i;
    return -1;
}

static void parse_overrides(void) {
    const char *e = getenv("LARECOMP_SET");
    if (!e || !*e) return;
    char *all = str_dup(e);
    if (!all) return;
    for (char *t = all, *next; t; t = next) {
        next = t + strcspn(t, ";\n");
        if (*next) *next++ = 0;
        else next = NULL;
        while (isspace((unsigned char)*t)) t++;
        if (!*t) continue;
        char *eq = strchr(t, '=');
        if (!eq) { LOG("[settings] --set %s: not key=value, ignored\n", t); continue; }
        char *k = t, *v = eq + 1, *ke = eq;
        while (ke > k && isspace((unsigned char)ke[-1])) ke--;
        *ke = 0;
        while (isspace((unsigned char)*v)) v++;
        for (char *ve = v + strlen(v); ve > v && isspace((unsigned char)ve[-1]);) *--ve = 0;
        if (strlen(k) >= sizeof g_ovr[0].key || strlen(v) >= sizeof g_ovr[0].val) { LOG("[settings] --set %s: too long, ignored\n", k); continue; }
        int i = find_override(k);  // (a key twice: the last one)
        if (i < 0) {
            if (g_novr == MAX_OVERRIDES) { LOG("[settings] --set: more than %d settings, %s ignored\n", MAX_OVERRIDES, k); continue; }
            i = g_novr++;
        }
        snprintf(g_ovr[i].key, sizeof g_ovr[i].key, "%s", k);
        snprintf(g_ovr[i].val, sizeof g_ovr[i].val, "%s", v);
    }
    free(all);
}

static void write_settings(FILE *f);

// What settings_save would write now, as one string (malloc'd; NULL: couldn't)
static char *render_settings(void) {
    char tmp[1100];
    snprintf(tmp, sizeof tmp, "%s.render", SETTINGS_FILE);
    FILE *f = fopen(tmp, "w+b");
    if (!f) return NULL;
    write_settings(f);
    long n = ftell(f);
    char *t = n >= 0 ? malloc((size_t)n + 1) : NULL;
    rewind(f);
    if (t) t[fread(t, 1, (size_t)n, f)] = 0;
    fclose(f);
    remove(tmp);
    return t;
}
// The lines of text for key, joined (malloc'd, "" if none)
static char *lines_for(const char *text, const char *key) {
    char *out = str_dup(""), k[64];
    for (const char *p = text; p && *p;) {
        const char *nl = strchr(p, '\n');
        size_t n = nl ? (size_t)(nl - p) : strlen(p);
        char line[1024];
        snprintf(line, sizeof line, "%.*s", (int)(n < sizeof line ? n : sizeof line - 1), p);
        line_key(line, k);
        if (k[0] && !strcmp(k, key)) str_add(&out, line);
        p = nl ? nl + 1 : p + n;
    }
    return out;
}

static void apply_overrides(void) {
    char *now = NULL;
    for (int i = 0; i < g_novr; i++) {
        bool empty_ok = value_optional(g_ovr[i].key) || !strncmp(g_ovr[i].key, "bind_", 5);
        if ((!g_ovr[i].val[0] && !empty_ok) || !settings_apply(g_ovr[i].key, g_ovr[i].val)) {
            LOG("[settings] --set %s=%s: %s, ignored\n", g_ovr[i].key, g_ovr[i].val,
                g_ovr[i].val[0] || empty_ok ? "unknown setting" : "needs a value");
            continue;
        }
        g_ovr[i].active = true;
        LOG("[settings] %s = %s for this run (not saved)\n", g_ovr[i].key, g_ovr[i].val);
    }
    for (int i = 0; i < g_novr; i++)
        if (g_ovr[i].active) {
            if (!now && !(now = render_settings())) { LOG("[settings] can't keep --set out of %s\n", SETTINGS_FILE); break; }
            g_ovr[i].run_lines = lines_for(now, g_ovr[i].key);
        }
    free(now);
}

// settings_save's text with the run's settings put back to the file's (NULL: no run settings, or couldn't)
static char *text_without_overrides(void) {
    bool any = false;
    for (int i = 0; i < g_novr; i++) any |= g_ovr[i].active && g_ovr[i].run_lines;
    if (!any) return NULL;
    char *now = render_settings();
    if (!now) return NULL;
    for (int i = 0; i < g_novr; i++) {  // (changed in the menu since: the change is the player's, saved from now on)
        if (!g_ovr[i].active || !g_ovr[i].run_lines) continue;
        char *cur = lines_for(now, g_ovr[i].key);
        if (cur && strcmp(cur, g_ovr[i].run_lines)) {
            g_ovr[i].active = false;
            LOG("[settings] %s changed in the menu: saved\n", g_ovr[i].key);
        }
        free(cur);
    }
    char *out = str_dup(""), k[64];
    bool done[MAX_OVERRIDES] = {0};
    for (const char *p = now; *p;) {
        const char *nl = strchr(p, '\n');
        size_t n = nl ? (size_t)(nl - p) : strlen(p);
        char line[1024];
        snprintf(line, sizeof line, "%.*s", (int)(n < sizeof line ? n : sizeof line - 1), p);
        line_key(line, k);
        int i = k[0] ? find_override(k) : -1;
        if (i < 0 || !g_ovr[i].active || !g_ovr[i].run_lines) str_add(&out, line);
        else if (!done[i] && g_ovr[i].file_lines && g_ovr[i].file_lines[0]) {  // (the file's own lines, where the
            size_t a = strlen(out), b = strlen(g_ovr[i].file_lines);      //  first one was; none: the key stays out)
            char *d = realloc(out, a + b + 1);
            if (d) memcpy(d + a, g_ovr[i].file_lines, b + 1), out = d;
        }
        if (i >= 0) done[i] = true;
        p = nl ? nl + 1 : p + n;
    }
    free(now);
    return out;
}

char *settings_text(void) {
    settings_load();
    return render_settings();
}

void settings_load(void) {
    static bool loaded;
    if (loaded) return;
    loaded = true;
    parse_overrides();
    FILE *f = fopen(SETTINGS_FILE, "r");
    if (f) {
        char line[256];
        bool tip_key = false, aspect_key = false;
        while (fgets(line, sizeof line, f)) {
            line[strcspn(line, "\r\n")] = 0;
            char key[64];
            char val[128] = {0};
            int fields = sscanf(line, " %63[^= ] = %127[^\n]", key, val);
            if (fields < 1) continue;
            int o = find_override(key);
            if (o >= 0) str_add(&g_ovr[o].file_lines, line);  // (kept for settings_save)
            if (fields != 2 && !value_optional(key)) continue;
            if (!strcmp(key, "menu_tip_seen")) tip_key = true;
            if (!strcmp(key, "aspect_asked")) aspect_key = true;
            settings_apply(key, val);
        }
        fclose(f);
        if (!tip_key) g_settings.menu_tip_seen = true;  // (a settings file from before the note: not a first launch)
        if (!aspect_key) g_settings.aspect_asked = true;  // (likewise: the aspect ratio was chosen already)
        LOG("[settings] loaded %s\n", SETTINGS_FILE);
    }
    apply_overrides();
    if (g_settings.show_fps > FPS_OFF && g_settings.show_fps < N_FPS_CORNERS) g_settings.fps_corner = g_settings.show_fps;
    // (a settings file from before the Randomizer row: the seed PLAY started last is the row's start)
    if (!g_settings.rando_last[0]) strlcpy(g_settings.rando_last, g_settings.rando_seed, sizeof g_settings.rando_last);
    if (g_settings.volume < 0) g_settings.volume = 0;
    if (g_settings.volume > 2) g_settings.volume = 2;
    if (g_settings.rumble_strength < 25 || g_settings.rumble_strength > 100) g_settings.rumble_strength = 100;
}

// The settings file's text (settings_save writes it)
static void write_settings(FILE *f) {
    fprintf(f, "# LAS Recomp settings (edited from the in-game menu: F1, Esc, or Minus+Plus on a controller)\n");
    fprintf(f, "aspect = %s\n", g_settings.aspect == ASPECT_ORIGINAL ? "original" : "unlocked");
    fprintf(f, "hud = %s\n", g_settings.hud_pos == HUD_EDGES ? "edges" : "centered");
    fprintf(f, "fullscreen = %d\n", g_settings.fullscreen);
    fprintf(f, "volume = %.2f\n", g_settings.volume);
    fprintf(f, "audio_output = %s\n", k_audio_out_keys[g_settings.audio_out == AUDIO_OUT_51]);
    fprintf(f, "reverb = %d\n", g_settings.reverb);
    fprintf(f, "movie_audio = %d\n", g_settings.movie_audio);
    fprintf(f, "powerup_music = %d\n", g_settings.powerup_music);
    fprintf(f, "menu_sounds = %d\n", g_settings.menu_sounds);
    {
        static const char *const corners[] = {"off", "top_left", "top_right", "bottom_left", "bottom_right"};
        int c = g_settings.show_fps;
        fprintf(f, "show_fps = %s\n", corners[c >= 0 && c < N_FPS_CORNERS ? c : 0]);
        c = g_settings.fps_corner;
        fprintf(f, "fps_corner = %s\n", corners[c > 0 && c < N_FPS_CORNERS ? c : FPS_TOP_LEFT]);
        fprintf(f, "fps_advanced = %d\n", g_settings.fps_advanced);
    }
    fprintf(f, "frame_interp = %d\n", g_settings.frame_interp);
#ifdef __APPLE__
    fprintf(f, "metal_hud = %d\n", g_settings.metal_hud);
#endif
    fprintf(f, "upscaler = %s\n", g_settings.upscaler_auto ? "auto" : g_settings.upscaler == UPSCALE_METALFX ? "metalfx" :
                                   g_settings.upscaler == UPSCALE_FSR1 ? "fsr1" : "bilinear");
    fprintf(f, "antialias = %s\n", g_settings.antialias == AA_SMAA ? "smaa" : "off");
    {
        static const char *sh[] = {"off", "0.5x", "default", "2x", "3x", "4x"};
        int q = g_settings.shadow_quality;
        fprintf(f, "shadows = %s\n", sh[q >= SHADOW_OFF && q <= SHADOW_4X ? q : SHADOW_DEFAULT]);
    }
    fprintf(f, "ambient_occlusion = %s\n", g_settings.ao_quality == AO_HIGH ? "high" : g_settings.ao_quality == AO_OFF ? "off" : "switch");
    fprintf(f, "resolution = %s\n", g_settings.res_auto ? "auto" : res_name(g_settings.res_mode));
    fprintf(f, "dynamic_resolution = %d\n", g_settings.dyn_res);
    fprintf(f, "dynamic_min = %d\n", g_settings.dyn_min);
    fprintf(f, "fps_target = %s\n", g_settings.fps_target == FPS_TARGET_30 ? "30" : g_settings.fps_target == FPS_TARGET_MIXED ? "mixed" : "60");
    fprintf(f, "inv_keys = %d\n", g_settings.inv_keys);
    fprintf(f, "dpad_mode = %s\n", g_settings.dpad_mode == DPAD_ITEMS ? "items" : g_settings.dpad_mode == DPAD_MOVE ? "move" : "nothing");
    fprintf(f, "touch_controls = %s\n", g_settings.touch_mode == 1 ? "always" : g_settings.touch_mode == 2 ? "off" : "auto");
    fprintf(f, "touch_opacity = %.2f\n", g_settings.touch_opacity);
    fprintf(f, "touch_stick_fixed = %d\ntouch_hide_xy_hud = %d\ntouch_edit_button = %d\n", g_settings.touch_stick_fixed,
            g_settings.touch_hide_xy_hud, g_settings.touch_edit_button);
    fprintf(f, "touch_size = %.2f\n", g_settings.touch_size);
    fprintf(f, "touch_dpad = %d\n", g_settings.touch_dpad);
    {
        for (int i = 0; i < TOUCH_NCTL; i++)
            if (g_settings.touch_moved[i] || g_settings.touch_hidden[i] || (g_settings.touch_scale[i] > 0.1f && fabsf(g_settings.touch_scale[i] - 1) > 0.01f))
                fprintf(f, "touch_ctl_%s = %.4f, %.4f, %.2f, %d\n", touch_control_name(i), g_settings.touch_moved[i] ? g_settings.touch_pos[i][0] : -1,
                        g_settings.touch_moved[i] ? g_settings.touch_pos[i][1] : -1, g_settings.touch_scale[i] > 0.1f ? g_settings.touch_scale[i] : 1,
                        g_settings.touch_hidden[i]);
    }
    fprintf(f, "rumble = %d\n", g_settings.rumble);
    fprintf(f, "rumble_strength = %d\n", g_settings.rumble_strength);
    fprintf(f, "controller_light = %d\n", g_settings.controller_light);
    fprintf(f, "background_input = %d\n", g_settings.bg_input);
    fprintf(f, "hookshot_8way = %d\n", g_settings.hookshot_8way);
    fprintf(f, "move_360 = %d\nblur_removal = %d\nhide_hero_icon = %d\n", g_settings.move_360, g_settings.blur_removal,
            g_settings.hide_hero_icon);
    fprintf(f, "pause_unfocused = %d\nremember_window = %d\n", g_settings.pause_unfocused, g_settings.remember_window);
    if (g_settings.window_w > 0 && g_settings.window_h > 0)
        fprintf(f, "window_size = %dx%d\n", g_settings.window_w, g_settings.window_h);
    static const char *const prompts[] = {"auto", "nintendo", "xbox", "playstation"};
    fprintf(f, "prompts = %s\n", prompts[g_settings.prompts & 3]);
    fprintf(f, "face_buttons_by_label = %d\n", g_settings.face_by_label);
    fprintf(f, "mirror_mode = %d\n", g_settings.mirror_mode);
    fprintf(f, "language = %s\n", g_language_codes[g_settings.language > LANG_AUTO && g_settings.language < N_LANGUAGES
                                                     ? g_settings.language : LANG_AUTO]);
    fprintf(f, "tracker = %d\n", g_settings.tracker);
    if (g_settings.tracker_filters >= 0) fprintf(f, "tracker_filters = %d\n", g_settings.tracker_filters);
    fprintf(f, "aspect_asked = %d\n", g_settings.aspect_asked);
    fprintf(f, "menu_tip_seen = %d\n", g_settings.menu_tip_seen);
    fprintf(f, "onedrive_kept = %d\n", g_settings.onedrive_kept);
    fprintf(f, "old_app_asked = %d\n", g_settings.old_app_asked);
    static const char *const letters[] = {"off", "explored", "map"};
    fprintf(f, "chaos_letters = %s\n", letters[g_settings.chaos_letters]);
    fprintf(f, "cheat_hearts = %d\ncheat_ammo = %d\ncheat_rupees = %d\n", g_settings.cheat_hearts, g_settings.cheat_ammo,
            g_settings.cheat_rupees);
    fprintf(f, "cheat_hookshot = %d\n", g_settings.cheat_hookshot);
    fprintf(f, "no_buff_drops = %d\n", g_settings.no_buff_drops);
    fprintf(f, "diff_damage = %.2f\ndiff_ohko = %d\ndiff_hero = %d\n", g_settings.diff_damage, g_settings.diff_ohko,
            g_settings.diff_hero);
    fprintf(f, "walk_speed = %.2f\n", g_settings.walk_speed);
    fprintf(f, "walk_speed_dungeons = %d\n", g_settings.walk_speed_dungeons);
    fprintf(f, "text_speed = %s\n", k_text_speed_keys[g_settings.text_speed]);
    fprintf(f, "timer_position = %s\n", g_settings.timer_pos == TIMER_POS_RIGHT ? "right" : "left");
    fprintf(f, "timer = %d\nlivesplit = %d\nlivesplit_host = %s\n", g_settings.timer, g_settings.livesplit,
            g_settings.livesplit_host);
    static const struct { const char *key; const CosColour *c; } cols[] = {
        {"tunic", &g_settings.tunic}, {"hearts", &g_settings.hearts}, {"hair", &g_settings.hair},
        {"shield", &g_settings.shield}, {"skin", &g_settings.skin},
        {"leaves", &g_settings.leaves}, {"grass", &g_settings.grass}, {"sand", &g_settings.sand},
        {"water", &g_settings.water}, {"fences", &g_settings.fences}, {"walls", &g_settings.walls},
        {"houses", &g_settings.houses}};
    for (size_t i = 0; i < sizeof cols / sizeof *cols; i++) {
        char v[16];
        col_format(cols[i].c, v, sizeof v);
        fprintf(f, "%s = %s\n", cols[i].key, v);
    }
    fprintf(f, "enemy_colours = %s\n", k_enemy_colour_keys[g_settings.enemy_colours]);
    fprintf(f, "screen_filter = %s\n", k_screen_filter_keys[g_settings.screen_filter]);
    fprintf(f, "weather = %s\n", k_weather_keys[g_settings.weather]);
    if (g_settings.cosmetics_seed[0]) fprintf(f, "cosmetics_seed = %s\n", g_settings.cosmetics_seed);
    bind_settings_save(f);
    fprintf(f, "rando_seed = %s\n", g_settings.rando_seed);
    if (g_settings.rando_last[0]) fprintf(f, "rando_last = %s\n", g_settings.rando_last);
    if (g_settings.rando_options[0]) fprintf(f, "rando_options = %s\n", g_settings.rando_options);
    for (int i = 0; i < RANDO_PRESETS_MAX; i++)
        if (g_settings.rando_presets[i][0]) fprintf(f, "rando_preset = %s\n", g_settings.rando_presets[i]);
}

void settings_save(void) {
#if PLAT_TOUCH
    // Written to larecomp.ini.tmp, then put in its place: a phone ends apps in the background at any moment (the app
    // saves then too: vulkan/device.c), and a file cut short there lost every setting. One writer at a time. (From
    // Nycolazs's LASRecomp-Android-Plus via mamcjr's LASRecompAndroid, MIT.)
    static atomic_flag lock = ATOMIC_FLAG_INIT;
    char tmp[1024];
    snprintf(tmp, sizeof tmp, "%s.tmp", SETTINGS_FILE);
    while (atomic_flag_test_and_set(&lock)) {}
    FILE *f = fopen(tmp, "w");
    if (!f) { LOG("[settings] cannot write %s\n", tmp); atomic_flag_clear(&lock); return; }
#else
    FILE *f = fopen(SETTINGS_FILE, "w");
    if (!f) { LOG("[settings] cannot write %s\n", SETTINGS_FILE); return; }
#endif
    char *text = text_without_overrides();  // (--set: those keys keep the file's values)
    if (text) fputs(text, f), free(text);
    else write_settings(f);
#if PLAT_TOUCH
    if (fclose(f) != 0 || rename(tmp, SETTINGS_FILE) != 0) LOG("[settings] cannot write %s\n", SETTINGS_FILE);
    atomic_flag_clear(&lock);
#else
    fclose(f);
#endif
}
