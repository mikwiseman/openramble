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
    src/ore_addon.c
    src/ore_backend.c
    src/ore_cleaner.c
    src/ore_cpu.c
    src/ore_decoder.c
    src/ore_dsp.c
    src/ore_ear.c
    src/ore_ear_lock.c
    src/ore_ear_vocab.c
    src/ore_encoder.c
    src/ore_eyes.c
    src/ore_eyes_cache.c
    src/ore_eyes_generic.c
    src/ore_eyes_i8mm.c
    src/ore_eyes_neon.c
    src/ore_eyes_sme2.c
    src/ore_eyes_x86.c
    src/ore_kernels_eyes_x86.c
    src/ore_gguf.c
    src/ore_guard.c
    src/ore_heads.c
    src/ore_hints.c
    src/ore_kernels_generic.c
    src/ore_kernels_neon.c
    src/ore_kernels_avx2.c
    src/ore_kernels_sse.c
    src/ore_lips.c
    src/ore_lid.c
    src/ore_lm.c
    src/ore_longform.c
    src/ore_mel.c
    src/ore_mine.c
    src/ore_mics.c
    src/ore_model.c
    src/ore_manner.c
    src/ore_mouth_cut.c
    src/ore_mouth_track_anchor_klt.c
    src/ore_mouth_track_iclk.c
    src/ore_mouth_track_klt.c
    src/ore_mouth_track_zncc.c
    src/ore_mouth_tracker.c
    src/ore_place.c
    src/ore_scribe.c
    src/ore_scribe_mouth.c
    src/ore_seat.c
    src/ore_second_stream.c
    src/ore_speaker.c
    src/ore_stream.c
    src/ore_kernels_sync.c
    src/ore_sync.c
    src/ore_sync_offset.c
    src/ore_team.c
    src/ore_threads.c
    src/ore_tone.c
    src/ore_tracks.c
    src/ore_trie.c
    src/ore_whisper_owner.c
    src/ore_keeper.c)

if(APPLE AND (CMAKE_SYSTEM_PROCESSOR MATCHES "^(arm64|aarch64)$" OR CMAKE_OSX_ARCHITECTURES MATCHES "arm64"))
    option(ORE_METAL "Enable Apple Silicon Metal backend" ON)
else()
    option(ORE_METAL "Enable Apple Silicon Metal backend" OFF)
endif()

if(ORE_METAL)
    enable_language(OBJC)
    list(APPEND ORE_SOURCES src/ore_metal_core.m src/ore_metal.m src/ore_ear_metal.m src/ore_lips_metal.m src/ore_scribe_metal.m src/ore_cleaner_metal.m src/ore_speaker_metal.m)
    set_source_files_properties(src/ore_metal_core.m src/ore_metal.m src/ore_ear_metal.m src/ore_lips_metal.m src/ore_scribe_metal.m src/ore_cleaner_metal.m src/ore_speaker_metal.m PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
endif()

add_library(ore STATIC ${ORE_SOURCES})
target_include_directories(ore PUBLIC include)
if(NOT ORE_METAL)
    target_compile_definitions(ore PRIVATE ORE_NO_METAL)
endif()
if(ORE_METAL)
    target_link_libraries(ore PUBLIC "-framework Metal" "-framework Foundation")
endif()
if(APPLE AND NOT IOS)
    target_link_libraries(ore PUBLIC "-framework Accelerate")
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
    if(APPLE AND NOT IOS)
        target_link_libraries(ore_shared PUBLIC "-framework Accelerate")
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
add_executable(mics-join tools/mics_join.c)
target_link_libraries(mics-join PRIVATE ore)
if(NOT MSVC)
    target_compile_options(mics-join PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(mics-join PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
if(UNIX)
    add_executable(second-bench tools/second_bench.c)
    target_link_libraries(second-bench PRIVATE ore)
    if(NOT ORE_METAL)
        target_compile_definitions(second-bench PRIVATE ORE_NO_METAL)
    endif()
    if(NOT APPLE)
        target_compile_definitions(second-bench PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
    endif()
    if(NOT MSVC)
        target_compile_options(second-bench PRIVATE -Wall -Wextra -ffp-contract=off)
    endif()
    add_executable(addon-bench tools/addon_bench.c)
    target_link_libraries(addon-bench PRIVATE ore)
    if(NOT ORE_METAL)
        target_compile_definitions(addon-bench PRIVATE ORE_NO_METAL)
    endif()
    if(NOT APPLE)
        target_compile_definitions(addon-bench PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
    endif()
    if(NOT MSVC)
        target_compile_options(addon-bench PRIVATE -Wall -Wextra -ffp-contract=off)
    endif()
endif()
if(UNIX)
    # Several models on one take: waiting, memory and, on a Mac, energy.
    add_executable(team-bench tools/team_bench.c)
    target_link_libraries(team-bench PRIVATE ore)
    if(APPLE)
        target_link_libraries(team-bench PRIVATE "-framework CoreFoundation")
    else()
        target_compile_definitions(team-bench PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
    endif()

    # The wait for the English model to weigh the sentences of a whisper.
    add_executable(judge-bench tools/judge_bench.c)
    target_link_libraries(judge-bench PRIVATE ore)
    if(NOT APPLE)
        target_compile_definitions(judge-bench PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
    endif()
    if(NOT MSVC)
        target_compile_options(judge-bench PRIVATE -Wall -Wextra -ffp-contract=off)
    endif()

    # Four-network synthetic chain benchmark (made-up weights & made-up sound).
    add_executable(chain-bench tools/chain_bench.c)
    target_link_libraries(chain-bench PRIVATE ore)
    if(NOT ORE_METAL)
        target_compile_definitions(chain-bench PRIVATE ORE_NO_METAL)
    endif()
    if(NOT APPLE)
        target_compile_definitions(chain-bench PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
    endif()
    if(NOT MSVC)
        target_compile_options(chain-bench PRIVATE -Wall -Wextra -ffp-contract=off)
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

add_executable(test_ear tests/test_ear.c)
target_link_libraries(test_ear PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_ear PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_ear PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_ear PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_ear COMMAND test_ear ${CMAKE_CURRENT_BINARY_DIR}/ear_selftest.gguf)

add_executable(test_hints tests/test_hints.c)
target_link_libraries(test_hints PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_hints PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_hints PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_hints PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_hints COMMAND test_hints ${CMAKE_CURRENT_BINARY_DIR}/hints_selftest)

add_executable(test_mine tests/test_mine.c)
target_link_libraries(test_mine PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_mine PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_mine PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_mine PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_mine COMMAND test_mine ${CMAKE_CURRENT_BINARY_DIR}/mine_selftest)

add_executable(test_lips tests/test_lips.c)
target_link_libraries(test_lips PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_lips PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_lips PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_lips PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_lips COMMAND test_lips ${CMAKE_CURRENT_BINARY_DIR}/lips_selftest.gguf)

add_executable(test_scribe tests/test_scribe.c)
target_link_libraries(test_scribe PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_scribe PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_scribe PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_scribe PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_scribe COMMAND test_scribe ${CMAKE_CURRENT_BINARY_DIR}/scribe_selftest.gguf)

add_executable(test_scribe_logprobs tests/test_scribe_logprobs.c)
target_link_libraries(test_scribe_logprobs PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_scribe_logprobs PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_scribe_logprobs PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_scribe_logprobs PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_scribe_logprobs COMMAND test_scribe_logprobs ${CMAKE_CURRENT_BINARY_DIR}/scribe_logprobs_selftest.gguf)

add_executable(test_second_stream tests/test_second_stream.c)
target_link_libraries(test_second_stream PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_second_stream PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_second_stream PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_second_stream PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_second_stream COMMAND test_second_stream ${CMAKE_CURRENT_BINARY_DIR}/stream_ear.gguf ${CMAKE_CURRENT_BINARY_DIR}/stream_scribe.gguf)

add_executable(test_sync tests/test_sync.c)
target_link_libraries(test_sync PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_sync PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_sync PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_sync COMMAND test_sync ${CMAKE_CURRENT_BINARY_DIR}/sync_selftest.bin)

add_executable(test_sync_offset tests/test_sync_offset.c)
target_link_libraries(test_sync_offset PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_sync_offset PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_sync_offset PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_sync_offset COMMAND test_sync_offset ${CMAKE_CURRENT_BINARY_DIR}/sync_offset_selftest.orso)

add_executable(test_eyes tests/test_eyes.c)
target_link_libraries(test_eyes PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_eyes PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_eyes PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_eyes PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_eyes COMMAND test_eyes ${CMAKE_CURRENT_BINARY_DIR}/eyes_selftest)

add_executable(test_guard tests/test_guard.c)
target_link_libraries(test_guard PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_guard PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_guard PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_guard COMMAND test_guard)

add_executable(test_team tests/test_team.c)
target_link_libraries(test_team PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_team PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_team PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_team PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_team COMMAND test_team ${CMAKE_CURRENT_BINARY_DIR}/team_voice.gguf ${CMAKE_CURRENT_BINARY_DIR}/team_scribe.gguf ${CMAKE_CURRENT_BINARY_DIR}/team_ear.gguf)

add_executable(test_tone tests/test_tone.c)
target_link_libraries(test_tone PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_tone PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_tone PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_tone COMMAND test_tone)

add_executable(test_manner tests/test_manner.c)
target_link_libraries(test_manner PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_manner PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_manner PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_manner COMMAND test_manner)

add_executable(test_mics tests/test_mics.c)
target_link_libraries(test_mics PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_mics PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_mics PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_mics COMMAND test_mics)

add_executable(test_mics_live tests/test_mics_live.c)
target_link_libraries(test_mics_live PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_mics_live PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_mics_live PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_mics_live COMMAND test_mics_live)

add_executable(test_mics_live_steer tests/test_mics_live_steer.c)
target_link_libraries(test_mics_live_steer PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_mics_live_steer PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_mics_live_steer PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_mics_live_steer COMMAND test_mics_live_steer)

add_executable(test_mics_prior tests/test_mics_prior.c)
target_link_libraries(test_mics_prior PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_mics_prior PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_mics_prior PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_mics_prior COMMAND test_mics_prior)

add_executable(test_cleaner tests/test_cleaner.c)
target_link_libraries(test_cleaner PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_cleaner PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_cleaner PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_cleaner COMMAND test_cleaner ${CMAKE_CURRENT_BINARY_DIR}/cleaner_selftest.bin)

if(UNIX)
    add_test(NAME chain_bench COMMAND chain-bench --threads 4 --dir ${CMAKE_CURRENT_BINARY_DIR})
    set_tests_properties(chain_bench PROPERTIES RUN_SERIAL TRUE)
endif()

add_executable(test_addon tests/test_addon.c)
target_link_libraries(test_addon PRIVATE ore)
if(NOT ORE_METAL)
    target_compile_definitions(test_addon PRIVATE ORE_NO_METAL)
endif()
if(NOT MSVC)
    target_compile_options(test_addon PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_addon PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_addon COMMAND test_addon ${CMAKE_CURRENT_BINARY_DIR}/addon_selftest)

add_executable(test_tracks tests/test_tracks.c)
target_link_libraries(test_tracks PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_tracks PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_tracks PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_tracks COMMAND test_tracks)

add_executable(test_speaker_step_marks tests/test_speaker_step_marks.c)
target_link_libraries(test_speaker_step_marks PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_speaker_step_marks PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_speaker_step_marks PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_speaker_step_marks COMMAND test_speaker_step_marks)

add_executable(test_seat tests/test_seat.c)
target_link_libraries(test_seat PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_seat PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_seat PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_seat COMMAND test_seat)

add_executable(test_place tests/test_place.c)
target_include_directories(test_place PRIVATE src)
target_link_libraries(test_place PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_place PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_place PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()
add_test(NAME test_place COMMAND test_place)

add_executable(test_whisper_owner tests/test_whisper_owner.c)
target_include_directories(test_whisper_owner PRIVATE src)
target_link_libraries(test_whisper_owner PRIVATE ore)
if(NOT MSVC)
    target_compile_options(test_whisper_owner PRIVATE -Wall -Wextra -ffp-contract=off)
endif()
if(UNIX AND NOT APPLE)
    target_compile_definitions(test_whisper_owner PRIVATE _POSIX_C_SOURCE=200809L _DEFAULT_SOURCE)
endif()

# The small network that aims three microphones, held against the answers of its lesson.
# The weights come with the app and lie in the repository only once they are public.
set(ORE_KEEPER_WEIGHTS ${CMAKE_CURRENT_SOURCE_DIR}/../Packages/LocalASR/Sources/LocalASR/Resources/aim-at-me.bin)
add_executable(test_keeper tests/test_keeper.c)
target_link_libraries(test_keeper PRIVATE ore)
if(EXISTS ${ORE_KEEPER_WEIGHTS})
    add_test(NAME test_keeper COMMAND test_keeper ${ORE_KEEPER_WEIGHTS})
endif()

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

add_executable(test_keeper_inputs tests/test_keeper_inputs.c)
target_link_libraries(test_keeper_inputs PRIVATE ore)
add_test(NAME test_keeper_inputs COMMAND test_keeper_inputs ${CMAKE_CURRENT_BINARY_DIR}/keeper_test.bin)
