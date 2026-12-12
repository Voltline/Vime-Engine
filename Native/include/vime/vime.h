#ifndef VIME_ENGINE_H
#define VIME_ENGINE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define VIME_ABI_VERSION 1
enum { VIME_ZH = 1, VIME_JA = 2 };
typedef int32_t vime_status;
enum {
    VIME_OK = 0, VIME_INVALID_ARGUMENT = 1, VIME_BAD_DICTIONARY = 2,
    VIME_INVALID_INPUT = 3, VIME_OUT_OF_RANGE = 4, VIME_STALE = 5,
    VIME_NO_MEMORY = 6
};

typedef struct vime_dictionary vime_dictionary;
typedef struct vime_session vime_session;

/* Strings are borrowed NUL-terminated UTF-8, valid until the next successful
   mutation of this session or its destruction. Counts are Unicode scalars.
   Each session has one serial owner. Independent sessions may share a dictionary. */
typedef struct {
    const char *text;
    const char *reading;
    uint32_t consumed;
    uint32_t cost;
    uint64_t revision;
    uint32_t index;
} vime_candidate;

uint32_t vime_abi_version(void);
/* The input bytes can be released after open. Sessions retain the dictionary. */
vime_status vime_dictionary_open(const uint8_t *bytes, size_t size, vime_dictionary **out);
void vime_dictionary_close(vime_dictionary *dictionary);
vime_status vime_session_create(const vime_dictionary *dictionary, uint32_t language,
                                vime_session **out);
void vime_session_destroy(vime_session *session);

void vime_reset(vime_session *session);
const char *vime_preedit(const vime_session *session);
/* Append a nonempty UTF-8 span atomically. Backspace edits only the preedit. */
vime_status vime_type(vime_session *session, const char *keys, size_t length);
vime_status vime_backspace(vime_session *session);
/* Restrict to an exact prefix. Zero restores all lengths. Typing clears it. */
vime_status vime_set_range(vime_session *session, uint32_t count);
uint32_t vime_candidate_count(const vime_session *session);
vime_status vime_candidate_at(const vime_session *session, uint32_t index, vime_candidate *out);
/* Submit the revision and index together. On success insert *commit once and
   replace the marked text with vime_preedit(). On failure *commit is NULL. */
vime_status vime_select(vime_session *session, uint64_t revision, uint32_t index,
                        const char **commit);

#ifdef __cplusplus
}
#endif
#endif
