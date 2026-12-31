/*
 * Optional data-only effects. The caller verifies the package, decodes the
 * embedded PNG once and supplies a monotonic clock. No files, platform
 * handles, candidate strings or graphics calls cross this interface.
 */
#ifndef NOVA_FX_H_
#define NOVA_FX_H_

#include <stddef.h>
#include <stdint.h>
#include "nova_ui.h"

#ifdef __cplusplus
extern "C" {
#endif

#define NOVA_FX_VERSION 1
#define NOVA_FX_FOCUS_VERSION 1
#define NOVA_FX_LAYOUT_VERSION 1
#define NOVA_FX_TARGET_VERSION 1
#define NOVA_FX_MAX_BYTES (4u * 1024u * 1024u)
#define NOVA_FX_MAX_EDGE 4096
#define NOVA_FX_MAX_PIXELS 4194304
#define NOVA_FX_MAX_FRAMES 2048

typedef enum {
  NOVA_FX_BACKGROUND = 0, /* fill the content panel, optional aspect-preserving crop */
  NOVA_FX_LEFT,           /* dock outside the text, fit to the panel height */
  NOVA_FX_RIGHT,
  NOVA_FX_STAMP,          /* replay on the newly selected box */
  NOVA_FX_GLIDE,          /* stretch towards the selected box */
  NOVA_FX_FLIGHT          /* sprite follows the top corner along an arc */
} NovaFxAnchor;

/* Optional target selector. The anchor still determines the attachment,
 * playback and movement. Never substitute the whole panel for a missing list. */
typedef enum {
  NOVA_FX_TARGET_DEFAULT = 0,
  NOVA_FX_TARGET_MAIN_ROW,
  NOVA_FX_TARGET_CANDIDATE_LIST,
  NOVA_FX_TARGET_CURRENT
} NovaFxTarget;

typedef struct NovaFx NovaFx;
typedef struct {
  int anchor, frame_count, png_offset, png_width, png_height;
} NovaFxInfo;

typedef struct {
  NovaUIRect panel;
  uint64_t elapsed_ms; /* time since this panel became visible */
  uint64_t quiet_ms;   /* time since last input activity, no actual keystrokes */
} NovaFxScene;

typedef struct {
  NovaUIRect src; /* atlas pixels */
  NovaUIRect dst; /* logical units relative to the layout origin */
  uint32_t next_ms; /* zero = no animation wake-up needed */
} NovaFxFrame;

/* Does not keep bytes. The PNG starts at info.png_offset and runs to EOF.
 * This is a structural preflight. Hosts must still check the PNG decoder's
 * result and exact pixel dimensions before painting. */
NovaFx* nova_fx_open(const uint8_t* bytes, size_t size, NovaFxInfo* info);
void nova_fx_free(NovaFx* fx);
NovaFxTarget nova_fx_target(const NovaFx* fx);
/* Direction-aware sampling for beta.15+ hosts. Pass panel_rect by default,
 * main_row_rect or candidate_list_rect for an explicitly targeted background.
 * Skip absent regions. Fixed-height and viewport crops apply in all cases. */
int nova_fx_sample_layout(const NovaFx* fx, const NovaFxScene* scene, int upward, NovaFxFrame* out);
/* Legacy whole-panel sampler, kept for beta.14 callers. */
int nova_fx_sample(const NovaFx* fx, const NovaFxScene* scene, NovaFxFrame* out);

/* One zero-initialized state per view, separate from the immutable asset.
 * Clear on hide or replacement. No focus returns 0 and clears the state.
 * For TARGET_CURRENT use nova_ui_layout_current_rect instead of the focus
 * box. Keep scene.panel equal to panel_rect for all focus effects.
 * reduced_motion selects the resting pose without a timer. */
typedef struct {
  NovaUIRect from, to;
  uint64_t changed_ms, last_ms;
  int active;
} NovaFxFocus;
int nova_fx_focus_sample(const NovaFx* fx, NovaFxFocus* state, const NovaFxScene* scene,
                         const NovaUIRect* focus, int reduced_motion, NovaFxFrame* out);

#ifdef __cplusplus
}
#endif
#endif
