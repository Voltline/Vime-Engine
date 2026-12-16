#ifndef VIME_ABI_H
#define VIME_ABI_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif

/* V1. Sessions run on the host's main thread with a running main queue.
   Handles are process-local. Close each once. Zero means open failed.
   The host must provide the usual dictionaries and resource bundle. */
enum { VIME1_ZH = 1, VIME1_JA, VIME1_KO, VIME1_EN };
enum { VIME1_OK = 0, VIME1_INVALID = -1, VIME1_STALE = -2, VIME1_UNHANDLED = -3,
       VIME1_BUSY = -4, VIME1_WRONG_THREAD = -5 };
enum { VIME1_TYPE = 1, VIME1_BACKSPACE, VIME1_SPACE, VIME1_ENTER, VIME1_CONFIRM,
       VIME1_LITERAL, VIME1_SELECT, VIME1_SYLLABLE, VIME1_CARET, VIME1_RESET };
uint32_t vime_v1_version(void);
uint64_t vime_v1_open(int32_t language);
int32_t vime_v1_close(uint64_t session);

/* Text is length-delimited UTF-8, required only for TYPE, LITERAL and SYLLABLE.
   For CARET, value is a UTF-16 offset in preedit. SELECT requires the index
   and revision from the same session's last frame. Stale selections do nothing. */
int32_t vime_v1_send(uint64_t session, int32_t command, const char *text,
                     size_t length, int64_t value, uint64_t revision);

enum { VIME1_PREEDIT = 1, VIME1_CANDIDATE, VIME1_INSERT, VIME1_DELETE,
       VIME1_RETURN, VIME1_PAIR_OPEN, VIME1_PAIR_CLOSE, VIME1_MOVE,
       VIME1_CLEAR_LINE, VIME1_UNDO_LINE };
/* Callback bytes are valid only for this call. No re-entry on this session.
   Edits in order, then one preedit and up to 60 strip candidates.
   MOVE: x/y. PREEDIT: UTF-16 selection start/length.
   CANDIDATE: index/consumed input count. A pair is one edit in two records. */
typedef void (*vime_v1_visit)(void *context, int32_t kind, const char *text,
                              size_t length, int64_t a, int64_t b);
typedef struct {
    uint64_t revision;
    uint64_t receipt;
    int32_t composing;
    int32_t candidates_current;
} vime_v1_frame;
/* Read after sending and when the revision changes asynchronously. Each read
   repeats unacknowledged edits. Apply once, then acknowledge the receipt
   before sending more keys. A zero receipt requires no acknowledgement. */
uint64_t vime_v1_revision(uint64_t session);
int32_t vime_v1_read(uint64_t session, vime_v1_frame *out, vime_v1_visit visit, void *context);
int32_t vime_v1_ack(uint64_t session, uint64_t receipt, int32_t applied);
#ifdef __ANDROID__
/* Android's process-wide keyboard host owns its sessions and applies its own
   edit/learning policy. Do not open a second session for the same input.
   Paths and control names are NUL-terminated ASCII. All user text and JSON
   replies use UTF-16 code units. Pointers are borrowed for the call only.
   The update listener lives until replaced. Replies run synchronously.
   Use the main looper except for the existing independent store queries. */
typedef void (*vime_v1_reply)(void *context, const uint16_t *state, size_t length);
int32_t vime_v1_host_start(const char *data, const char *resources, const char *cache,
                           vime_v1_reply update);
enum { VIME1_MODE = 100, VIME1_START_INPUT, VIME1_HOST_CHANGED, VIME1_LEFT_CONTEXT,
       VIME1_KANA, VIME1_KANA_MODIFIER, VIME1_KANA_PUNCTUATION, VIME1_CONTROL };
/* MODE: language/layout. KANA: key/flick. SELECT: strip index.
   CONTROL: named extension with optional number and text. */
int32_t vime_v1_host_send(int32_t command, int32_t value, int32_t extra, const char *name,
                          const uint16_t *text, size_t length, vime_v1_reply reply, void *context);
#endif
#ifdef __cplusplus
}
#endif
#endif
