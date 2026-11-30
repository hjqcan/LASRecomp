# Vulkan per-GPU defaults

Some Vulkan settings are on by default only for certain GPUs or drivers, because they were measured or needed there.
Each default was tested on one driver, so other drivers with the same vendor get it untested. If a report comes from
one of these GPUs and looks like a rendering or speed bug, turn the default off with its switch (an environment
variable, `=0` off, `=1` on) and see if the problem goes away. The log names each choice and whether it came from the
switch or the default for that GPU (`[vk] ...` lines near the start).

The defaults are set in `runtime/nvn/vulkan/exec.c` (`vk_exec_init` and nearby) and `runtime/nvn/vulkan/device.c`.

Vendor IDs: 0x13B5 Arm (Mali), 0x5143 Qualcomm (Adreno), 0x8086 Intel, 0x1002 AMD.

| Default | Where it's on | Tested on | Added | Switch |
|---|---|---|---|---|
| Structured shaders (static branch stacks, no jump loop) | Mali, Adreno | PanVK (RK3588), Turnip | #562 | `LARECOMP_VK_STRUCTURE` |
| c1 inlined, hot constant buffer words as push constants | Mali, Adreno | PanVK; Turnip (Adreno 643) | #563, #579 | `LARECOMP_VK_PUSH_CB`, `LARECOMP_VK_INLINE_C1` |
| No constant-buffer push constants (c1 still inlined) | Qualcomm's own driver | Adreno X2-90, Windows driver E17.52.12.00: most of the picture black with them, or with fragment words only (`LARECOMP_VK_PUSH_VS=0`) the file select's text missing | #779 | `LARECOMP_VK_PUSH_CB` |
| Fragment quad shuffles through derivatives (no subgroup operations in fragment shaders) | drivers that list subgroups for compute only (Turnip on Adreno 6xx) | Turnip 26.0 / 26.2, Adreno 650 (Retroid Pocket 5): a GPU hang in Marin and Tarin's house without it | | `LARECOMP_VK_QUAD_DERIV` |
| Fragment quad shuffles as subgroup quad swaps (helper invocations take part; general shuffles don't promise that) | drivers with quad operations in fragment shaders | RADV, Mesa 26.3.1, RX 9070 XT in Echoes of Wisdom (shared translator): white dots along triangle edges without it. RTX 3080 Ti, NVIDIA 610.88, Windows: house, field and Catfish's Maw match the old path | ReTri #147 | `LARECOMP_VK_QUAD_OPS` |
| One submission per command list (no 8-pass chunks) | Adreno | Turnip 26.0, Adreno 650: a GPU hang at 720p in the opening's bloom passes with chunks; house at 720p 19.5 -> 17.0 ms | | `LARECOMP_CHUNK_PASSES` |
| HSV recolour in pipeline variants (a specialization constant; draws with a Cosmetics colour use the variant) | Adreno, Mali | Turnip 26.2, Adreno 650: house lit pass at 720p 8.3 -> 5.1 ms with default Cosmetics | | `LARECOMP_VK_TINT_BRANCH` |
| 1x1x1 compute workgroups packed into 64-wide ones (when they share nothing) | Adreno, Mali | Turnip 26.2, Adreno 650: the field's 30x17 tile pass 1.01 -> 0.11 ms; Tail Cave at 720p 14.1 -> 12.4 ms | | `LARECOMP_VK_CS_FOLD` |
| Split pass barriers | Mali | PanVK | | `LARECOMP_VK_SPLIT_BARRIER` |
| Command buffers release their memory at each begin (a memory leak without it) | Arm's driver (not PanVK) | libmali g29p1 (Mali-G610, RK3588) | | `LARECOMP_VK_CB_RELEASE` |
| Command buffers reset as soon as their submission completes (their shader scratch memory is otherwise kept per slot: out of memory on 4 GB) | PanVK | PanVK 25.2.7 (Mali-G610, RK3588), 26.2.4 (Indiedroid Nova 4 GB, RK3588S) | | `LARECOMP_VK_CB_EARLY_RESET` |
| Branch stacks as variables instead of arrays | Intel | | #462 | `LARECOMP_VK_STACK_ARRAYS=1` gives arrays |
| Placeholder colour attachment for depth-only passes | Intel | UHD 630 on Windows (a driver crash without it, #8, #46) | | `LARECOMP_VK_PLACEHOLDER_COLOR` |
| Guest heap as driver memory | RADV, PanVK | PanVK (Mali-G610), RADV | #564, #483 | `LARECOMP_VK_HEAP_DMABUF` |
| fmin / fmax / saturate as the GPU's min / max / clamp | Android (every GPU) | Turnip and Qualcomm's driver (Adreno 830), in LASRecompAndroid | | `LARECOMP_VK_FAST_MINMAX` |
| ASTC textures decoded on the CPU | Android emulator (MoltenVK driver) | API 35 image on an M3 Max | | `LARECOMP_VK_CPU_ASTC` |
| Shader memory through copies (no heap import) | drivers without `VK_EXT_external_memory_host` | PanVK | #556 | none (automatic) |
| Varyings renumbered from 0 per vertex + fragment pair (PanVK before Mesa 26.1 reads fragment inputs at Location 16 and up as garbage: white triangles) | every Mesa driver | PanVK 25.3.6 / 26.0.3 (Mali-G610, RK3588: needed), PanVK 26.2.4 and Turnip (Adreno 643: same image and speed) | #633 | `LARECOMP_VK_COMPACT_VARYINGS` |

Notes:

- The Adreno defaults were measured on Turnip (Mesa) only. Qualcomm's own Windows and Android drivers are untested.
  Signs to watch for there: wrong lighting or colours, black or flickering objects, a crash while building
  pipelines. Try `LARECOMP_VK_PUSH_CB=0` first.
- The shader and pipeline caches key on the shader text, so switching a shader default rebuilds those shaders once.

## Adding a default

Key it by vendor ID (or driver ID when one vendor has several drivers), give it a `LARECOMP_VK_*` switch that works
both ways, log the choice, say in a comment which driver it was measured on, and add a row here.
