# whisper.cpp and ggml (MIT), for voice input (docs/voice-input.md): ggml's
# base and its CPU backend, and whisper. The sources and defines are those
# whisper.cpp's own CMake build uses for arm64 (its compile_commands.json,
# v1.9.6): NEON on every arm64 target (Apple silicon, Android, Linux),
# Accelerate on Apple's. No GPU backend yet: Metal is a later step, if the
# measurements ask for it.

load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("@rules_swift//swift:swift_interop_hint.bzl", "swift_interop_hint")

package(default_visibility = ["//visibility:public"])

licenses(["notice"])

exports_files([
    "LICENSE",
    "samples/jfk.wav",
])

# ggml/src/CMakeLists.txt's POSIX conformance, per system.
_POSIX = select({
    "@platforms//os:linux": ["_XOPEN_SOURCE=600", "_GNU_SOURCE"],
    "@platforms//os:android": ["_XOPEN_SOURCE=600", "_GNU_SOURCE"],
    "//conditions:default": ["_XOPEN_SOURCE=600", "_DARWIN_C_SOURCE"],
})

_APPLE_ACCELERATE = select({
    "@platforms//os:macos": ["GGML_USE_ACCELERATE", "ACCELERATE_NEW_LAPACK", "ACCELERATE_LAPACK_ILP64"],
    "@platforms//os:ios": ["GGML_USE_ACCELERATE", "ACCELERATE_NEW_LAPACK", "ACCELERATE_LAPACK_ILP64"],
    "//conditions:default": [],
})

_LINK = select({
    "@platforms//os:macos": ["-framework", "Accelerate"],
    "@platforms//os:ios": ["-framework", "Accelerate"],
    "@platforms//os:android": ["-lm", "-ldl"],
    "//conditions:default": ["-lm", "-ldl", "-lpthread"],
})

_OPTS = ["-O3", "-Wno-everything"]

# What CMake configures from ggml-version.h.in.
genrule(
    name = "ggml_version_h",
    outs = ["ggml/src/ggml-version.h"],
    cmd = "printf '#pragma once\\n#define GGML_VERSION \"1.9.6\"\\n#define GGML_COMMIT \"v1.9.6\"\\n' > $@",
)

cc_library(
    name = "ggml",
    srcs = [
        # ggml-base
        "ggml/src/ggml.c",
        "ggml/src/ggml.cpp",
        "ggml/src/ggml-alloc.c",
        "ggml/src/ggml-backend.cpp",
        "ggml/src/ggml-backend-meta.cpp",
        "ggml/src/ggml-opt.cpp",
        "ggml/src/ggml-threading.cpp",
        "ggml/src/ggml-quants.c",
        "ggml/src/gguf.cpp",
        # ggml (the backends' registry)
        "ggml/src/ggml-backend-reg.cpp",
        "ggml/src/ggml-backend-dl.cpp",
        # ggml-cpu
        "ggml/src/ggml-cpu/ggml-cpu.c",
        "ggml/src/ggml-cpu/ggml-cpu.cpp",
        "ggml/src/ggml-cpu/repack.cpp",
        "ggml/src/ggml-cpu/hbm.cpp",
        "ggml/src/ggml-cpu/quants.c",
        "ggml/src/ggml-cpu/traits.cpp",
        "ggml/src/ggml-cpu/amx/amx.cpp",
        "ggml/src/ggml-cpu/amx/mmq.cpp",
        "ggml/src/ggml-cpu/binary-ops.cpp",
        "ggml/src/ggml-cpu/unary-ops.cpp",
        "ggml/src/ggml-cpu/vec.cpp",
        "ggml/src/ggml-cpu/ops.cpp",
        "ggml/src/ggml-cpu/tiled/tiled.cpp",
        "ggml/src/ggml-cpu/tiled/tiled-kernel.cpp",
        "ggml/src/ggml-cpu/arch/arm/quants.c",
        "ggml/src/ggml-cpu/arch/arm/repack.cpp",
        ":ggml_version_h",
    ] + glob([
        "ggml/src/*.h",
        "ggml/src/ggml-cpu/**/*.h",
    ]),
    hdrs = glob(["ggml/include/*.h"]),
    conlyopts = ["-std=gnu11"],
    copts = _OPTS,
    cxxopts = ["-std=gnu++17"],
    includes = [
        "ggml/include",
        "ggml/src",
        "ggml/src/ggml-cpu",
    ],
    linkopts = _LINK,
    local_defines = _POSIX + _APPLE_ACCELERATE + [
        "GGML_SCHED_MAX_COPIES=4",
        "GGML_USE_CPU",
        "GGML_USE_CPU_REPACK",
        "NDEBUG",
    ],
    target_compatible_with = ["@platforms//cpu:aarch64"],
)

cc_library(
    name = "whisper",
    srcs = [
        "src/whisper.cpp",
        "src/aneforge/whisper-aneforge.cpp",
    ] + glob([
        "src/*.h",
        "src/aneforge/*.h",
    ]),
    hdrs = ["include/whisper.h"],
    aspect_hints = [":whisper_swift"],
    copts = _OPTS,
    cxxopts = ["-std=gnu++17"],
    includes = ["include"],
    local_defines = _POSIX + [
        "GGML_USE_CPU",
        "NDEBUG",
        "WHISPER_VERSION=\\\"1.9.6\\\"",
    ],
    target_compatible_with = ["@platforms//cpu:aarch64"],
    deps = [":ggml"],
)

swift_interop_hint(
    name = "whisper_swift",
    module_name = "CWhisper",
)
