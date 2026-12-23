cmake_minimum_required(VERSION 3.16)
project(ore LANGUAGES C)

# The engine is plain C with no dependencies. This file builds the static
# library and its command-line tools; the Swift package and the Rust crate
# compile the same sources directly.

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE Release)
endif()
set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

set(ORE_SOURCES
    src/ore.c
    src/ore_backend.c
    src/ore_cpu.c
    src/ore_decoder.c
    src/ore_dsp.c
    src/ore_encoder.c
    src/ore_gguf.c
    src/ore_heads.c
    src/ore_kernels_generic.c
    src/ore_kernels_neon.c
    src/ore_kernels_avx2.c
    src/ore_kernels_sse.c
    src/ore_lm.c
    src/ore_longform.c
    src/ore_mel.c
    src/ore_model.c
    src/ore_speaker.c
    src/ore_stream.c
    src/ore_threads.c
    src/ore_trie.c)

if(APPLE AND (CMAKE_SYSTEM_PROCESSOR MATCHES "^(arm64|aarch64)$" OR CMAKE_OSX_ARCHITECTURES MATCHES "arm64"))
    option(ORE_METAL "Enable Apple Silicon Metal backend" ON)
else()
    option(ORE_METAL "Enable Apple Silicon Metal backend" OFF)
endif()

if(ORE_METAL)
    enable_language(OBJC)
    list(APPEND ORE_SOURCES src/ore_metal.m)
    set_source_files_properties(src/ore_metal.m PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
endif()

# Graphics cards on Windows and Linux, and MoltenVK on a Mac. Needs the Vulkan
# headers to build and nothing to run: the program hands the engine the way
# into the system's Vulkan library (ore_graphics_attach).
option(ORE_VULKAN "Enable the Vulkan backend" OFF)
list(APPEND ORE_SOURCES src/ore_vulkan.c)

add_library(ore STATIC ${ORE_SOURCES})
if(ORE_VULKAN)
    find_path(ORE_VULKAN_INCLUDE vulkan/vulkan_core.h HINTS $ENV{VULKAN_SDK}/include REQUIRED)
    target_compile_definitions(ore PRIVATE ORE_VULKAN)
    target_include_directories(ore PRIVATE ${ORE_VULKAN_INCLUDE})
endif()
target_include_directories(ore PUBLIC include)
if(NOT ORE_METAL)
    target_compile_definitions(ore PRIVATE ORE_NO_METAL)
endif()
if(ORE_METAL)
    target_link_libraries(ore PUBLIC "-framework Metal" "-framework Foundation")
endif()
if(MSVC)
    target_compile_options(ore PRIVATE /W3 /fp:precise)
    # Every other compiler takes the instruction set from a function
    # attribute; MSVC takes it per file.
    set_source_files_properties(src/ore_kernels_avx2.c PROPERTIES COMPILE_OPTIONS "/arch:AVX2")
else()
    # No contraction: the code names its fused multiply-adds itself.
    target_compile_options(ore PRIVATE -Wall -Wextra -ffp-contract=off)
    # The baseline is named. Left to the compiler it is whatever the
    # distribution chose, and Ubuntu 26.04's compiler assumes AVX. A Mac keeps
    # Apple's own baseline, which every Intel Mac meets.
    if(NOT APPLE AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
        target_compile_options(ore PRIVATE -march=x86-64)
    endif()
    if(NOT APPLE)
        target_compile_definitions(ore PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
    endif()
endif()
find_package(Threads REQUIRED)
target_link_libraries(ore PUBLIC Threads::Threads)
if(UNIX AND NOT APPLE)
    target_link_libraries(ore PUBLIC m)
endif()

# Optional shared library (`libore.so` / `libore.dylib`) for Python ctypes / FFI
# (e.g., bit-exact `ore_speaker_build_fddt` during PyTorch training). Disabled by
# default so static builds and symbol-surface checks remain completely unchanged.
option(ORE_BUILD_SHARED "Build shared libore for Python ctypes / FFI" OFF)
if(ORE_BUILD_SHARED)
    add_library(ore_shared SHARED ${ORE_SOURCES})
    set_target_properties(ore_shared PROPERTIES OUTPUT_NAME ore)
    target_include_directories(ore_shared PUBLIC include)
    if(NOT ORE_METAL)
        target_compile_definitions(ore_shared PRIVATE ORE_NO_METAL)
    endif()
    if(ORE_METAL)
        target_link_libraries(ore_shared PUBLIC "-framework Metal" "-framework Foundation")
    endif()
    if(MSVC)
        target_compile_options(ore_shared PRIVATE /W3 /fp:precise)
    else()
        target_compile_options(ore_shared PRIVATE -Wall -Wextra -ffp-contract=off)
        if(NOT APPLE AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
            target_compile_options(ore_shared PRIVATE -march=x86-64)
        endif()
        if(NOT APPLE)
            target_compile_definitions(ore_shared PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
        endif()
    endif()
    target_link_libraries(ore_shared PUBLIC Threads::Threads)
    if(UNIX AND NOT APPLE)
        target_link_libraries(ore_shared PUBLIC m)
    endif()
endif()

add_executable(kbench tools/kbench.c)
target_link_libraries(kbench PRIVATE ore)
add_executable(ore-cli tools/ore_cli.c)
target_link_libraries(ore-cli PRIVATE ore)
if(ORE_VULKAN)
    target_compile_definitions(ore-cli PRIVATE ORE_VULKAN)
    target_link_libraries(ore-cli PRIVATE ${CMAKE_DL_LIBS})
    add_executable(try-card tools/try_card.c)
    target_compile_definitions(try-card PRIVATE ORE_VULKAN)
    target_link_libraries(try-card PRIVATE ore ${CMAKE_DL_LIBS})
    if(UNIX AND NOT APPLE)
        target_compile_definitions(try-card PRIVATE _POSIX_C_SOURCE=200809L)
    endif()
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(kbench PRIVATE _POSIX_C_SOURCE=200809L)
    target_compile_definitions(ore-cli PRIVATE _POSIX_C_SOURCE=200809L)
endif()

# A check of every part that needs no model file: `ctest`, or run it directly.
enable_testing()
add_executable(selftest tests/selftest.c)
target_link_libraries(selftest PRIVATE ore)
if(UNIX AND NOT APPLE)
    target_compile_definitions(selftest PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME selftest COMMAND selftest ${CMAKE_CURRENT_BINARY_DIR}/selftest.gguf)

add_executable(test_speaker_multi tests/test_speaker_multi.c)
target_link_libraries(test_speaker_multi PRIVATE ore)
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_speaker_multi PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_speaker_multi COMMAND test_speaker_multi)

add_executable(test_roadmap_engine tests/test_roadmap_engine.c)
target_link_libraries(test_roadmap_engine PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_roadmap_engine PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_roadmap_engine PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_roadmap_engine COMMAND test_roadmap_engine ${CMAKE_CURRENT_BINARY_DIR}/roadmap_selftest.gguf)

# Comparison tools need an installed transcribe.cpp (cmake --install with
# TRANSCRIBE_INSTALL=ON); they are not part of the library.
set(ORE_TCPP_PREFIX "" CACHE PATH "Install prefix of transcribe.cpp for the comparison tools")
if(ORE_TCPP_PREFIX)
    enable_language(CXX)  # transcribe.cpp is C++; the engine itself needs no C++ compiler
    function(ore_link_tcpp target)
        target_include_directories(${target} PRIVATE ${ORE_TCPP_PREFIX}/include)
        # The header marks its functions as DLL imports on Windows unless told
        # the library is a static archive.
        target_compile_definitions(${target} PRIVATE TRANSCRIBE_STATIC)
        target_link_directories(${target} PRIVATE ${ORE_TCPP_PREFIX}/lib ${ORE_TCPP_PREFIX}/lib64)
        target_link_libraries(${target} PRIVATE transcribe ggml ggml-cpu ggml-base Threads::Threads)
        if(APPLE)
            target_link_libraries(${target} PRIVATE "-framework Accelerate")
        elseif(UNIX)
            target_link_libraries(${target} PRIVATE m ${CMAKE_DL_LIBS})
        endif()
        set_target_properties(${target} PROPERTIES LINKER_LANGUAGE CXX)
        if(UNIX AND NOT APPLE)
            target_compile_definitions(${target} PRIVATE _POSIX_C_SOURCE=200809L)
        endif()
    endfunction()

    add_executable(tcpp-probe tools/tcpp_probe.c)
    ore_link_tcpp(tcpp-probe)

    add_executable(kbench-ggml tools/kbench.c)
    target_compile_definitions(kbench-ggml PRIVATE ORE_BENCH_GGML)
    target_link_libraries(kbench-ggml PRIVATE ore)
    ore_link_tcpp(kbench-ggml)
endif()
