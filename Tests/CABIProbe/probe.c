#include "CABIProbe.h"
#include "VimeABI.h"
#include <string.h>
#define CHECK(test) do { if (!(test)) return __LINE__; } while (0)
typedef struct { int inserts, marks; uint64_t session; int nested; } counts;
static void visit(void *ctx, int32_t kind, const char *text, size_t n, int64_t a, int64_t b) {
    counts *c = ctx;
    if (kind == VIME1_INSERT && n == 5 && !memcmp(text,"a🙂",5)) c->inserts++;
    if (kind == VIME1_PREEDIT && a == 0 && b == 0) c->marks++;
    c->nested = vime_v1_close(c->session);
}
int vime_probe(void) {
    CHECK(vime_v1_version() == 1 && !vime_v1_open(99));
    uint64_t h = vime_v1_open(VIME1_EN);
    CHECK(h);
    counts c = {0,0,h,0};
    vime_v1_frame frame = {0};
    uint64_t start = vime_v1_revision(h);
    CHECK(start && vime_v1_send(h,VIME1_TYPE,"\xff",1,0,0) == VIME1_INVALID);
    CHECK(vime_v1_revision(h) == start);
    CHECK(vime_v1_send(h,VIME1_TYPE,"a🙂",5,0,0) == VIME1_OK);
    CHECK(vime_v1_read(h,&frame,visit,&c) == VIME1_OK);
    CHECK(c.inserts == 1 && c.marks == 1 && c.nested == VIME1_BUSY);
    CHECK(frame.revision != start && frame.receipt);
    CHECK(vime_v1_send(h,VIME1_BACKSPACE,NULL,0,0,0) == VIME1_BUSY);
    CHECK(vime_v1_ack(h,frame.receipt,1) == VIME1_OK);
    CHECK(vime_v1_ack(h,frame.receipt,1) == VIME1_STALE);
    CHECK(vime_v1_read(h,&frame,visit,&c) == VIME1_OK && !frame.receipt && c.inserts == 1);
    CHECK(vime_v1_send(h,VIME1_SELECT,NULL,0,0,start) == VIME1_STALE);
    CHECK(vime_v1_send(h,VIME1_CARET,NULL,0,1,0) == VIME1_UNHANDLED);
    CHECK(vime_v1_close(h) == VIME1_OK && !vime_v1_revision(h));
    CHECK(vime_v1_close(h) == VIME1_INVALID);
    return 0;
}
