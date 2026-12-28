// ore_vulkan.h - the encoder on a graphics card, for Windows and Linux.
//
// Compiled only with ORE_VULKAN. The engine loads no code by itself: the
// program that uses it opens the system's Vulkan library and hands over the one
// function every other is found with (ore_graphics_attach in ore.h). Without
// that call, or without a card that can hold the model, everything runs on the
// processor as before.
#ifndef ORE_VULKAN_H
#define ORE_VULKAN_H

#if defined(ORE_VULKAN)
#define ORE_HAS_VULKAN 1
#else
#define ORE_HAS_VULKAN 0
#endif

#if ORE_HAS_VULKAN

struct ore_model;
struct ore_session;

typedef struct ore_vk_model   ore_vk_model;
typedef struct ore_vk_session ore_vk_session;

// True once a card has been handed over that can run the encoder.
int ore_vk_available(void);
// The card's own name, or "" without one.
const char * ore_vk_device_name(void);

// The model's weights in the card's memory, made at the first call. NULL when
// the card can't hold them; the model remembers that and stays on the processor.
ore_vk_model * ore_vk_model_get(const struct ore_model * m);
void           ore_vk_model_destroy(ore_vk_model * vm);

ore_vk_session * ore_vk_session_create(const struct ore_model * m, ore_vk_model * vm);
void             ore_vk_session_destroy(ore_vk_session * vs);
// Gives back the memory of one session's activations.
void ore_vk_session_trim(ore_vk_session * vs);

// The front and all blocks on the card. Like ore_metal_encode: 1 on success
// with *enc_out pointing at [*T_out][d_model] floats owned by the session, 0
// when aborted or out of memory, -1 when the card failed and the processor
// has to do this clip.
int ore_vk_encode(struct ore_session * s, const float * mel, int T_mel, int n_samples, const float ** enc_out,
                  int * T_out);

#endif  // ORE_HAS_VULKAN
#endif  // ORE_VULKAN_H
