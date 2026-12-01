# ReAwakening (LAS Recomp) build
# macOS: Homebrew clang/SDL3/FFmpeg, Metal renderer.
# Windows: MSYS2 UCRT64 shell (see docs/BUILD-windows.md), clang + Vulkan renderer.
# Linux: clang + Vulkan renderer, x86-64 or aarch64 (see docs/linux.md).
# iOS: `make PLATFORM=ios` on a Mac, after `make deps-ios`: Metal renderer, the game code a framework in the app.
UNAME := $(shell uname -s)
comma := ,
ifneq ($(filter MINGW% MSYS% CYGWIN% Windows_NT,$(UNAME) $(OS)),)
PLATFORM := windows
else ifeq ($(UNAME),Linux)
PLATFORM := linux
else
PLATFORM ?= macos
endif

# iOS: the same generated code with the moving guest window (DYN_BASE=1 below: an iOS process has 58 GB of address
# space, but the kernel's reserves cut it into a few free gaps that move with every launch - runtime/rt.h packs the
# layout into 5.25 GB, runtime/platform/ios.c finds the gap), its own build dir; static SDL3 / FFmpeg from
# `make deps-ios` (tools/build_deps_ios.sh); the game code is its own framework in the app.
# the oldest iOS the app runs on: the one place it's spelled (tools/build_deps_ios.sh, tools/bundle_ios.sh and the
# start screen's iOS game-code build, runtime/gamebuild.c, all take it from here). 16.4: Metal's BC pixel formats.
IOS_MIN   ?= 16.4
ifeq ($(PLATFORM),ios)
# IOS_SIM=1: the iOS Simulator (arm64) instead of a device - a build check for CI (the game itself is not run
# there); `make deps-ios-sim` first. Same sources, the simulator SDK.
ifdef IOS_SIM
IOS_SDKNAME := iphonesimulator
IOS_TRIPLE  := arm64-apple-ios$(IOS_MIN)-simulator
B         ?= build/ios-sim
DEPS      ?= $(CURDIR)/build/deps-ios-sim
else
IOS_SDKNAME := iphoneos
IOS_TRIPLE  := arm64-apple-ios$(IOS_MIN)
B         ?= build/ios
DEPS      ?= $(CURDIR)/build/deps-ios
endif
IOS_SDK   := $(shell xcrun --sdk $(IOS_SDKNAME) --show-sdk-path)
CROSS     := -target $(IOS_TRIPLE) -isysroot $(IOS_SDK)
DYN_BASE  := 1
# (the --dyn-base output: another tree than the desktop's)
GEN       ?= generated-dyn
endif

# Linux: ARCH (x86_64 / aarch64, default this machine's) picks the target, separately from PLATFORM. The generated code
# differs per arch (AArch64 hosts run the guest's FP/SIMD as inline asm, others use the portable C of simd.h), so a
# cross build has its own generated-<arch>/ and build/<arch>/; SYSROOT is the target's root filesystem (headers, libs).
GEN      ?= generated
ifeq ($(PLATFORM),linux)
HOSTARCH := $(patsubst arm64,aarch64,$(shell uname -m))
ARCH     ?= $(HOSTARCH)
ifneq ($(ARCH),$(HOSTARCH))
CROSS    := --target=$(ARCH)-linux-gnu $(if $(SYSROOT),--sysroot=$(SYSROOT))
GEN      := generated-$(ARCH)
B        ?= build/$(ARCH)
endif
GENSIMD  := --simd $(if $(filter aarch64,$(ARCH)),asm,c)
endif

# B: build dir. MACOS_MIN: oldest macOS to run on (default: this one). DEPS: prefix with SDL3 / FFmpeg instead of
# Homebrew's (make deps). `make app` sets all three (build/mac15, 15.0, build/deps); plain `make` uses none.
B         ?= build
MACOS_MIN ?=
DEPS      ?=
MINFLAG  := $(if $(MACOS_MIN),-mmacosx-version-min=$(MACOS_MIN))
CC       := clang $(MINFLAG) $(CROSS)
CXX      := clang++ $(MINFLAG) $(CROSS)
IMGUI    := third_party/imgui
# -mllvm -disable-licm-promotion: LLVM's LICM pass takes minutes on the few generated files that hold one giant function (main_404 / main_406:
# 12 and 11 minutes at -O1 on a Steam Deck, 33 and 56 s without the promotion; the rest of the files cost the same). Keep in step with GAMELIB_CFLAGS
# in runtime/gamebuild.c (the start screen's build of the same code). (GENFLAGS_BASE: the part every target shares - the iOS export's flags come
# from it too, so the LICM flag reaches zig cc as well.)
GENFLAGS_BASE := -O1 -g0 -fno-strict-aliasing -Wno-return-type -Wno-unused-label -fvisibility=hidden -mllvm -disable-licm-promotion -Iruntime
GENFLAGS := $(GENFLAGS_BASE)

# The game code (made by `make gen` from your own game files) is its own library next to the app (runtime/gamelib.h);
# the app itself holds none of it
# (strip: with no generated code the space between the two would be all that's left, and $(if) takes a lone space as
# true. No comment after the value: make keeps the spaces before it)
GEN_SRC  := $(strip $(wildcard $(GEN)/main/*.c) $(wildcard $(GEN)/sdk/*.c))
# The game code generator (runtime/gen/): in the app (the start screen's setup runs it) and the lasgen tool (cli.cpp)
LASGEN_SRC := $(filter-out runtime/gen/cli.cpp,$(wildcard runtime/gen/*.cpp))
GEN_OBJ  := $(patsubst %.c,$(B)/obj/%.o,$(patsubst $(GEN)/%,%,$(GEN_SRC))) $(B)/obj/tools/gamelib_entry.o
RT_SRC   := $(wildcard runtime/*.c runtime/*.cpp) $(wildcard runtime/hle/*.c) $(wildcard runtime/services/*.c) \
            $(wildcard runtime/rando/*.c runtime/rando/fmt/*.cpp runtime/rando/apply/*.cpp runtime/rando/solve/*.cpp) $(wildcard runtime/nvn/*.c) $(wildcard runtime/nvn/maxwell/*.c) runtime/platform/$(PLATFORM).c \
            $(LASGEN_SRC)
RT_HDRS  := $(wildcard runtime/*.h runtime/game_addresses/*.h runtime/gen/*.h runtime/gen/*.hpp runtime/gen/*.inc runtime/rando/*.h runtime/rando/fmt/*.h runtime/rando/apply/*.h runtime/rando/solve/*.h) $(wildcard runtime/platform/*.h) $(wildcard runtime/nvn/*.h) \
            $(wildcard runtime/nvn/maxwell/*.h) $(wildcard runtime/nvn/vulkan/*.h) $(wildcard runtime/ui/*.h) $(wildcard runtime/ui/mobile/*.h) \
            $(wildcard runtime/ui/lang/*.inc)
UI_SRC   := $(wildcard runtime/ui/*.mm) $(wildcard runtime/ui/mobile/*.mm)  # (mobile/: the touch layer, empty off PLAT_TOUCH)
UI_OBJ   := $(patsubst runtime/%.mm,$(B)/rt/%.o,$(UI_SRC))
IMGUI_OBJ := $(B)/imgui/imgui.o $(B)/imgui/imgui_draw.o $(B)/imgui/imgui_tables.o $(B)/imgui/imgui_widgets.o \
             $(B)/imgui/imgui_impl_sdl3.o
# The iOS export (the start screen's "Recomp for iOS": runtime/iosexport.c, runtime/ui/ios_export_ui.mm, --build-ios)
# is in the desktop apps unless IOSEXPORT=0: it reads the kit and writes the .ipa with miniz (MIT; build/miniz,
# fetched by tools/fetch_miniz.sh - the one fetch a plain `make` does), through runtime/zipfile.c. Not in the iOS app.
IOSEXPORT ?= $(if $(filter ios,$(PLATFORM)),0,1)
MINIZ    := build/miniz
EXPORTFLAG := -DLARECOMP_IOSEXPORT=$(IOSEXPORT)
ifeq ($(IOSEXPORT),1)
MINIZ_OBJ := $(B)/third_party/miniz.o
else
RT_SRC   := $(filter-out runtime/zipfile.c runtime/iosexport.c,$(RT_SRC))
UI_SRC   := $(filter-out runtime/ui/ios_export_ui.mm,$(UI_SRC))
UI_OBJ   := $(patsubst runtime/%.mm,$(B)/rt/%.o,$(UI_SRC))
endif

ifeq ($(PLATFORM),macos)
SDL      := $(or $(DEPS),/opt/homebrew/opt/sdl3)
FFMPEG   := $(or $(DEPS),/opt/homebrew/opt/ffmpeg)
EXE      := $(B)/lasrecomp
DEPINC   := -I$(SDL)/include -I$(FFMPEG)/include
LDFLAGS  := -L$(SDL)/lib -lSDL3 -Wl,-rpath,$(SDL)/lib -L$(FFMPEG)/lib -lavformat -lavcodec -lavutil -lswscale -Wl,-rpath,$(FFMPEG)/lib \
            -framework CoreFoundation -framework Foundation -framework Metal -framework MetalFX -framework QuartzCore -framework AppKit -framework ImageIO -framework CoreGraphics -framework UniformTypeIdentifiers
BACKEND_SRC := $(wildcard runtime/nvn/*.m)
BACKEND_OBJ := $(patsubst runtime/%.m,$(B)/rt/%.o,$(BACKEND_SRC))
IMGUI_OBJ += $(B)/imgui/imgui_impl_metal.o
UIFLAGS  := -fobjc-arc
GAMELIB  := $(B)/lasgame.dylib
GAMELIB_LDFLAGS := -dynamiclib -undefined dynamic_lookup  # (the runtime functions it calls: the app's own)
GAMELIB_SHARED := -shared -Wl,-undefined,dynamic_lookup  # (the same, for the start screen's build: zig cc)
else ifeq ($(PLATFORM),ios)
EXE      := $(B)/lasrecomp
DEPINC   := -I$(DEPS)/include
# SDL3 static: the frameworks it uses; FFmpeg static (the LGPL subset). The game code is its own dylib, as on
# macOS, embedded as Frameworks/LASGame.framework by tools/bundle_ios.sh (the app itself holds none of it);
# -export_dynamic keeps the runtime functions it calls visible to dyld.
LDFLAGS  := -L$(DEPS)/lib -lSDL3 -lavformat -lavcodec -lavutil -lswscale -lbz2 -lz -liconv \
            -Wl,-export_dynamic -Wl,-rpath,@executable_path/Frameworks \
            -framework Foundation -framework UIKit -framework Metal $(if $(IOS_SIM),,-framework MetalFX) -framework QuartzCore \
            -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers -framework CoreMedia \
            -framework CoreVideo -framework AVFoundation -framework AudioToolbox -framework CoreAudio \
            -framework CoreHaptics -framework GameController -framework CoreMotion -framework CoreBluetooth \
            -framework OpenGLES -framework Security -framework CoreText
BACKEND_SRC := $(wildcard runtime/nvn/*.m) runtime/platform/ios_glue.m runtime/platform/ios_picker.m \
               runtime/platform/ios_bookmark.m runtime/platform/ios_prompt.m
BACKEND_OBJ := $(patsubst runtime/%.m,$(B)/rt/%.o,$(BACKEND_SRC))
IMGUI_OBJ += $(B)/imgui/imgui_impl_metal.o
UIFLAGS  := -fobjc-arc
GAMELIB  := $(B)/lasgame.dylib
GAMELIB_LDFLAGS := -dynamiclib -undefined dynamic_lookup -install_name @rpath/LASGame.framework/LASGame
GAMELIB_SHARED :=  # (never built on the device)
else ifeq ($(PLATFORM),linux)
EXE      := $(B)/lasrecomp
DEPINC   := $(if $(DEPS),-I$(DEPS)/include)
ifeq ($(ARCH),x86_64)
GENARCH  ?= -march=x86-64-v3  # as on Windows: AVX2 + FMA for the lifted FP/SIMD code (checked at startup)
endif
GENFLAGS += $(GENARCH) -fPIC
OSFLAGS  := -Wno-format  # (%llx for uint64_t, which is unsigned long here: the same size)
# shaderc as the system's pkg-config file names it (Arch / Fedora / AOSC ship only libshaderc_shared, issue #22);
# without one -lshaderc (Debian / Ubuntu's libshaderc.so). SHADERC=... overrides it.
SHADERC  ?= $(shell pkg-config --libs shaderc 2>/dev/null || echo -lshaderc)
# -rdynamic: crash backtraces name host functions (runtime/platform/linux.c). DEPS: an rpath to its lib/ too, so the
# game finds those libraries when run (the AppImage's own is set by tools/linux/package.sh)
LDFLAGS  := -fuse-ld=lld -rdynamic $(if $(DEPS),-L$(DEPS)/lib -Wl$(comma)-rpath$(comma)$(abspath $(DEPS))/lib) \
            -lSDL3 -lavformat -lavcodec -lavutil -lswscale -lvulkan $(SHADERC) -lpthread -ldl -lm
BACKEND_SRC := $(wildcard runtime/nvn/vulkan/*.c) $(wildcard runtime/nvn/vulkan/*.cpp)
BACKEND_OBJ := $(patsubst runtime/%.cpp,$(B)/rt/%.o,$(patsubst runtime/%.c,$(B)/rt/%.o,$(BACKEND_SRC)))
IMGUI_OBJ += $(B)/imgui/imgui_impl_vulkan.o
UIFLAGS  := -x c++  # the .mm UI sources are plain C++ apart from __APPLE__ blocks
GAMELIB  := $(B)/lasgame.so
GAMELIB_LDFLAGS := -shared -fuse-ld=lld  # (the runtime functions it calls: the app's own, -rdynamic)
GAMELIB_SHARED := -shared
else
EXE      := $(B)/lasrecomp.exe
DEPINC   := $(if $(DEPS),-I$(DEPS)/include)
OSFLAGS  := -D_FILE_OFFSET_BITS=64 -D_POSIX_THREAD_SAFE_FUNCTIONS -D_CRT_RAND_S -DWIN32_LEAN_AND_MEAN -DNOMINMAX \
            $(if $(RELEASE),-DLARECOMP_ZIP_BUILD)  # (the log's [info] line: the release zip)
# ARM64 (MSYS2 CLANGARM64): the guest's FP/SIMD as inline asm, as on Apple Silicon and Linux aarch64
WINARCH  := $(firstword $(subst -, ,$(shell $(CC) -dumpmachine)))
ifeq ($(WINARCH),aarch64)
GENSIMD  := --simd asm
else
GENARCH  ?= -march=x86-64-v3  # AVX2 + FMA for the lifted FP/SIMD code (simd.h); override for older CPUs
endif
GENFLAGS += -D_FILE_OFFSET_BITS=64 $(GENARCH)
LDFLAGS  := -fuse-ld=lld -Wl,--stack,16777216 $(if $(DEPS),-L$(DEPS)/lib) -lSDL3 -lavformat -lavcodec -lavutil -lswscale \
            -lvulkan-1 -lws2_32 -lwinmm -lole32 -lshell32 -lcomdlg32 -luuid -lshaderc_shared \
            $(if $(RELEASE),-Wl$(comma)--subsystem$(comma)windows -Wl$(comma)--strip-debug)  # release: no console window (log -> lasrecomp.log + lasrecomp-backup-*.log), no debug info
ifeq ($(WINARCH),aarch64)
LDFLAGS  += -lpthread  # (winpthreads: linked implicitly by UCRT64's toolchain, not by CLANGARM64's)
endif
BACKEND_SRC := $(wildcard runtime/nvn/vulkan/*.c) $(wildcard runtime/nvn/vulkan/*.cpp)
BACKEND_OBJ := $(patsubst runtime/%.cpp,$(B)/rt/%.o,$(patsubst runtime/%.c,$(B)/rt/%.o,$(BACKEND_SRC)))
BACKEND_OBJ += $(B)/rt/platform/windows_rc.o  # the .exe's icon (Explorer, taskbar)
WINDRES  ?= windres
IMGUI_OBJ += $(B)/imgui/imgui_impl_vulkan.o
UIFLAGS  := -x c++ $(OSFLAGS)  # the .mm UI sources are plain C++ apart from __APPLE__ blocks
GAMELIB  := $(B)/lasgame.dll
# the runtime functions it calls: exported by the .exe, linked through its import library
LDFLAGS  += -Wl,--export-all-symbols -Wl,--out-implib,$(B)/lasrecomp.dll.a
GAMELIB_LDFLAGS := -shared -fuse-ld=lld $(B)/lasrecomp.dll.a
GAMELIB_SHARED := -shared  # (+ the import library: runtime/gamebuild.c)
endif

# DYN_BASE=1: the guest window starts where the process has room instead of at 0x70_0000_0000 (runtime/rt.h), as on
# Android; on the desktop it is for testing that path. The game code is generated with --dyn-base, and the
# define is part of GENFLAGS so such a library has its own id.
ifneq ($(DYN_BASE),)
GENSIMD  += --dyn-base
GENFLAGS += -DLARECOMP_DYN_BASE
OSFLAGS  += -DLARECOMP_DYN_BASE
DYNFLAG  := -DLARECOMP_DYN_BASE
endif

# GAMELIB_ID: what the game code library is built from (the generator, the headers it is compiled against, the
# flags). A library with another id is rebuilt by the start screen, never loaded.
GAMELIB_SRCS := runtime/game_addresses/versions.h $(wildcard runtime/game_addresses/patches_v*.h) \
                $(sort $(wildcard runtime/gen/*.cpp runtime/gen/*.hpp runtime/gen/*.h runtime/gen/*.inc)) \
                tools/rando/patch_variants.json tools/gamelib_entry.c runtime/hle/hle_symbols.txt \
                runtime/cpu.h runtime/simd.h runtime/simd_fp.h runtime/gamelib.h
GAMELIB_ID := $(shell (cat $(GAMELIB_SRCS); echo '$(GENFLAGS)') | (shasum -a 256 2>/dev/null || sha256sum) | cut -c1-16)
# The library's own id adds the game's main build ID (what `make gen` generated from: $(GEN)/main/main_build_id.txt),
# so game code for another game version is never loaded (runtime/gamelib.h gamelib_full_id)
GAMELIB_BUILD := $(shell cut -c1-16 $(GEN)/main/main_build_id.txt 2>/dev/null)
GAMELIB_FULL_ID := $(GAMELIB_ID)-$(or $(GAMELIB_BUILD),unknown)
# GAMELIB_BASE_ID: what every compiled piece of it depends on (the headers, the flags, the pinned compiler). The same
# base keeps the start screen's earlier build pieces: only the pieces whose generated C changed are compiled again
# (runtime/gamebuild.c). Another base: everything is compiled again.
GAMELIB_BASE_SRCS := runtime/cpu.h runtime/simd.h runtime/simd_fp.h runtime/gamelib.h tools/fetch_zig.sh
GAMELIB_BASE_ID := $(shell (cat $(GAMELIB_BASE_SRCS); echo '$(GENFLAGS) $(GAMELIB_SHARED)') | \
                     (shasum -a 256 2>/dev/null || sha256sum) | cut -c1-16)
# The iOS library the start screen can build on any desktop (runtime/gamebuild.c GAMEBUILD_IOS): the id and flags of
# `make PLATFORM=ios` - the base GENFLAGS for the moving window (DYN_BASE), none of this host's additions (-march, -fPIC,
# _FILE_OFFSET_BITS) - so the exported app's runtime accepts it whichever desktop built it
GENFLAGS_IOS := $(GENFLAGS_BASE) -DLARECOMP_DYN_BASE
GAMELIB_IOS_ID := $(shell (cat $(GAMELIB_SRCS); echo '$(GENFLAGS_IOS)') | (shasum -a 256 2>/dev/null || sha256sum) | cut -c1-16)

RT_OBJ   := $(patsubst runtime/%.cpp,$(B)/rt/%.o,$(patsubst runtime/%.c,$(B)/rt/%.o,$(RT_SRC)))
# no path of this machine in what ships: debug info and __FILE__ name the checkout as "." (Windows: its C:/ form too)
PATHMAP  := -ffile-prefix-map=$(CURDIR)=. $(if $(filter windows,$(PLATFORM)),-ffile-prefix-map=$(shell cygpath -m '$(CURDIR)')=.)
RTFLAGS  := -O2 -g -fno-strict-aliasing -Wall -Wno-unused-function -Iruntime -Iruntime/nvn $(EXPORTFLAG) $(DEPINC) $(OSFLAGS) $(PATHMAP)
CXXFLAGS := -O2 -g -std=c++17 -I$(IMGUI) -I$(IMGUI)/backends -Iruntime -Iruntime/nvn $(EXPORTFLAG) $(DEPINC) $(PATHMAP) $(DYNFLAG)

all: $(EXE) $(if $(GEN_SRC),$(GAMELIB))

$(B)/obj/%.o: $(GEN)/%.c runtime/cpu.h runtime/simd.h runtime/simd_fp.h
	@mkdir -p $(dir $@)
	@$(CC) $(GENFLAGS) -c $< -o $@

$(B)/obj/tools/gamelib_entry.o: tools/gamelib_entry.c $(GAMELIB_SRCS) $(wildcard $(GEN)/main/main_build_id.txt)
	@mkdir -p $(dir $@)
	$(CC) $(GENFLAGS) -DGAMELIB_ID='"$(GAMELIB_FULL_ID)"' -c $< -o $@
$(B)/rt/gamelib.o: $(GAMELIB_SRCS)
$(B)/rt/gamelib.o: RTFLAGS += -DGAMELIB_ID='"$(GAMELIB_ID)"'
# the start screen's build of it (runtime/gamebuild.c) uses the same flags
$(B)/rt/gamebuild.o: $(GAMELIB_SRCS) $(GAMELIB_BASE_SRCS) Makefile
$(B)/rt/gamebuild.o: RTFLAGS += -DGAMELIB_ID='"$(GAMELIB_ID)"' -DGAMELIB_BASE_ID='"$(GAMELIB_BASE_ID)"' \
                                -DGAMELIB_CFLAGS='"$(strip $(filter-out -Iruntime,$(GENFLAGS)))"' \
                                -DGAMELIB_SHARED='"$(GAMELIB_SHARED)"' \
                                -DGAMELIB_IOS_ID='"$(GAMELIB_IOS_ID)"' \
                                -DGAMELIB_IOS_CFLAGS='"$(strip $(filter-out -Iruntime,$(GENFLAGS_IOS)))"' \
                                -DIOS_MIN='"$(IOS_MIN)"'

$(B)/rt/%.o: runtime/%.c $(RT_HDRS)
	@mkdir -p $(dir $@)
	$(CC) $(RTFLAGS) -c $< -o $@

# SMAA (third_party/smaa, MIT): the reference shader as a C string for runtime/nvn/smaa_data.c (both backends build
# their passes from it); the non-ASCII bytes in its comments become '?', and its CRLF line ends plain LF (a CR left in
# the string literals ends them early on macOS clang)
$(B)/inc/smaa_hlsl.inc: third_party/smaa/SMAA.hlsl
	@mkdir -p $(dir $@)
	LC_ALL=C tr -d '\r' < $< | LC_ALL=C tr '\200-\377' '?' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/^/"/' -e 's/$$/\\n"/' > $@
$(B)/rt/nvn/smaa_data.o: $(B)/inc/smaa_hlsl.inc
$(B)/rt/nvn/smaa_data.o: RTFLAGS += -I$(B)/inc -Ithird_party/smaa/Textures

# The generator's data (runtime/gamebuild.c): the functions the sdk module's HLE replaces, the randomizer's code
# variants, as C strings
$(B)/inc/hle_symbols.inc: runtime/hle/hle_symbols.txt
	@mkdir -p $(dir $@)
	(LC_ALL=C tr -d '\r' < $< | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/^/"/' -e 's/$$/\\n"/'; echo '""') > $@
$(B)/inc/patch_variants.inc: tools/rando/patch_variants.json
	@mkdir -p $(dir $@)
	(LC_ALL=C tr -d '\r' < $< | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/^/"/' -e 's/$$/\\n"/'; echo '""') > $@
$(B)/rt/gamebuild.o: $(B)/inc/hle_symbols.inc $(B)/inc/patch_variants.inc
$(B)/rt/gamebuild.o: RTFLAGS += -I$(B)/inc

# The shader preparation's variant list (runtime/nvn/shader_prep.h: no shader code, hashes and pipeline state only)
# as a C string for runtime/nvn/shader_prep.c
$(B)/inc/shader_variants.inc: runtime/nvn/shader_variants.txt
	@mkdir -p $(dir $@)
	(LC_ALL=C tr -d '\r' < $< | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/^/"/' -e 's/$$/\\n"/'; echo '""') > $@
$(B)/rt/nvn/shader_prep.o: $(B)/inc/shader_variants.inc
$(B)/rt/nvn/shader_prep.o: RTFLAGS += -I$(B)/inc
# the shader translator's id: part of the shader caches' tag (shader_cache_tag), so a changed translator rebuilds them
TRANSLATOR_SRCS := runtime/nvn/maxwell/translate.c runtime/nvn/maxwell/shader.h
TRANSLATOR_ID := $(shell cat $(TRANSLATOR_SRCS) | (shasum -a 256 2>/dev/null || sha256sum) | cut -c1-12)
$(B)/rt/nvn/shader_prep.o: $(TRANSLATOR_SRCS)
$(B)/rt/nvn/shader_prep.o: RTFLAGS += -DSHADER_TRANSLATOR_ID='"$(TRANSLATOR_ID)"'

$(B)/rt/%.o: runtime/%.cpp $(RT_HDRS)
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) $(OSFLAGS) -c $< -o $@

$(B)/rt/%.o: runtime/%.m $(RT_HDRS)
	@mkdir -p $(dir $@)
	$(CC) $(RTFLAGS) -fobjc-arc -c $< -o $@

# linked to a temp file, then renamed over: a copy of the game still running keeps its (old) file - relinking in
# place gets running copies killed by macOS (code signature of the changed pages). The temp file keeps the real name
# (in a folder of its own): on Windows the import library records the name the game code library loads it by.
$(EXE): $(RT_OBJ) $(BACKEND_OBJ) $(UI_OBJ) $(IMGUI_OBJ) $(MINIZ_OBJ)
	@mkdir -p $(dir $@)link
	$(CXX) -o $(dir $@)link/$(notdir $@) $^ $(LDFLAGS)
	mv -f $(dir $@)link/$(notdir $@) $@

# its id file (<library>.id) says what it was built from without loading it (runtime/gamelib.c)
$(GAMELIB): $(GEN_OBJ) | $(EXE)
	$(CC) $(GAMELIB_LDFLAGS) -o $@.tmp $^
	mv -f $@.tmp $@
	echo $(GAMELIB_FULL_ID) > $@.id

$(B)/rt/ui/%.o: runtime/ui/%.mm $(RT_HDRS)
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) $(UIFLAGS) -c $< -o $@

$(B)/imgui/%.o: $(IMGUI)/%.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@

$(B)/imgui/imgui_impl_%.o: $(IMGUI)/backends/imgui_impl_%.cpp
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -c $< -o $@

$(B)/imgui/imgui_impl_metal.o: $(IMGUI)/backends/imgui_impl_metal.mm
	@mkdir -p $(dir $@)
	$(CXX) $(CXXFLAGS) -fobjc-arc -c $< -o $@

# (one recipe for both files: a rule with two targets runs it once per target under -j, and the script empties the
# folder first - zipfile.o then compiled against a miniz.h that was being replaced)
$(MINIZ)/.fetched: tools/fetch_miniz.sh
	tools/fetch_miniz.sh
$(B)/third_party/miniz.o: $(MINIZ)/.fetched
	@mkdir -p $(dir $@)
	$(CC) -O2 -g -fno-strict-aliasing -Wno-everything $(OSFLAGS) -c $(MINIZ)/miniz.c -o $@
$(B)/rt/zipfile.o: $(MINIZ)/.fetched
$(B)/rt/zipfile.o: RTFLAGS += -I$(MINIZ)

gen: $(LASGEN)
	$(LASGEN) sdk extracted/exefs/sdk 0x7004000000 $(GEN)/sdk --hle runtime/hle/hle_symbols.txt $(GENSIMD)
	$(LASGEN) main extracted/exefs/main 0x7000000000 $(GEN)/main $(GENSIMD)

gen-objs: $(GEN_OBJ)

# Runtime objects only (no generated code, no link): quick compile check
runtime-objs: $(RT_OBJ) $(BACKEND_OBJ) $(UI_OBJ)

# (the exe's version details from this build's version: windows_version.h, written here, read by windows.rc. The
#  numbers from a release tag - v1.2.3, beta_6.1 - and 0,0,0,0 for nightly and test builds)
WIN_VERNUM0 := 0,0,0,0
WIN_VERNUM = $(or $(shell echo '$(VERSION)' | sed -n -e 's/^v\([0-9]*\)\.\([0-9]*\)\.\([0-9]*\)$$/\1,\2,\3,0/p' \
    -e 's/^beta_\([0-9]*\)\.\([0-9]*\)$$/0,\1,\2,0/p' -e 's/^beta_\([0-9]*\)$$/0,\1,0,0/p'),$(WIN_VERNUM0))
$(B)/rt/platform/windows_rc.o: runtime/platform/windows.rc docs/icon/icon.ico runtime/platform/windows.manifest runtime/ui/launcher.mm
	@mkdir -p $(dir $@)
	printf '#define LAS_VERSION_NUM %s\n#define LAS_VERSION_STR "%s"\n' '$(WIN_VERNUM)' '$(VERSION)' > $(dir $@)windows_version.h
	$(WINDRES) -I docs/icon -I runtime/platform -I $(dir $@) -O coff $< -o $@

VERSION  := $(shell sed -n 's/^\#define LARECOMP_VERSION "\(.*\)"/\1/p' runtime/ui/launcher.mm)

# macOS: build/ReAwakening.app, runs on macOS $(APP_MIN)+: the game rebuilt for that in build/mac15 against build/deps
# (`make deps`: SDL3 and LGPL FFmpeg from pinned sources), packaged by tools/bundle_macos.sh. No game files or fonts.
APP_MIN  := 15.0
APP_B    := build/mac15
deps:
	MACOS_MIN=$(APP_MIN) tools/build_deps_macos.sh
deps-ios:
	IOS_MIN=$(IOS_MIN) tools/build_deps_ios.sh
deps-ios-sim:
	SIM=1 IOS_MIN=$(IOS_MIN) tools/build_deps_ios.sh
# iOS: build/ios/LAS Recomp.app and build/dist/ReAwakening-<version>-iOS.ipa, signed with TEAM_ID / PROFILE
# (tools/bundle_ios.sh); DEVICE=<devicectl id> installs and launches it. Holds the game code: for your own devices only.
ipa:
	$(MAKE) PLATFORM=ios
	IOS_MIN=$(IOS_MIN) tools/bundle_ios.sh build/ios/lasrecomp build/ios/lasgame.dylib
app:
	@[ -f build/deps/lib/libSDL3.0.dylib ] || { echo "make deps first"; exit 1; }
	$(MAKE) B=$(APP_B) MACOS_MIN=$(APP_MIN) DEPS=$(CURDIR)/build/deps $(APP_B)/lasrecomp
	MACOS_MIN=$(APP_MIN) tools/bundle_macos.sh $(APP_B)/lasrecomp
# The iOS app without game code (build/ios-skeleton/LAS Recomp.app), and the release's iOS kit around it
# (build/dist/ReAwakening-<version>-iOS.laskit: a zip with the app as Payload/, a linker for each desktop, the Darwin
# headers), which the start screen on any desktop completes with the library it builds there (runtime/iosexport.c).
# Needs `make deps-ios`; the kit needs the five linkers (tools/fetch_lld.sh for each LLD_TARGET).
ios-skeleton:
	$(MAKE) PLATFORM=ios build/ios/lasrecomp
	SKELETON=1 APP="build/ios-skeleton/LAS Recomp.app" IOS_MIN=$(IOS_MIN) tools/bundle_ios.sh build/ios/lasrecomp
ios-kit: ios-skeleton $(MINIZ)/.fetched  # (the kit carries miniz's licence: the desktops' export reads it with miniz)
	tools/ios_kit.sh
# The simulator app (build/ios-sim/LAS Recomp.app, no game code, ad-hoc signed): what CI builds on a Mac runner.
# Needs `make deps-ios-sim`.
ios-sim:
	$(MAKE) PLATFORM=ios IOS_SIM=1 build/ios-sim/lasrecomp
	SKELETON=1 IOS_SIM=1 APP="build/ios-sim/LAS Recomp.app" IOS_MIN=$(IOS_MIN) DEPS=build/deps-ios-sim tools/bundle_ios.sh build/ios-sim/lasrecomp

# macOS release disk image (the .app + an Applications shortcut to drag it onto): build/dist/ReAwakening-<v>-macOS.dmg
dmg: app
	tools/make_dmg.sh

# Windows: build/dist/ReAwakening-<version>-windows-x64.zip (before 2026-11: -windows.zip; the update manifest is still
# update-windows.txt), top folder "LAS Recomp/": the exe, what the start screen builds the game code with on the
# player's machine (tools/fetch_zig.sh slimmed by tools/zig_slim.sh: its runtime built ahead of time, gamelib-src/, the
# exe's import library)
# and the DLLs they load (runs without MSYS2). No game code. The exe is a release build in $(WIN_B):
# linked against the LGPL FFmpeg from `make deps-windows` (MSYS2's is a GPLv3 build) and without a console window
# (RELEASE=1: the log goes next to the exe - lasrecomp.log is the latest run, plus up to five recent
# lasrecomp-backup-*.log - and fatal errors show a message box). Its DLLs are looked up
# with build/deps-win/bin first (the FFmpeg DLL names are the same as MSYS2's GPL ones). vulkan-1.dll is left
# out: every Vulkan driver installs the loader in System32. Saves, seeds and game files go next to the exe at run time.
# Needs: Windows 10+ x64, a Vulkan 1.3 driver, an AVX2 CPU (GENARCH x86-64-v3; checked at startup).
# ARM64 (experimental, from an MSYS2 CLANGARM64 shell): the same steps give ReAwakening-<version>-windows-arm64.zip.
# the zip itself: ReAwakening-... (tools/dist_name.sh); the folder inside stays "LAS Recomp"
# (every shipped self-update unpacks that folder, runtime/update.cpp)
DIST_NAME = ReAwakening
DIST     := build/dist/LAS Recomp
WIN_B    := build/win-release
# the zip's platform name, as the update check names it (runtime/ui/launcher.mm LARECOMP_PLATFORM)
WINZIP   := windows-$(if $(filter aarch64,$(WINARCH)),arm64,x64)
deps-windows:
	tools/build_deps_windows.sh
dist:
	@[ -f build/deps-win/lib/libavcodec.dll.a ] || { echo "make deps-windows first (LGPL FFmpeg)"; exit 1; }
	@[ -x build/zig/zig.exe ] || { echo "tools/fetch_zig.sh first (the compiler)"; exit 1; }
	$(MAKE) B=$(WIN_B) DEPS=$(CURDIR)/build/deps-win RELEASE=1 $(WIN_B)/lasrecomp.exe
	! nm $(WIN_B)/lasrecomp.exe | grep ' f_70' >/dev/null  # (no game code inside)
	rm -rf build/dist && mkdir -p "$(DIST)/gamelib-src"
	cp $(WIN_B)/lasrecomp.exe $(WIN_B)/lasrecomp.dll.a "$(DIST)/"
	tools/zig_slim.sh $(strip $(filter-out -Iruntime,$(GENFLAGS)))  # (zig with its runtime built ahead of time)
	cp -R build/zig-slim "$(DIST)/zig"
	cp runtime/cpu.h runtime/simd.h runtime/simd_fp.h runtime/gamelib.h tools/gamelib_entry.c "$(DIST)/gamelib-src/"
	cp docs/icon/icon_1024.png "$(DIST)/icon.png"
	cp third_party/fonts/Baloo2/Baloo2-SemiBold.ttf "$(DIST)/"  # (start screen font, OFL)
	cp third_party/fonts/Baloo2/OFL.txt "$(DIST)/Baloo2-OFL.txt"
	cp third_party/fonts/HyliaSerif/HyliaSerifBeta-Regular.otf "$(DIST)/"  # (start screen title)
	cp third_party/fonts/HyliaSerif/README.md "$(DIST)/HyliaSerif-README.md"
	cp third_party/fonts/DejaVu/DejaVuSans.ttf third_party/fonts/DejaVu/DejaVuSans-Bold.ttf "$(DIST)/"  # (last-resort fonts, free license)
	cp third_party/fonts/DejaVu/LICENSE "$(DIST)/DejaVu-LICENSE.txt"
	cp README.md LICENSE THIRD-PARTY-NOTICES.txt "$(DIST)/"  # (the bundled components' licence texts: tools/notices.py)
	cp tools/recomplauncher.json "$(DIST)/"  # (launchers read it next to the program: docs/debug-hooks.md "Command line")
	PATH="$(CURDIR)/build/deps-win/bin:$$PATH" ldd $(WIN_B)/lasrecomp.exe | awk '(/ucrt64/ || /clangarm64/ || /deps-win/) && !/vulkan-1/ {print $$3}' | sort -u | \
	    xargs -I{} cp -u {} "$(DIST)/"
	! ls "$(DIST)" | grep -iE 'x264|x265|xvid|postproc'  # (no GPL codec libraries in the release)
	# (no path of this machine inside: build/deps-win, debug info, zig's runtime. Not on CI: its paths name no one)
	if [ "$${CI:-}" != true ]; then \
	    case "$$(basename "$$(cygpath -u "$$USERPROFILE")")" in runner|runneradmin) h= ;; *) h=$$(cygpath -m "$$USERPROFILE") ;; esac; \
	    ! grep -rlaiF -e "$(CURDIR)" -e "$$(cygpath -m '$(CURDIR)')" -e "$$(cygpath -w '$(CURDIR)')" \
	        $${h:+-e "$$h" -e "$$(cygpath -w "$$h")"} "$(DIST)"; fi
	cd build/dist && if command -v zip >/dev/null; then zip -qr "$(DIST_NAME)-$(VERSION)-$(WINZIP).zip" "LAS Recomp"; \
	    else /c/Windows/System32/tar.exe -a -cf "$(DIST_NAME)-$(VERSION)-$(WINZIP).zip" "LAS Recomp"; fi
	@echo "build/dist/$(DIST_NAME)-$(VERSION)-$(WINZIP).zip"

# The randomizer's command-line tool (tools/lasrando.c): the game's own seed code (runtime/rando/) on the command line,
# for converting older seed folders to seed.json, checks and tests. Plain C, no game files.
LASRANDO_C   := runtime/rando/seed.c runtime/rando/json.c runtime/rando/sha512.c
LASRANDO_CXX := tools/lasrando.cpp $(wildcard runtime/rando/fmt/*.cpp runtime/rando/apply/*.cpp runtime/rando/solve/*.cpp)
LASRANDO := build/lasrando$(if $(filter windows,$(PLATFORM)),.exe)
lasrando: $(LASRANDO)
$(LASRANDO): $(LASRANDO_C) $(LASRANDO_CXX) $(wildcard runtime/rando/*.h runtime/rando/fmt/*.h runtime/rando/apply/*.h runtime/rando/solve/*.h)
	@mkdir -p build/lasrando.o
	$(CC) -std=gnu11 -O2 -c runtime/rando/seed.c -o build/lasrando.o/seed.o
	$(CC) -std=gnu11 -O2 -c runtime/rando/json.c -o build/lasrando.o/json.o
	$(CC) -std=gnu11 -O2 -c runtime/rando/sha512.c -o build/lasrando.o/sha512.o
	$(CC) -std=gnu11 -O2 -c runtime/nvn/tegra.c -o build/lasrando.o/tegra.o
	$(CXX) -std=c++17 -O2 -pthread $(LASRANDO_CXX) build/lasrando.o/seed.o build/lasrando.o/json.o build/lasrando.o/sha512.o build/lasrando.o/tegra.o -o $@

# The game code generator on the command line (runtime/gen/cli.cpp; the app runs the same code in-process): `make gen`,
# tools/test_gen_cpp.py
# Built for the machine it runs on, with the plain compiler: an iOS or cross (ARCH=) build's CXX targets the device.
HOSTCXX ?= clang++
LASGEN := build/lasgen$(if $(filter windows,$(PLATFORM)),.exe)
lasgen: $(LASGEN)
$(LASGEN): $(wildcard runtime/gen/*.cpp runtime/gen/*.hpp runtime/gen/*.h runtime/gen/*.inc) runtime/game_addresses/versions.h \
           $(wildcard runtime/game_addresses/patches_v*.h)
	@mkdir -p $(dir $@)
	$(HOSTCXX) -std=c++17 -O2 $(filter %.cpp,$^) -o $@

# Linux: build/dist/ReAwakening-<version>-linux-<arch>.AppImage, built in Ubuntu 22.04 containers (podman) with SDL3, LGPL
# FFmpeg and shaderc inside; the Vulkan loader and GPU drivers are the system's.
# `make appimage` (ARCH: this machine's, or aarch64 cross-compiled), `make appimages` both. See docs/linux.md.
appimage:
	tools/linux/appimage.sh $(ARCH)
appimages:
	tools/linux/appimage.sh x86_64
	tools/linux/appimage.sh aarch64
# `make tarball` (after make appimage): the same files in a .tar.gz, for places without FUSE (docs/linux.md)
tarball:
	tools/linux/tarball.sh $(ARCH)
# release check of the x86-64 AppImage: start screen, into the game, warps to the overworld and every dungeon
smoketest:
	tools/linux/smoketest.sh

.PHONY: dmg all gen lasrando lasgen gen-objs runtime-objs deps deps-windows app dist appimage appimages tarball smoketest

build/test_shaders: tools/test_shaders.m runtime/nvn/maxwell/translate.c runtime/nvn/maxwell/shader.h
	clang -O1 -fobjc-arc -framework Metal -framework Foundation -o $@ tools/test_shaders.m runtime/nvn/maxwell/translate.c
