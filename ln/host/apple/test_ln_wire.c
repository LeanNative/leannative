/* Standalone C11 verification test for LNWire.c against Lean golden wire files:
 *   - golden/ui.wire-format.txt (all 29 UI kinds: decode, re-encode byte-for-byte, FNV-1a+mix hash)
 *   - golden/render.patch-format.txt (all 7 Patch tags + batch: decode, re-encode byte-for-byte)
 *   - Canonical LEB128 9-byte cap, non-canonical varints, UTF-8 rejection, Event roundtrip,
 *     and C-side patch application (`ln_apply_patches`).
 */
#include "LNWire.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static bool hex_decode(const char *hex, uint8_t **out, size_t *out_len) {
    size_t slen = strlen(hex);
    if (slen % 2 != 0) return false;
    size_t n = slen / 2;
    uint8_t *buf = (uint8_t *)malloc(n ? n : 1);
    if (!buf) return false;
    for (size_t i = 0; i < n; i++) {
        int hi = hex_val(hex[2 * i]);
        int lo = hex_val(hex[2 * i + 1]);
        if (hi < 0 || lo < 0) { free(buf); return false; }
        buf[i] = (uint8_t)((hi << 4) | lo);
    }
    *out = buf;
    *out_len = n;
    return true;
}

#define CHECK(cond, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); \
        fprintf(stderr, __VA_ARGS__); \
        fprintf(stderr, "\n"); \
        return 1; \
    } \
} while (0)

static int check_ui_golden(const char *path) {
    FILE *f = fopen(path, "r");
    CHECK(f != NULL, "cannot open %s", path);
    char line[4096];
    int count = 0;
    while (fgets(line, sizeof(line), f)) {
        char name[64], hex[2048];
        unsigned kind_no = 0;
        uint64_t expected_hash = 0;
        if (sscanf(line, "%63s %u %2047s %" SCNu64, name, &kind_no, hex, &expected_hash) != 4) {
            continue;
        }
        uint8_t *bytes = NULL;
        size_t len = 0;
        CHECK(hex_decode(hex, &bytes, &len), "bad hex for %s", name);

        LNNode *node = NULL;
        CHECK(ln_wire_decode(bytes, len, &node), "ln_wire_decode failed for %s (kind %u)", name, kind_no);
        CHECK((unsigned)node->kind == kind_no, "kind mismatch for %s: got %u want %u", name, node->kind, kind_no);

        LNBuf re;
        ln_buf_init(&re);
        CHECK(ln_wire_encode(node, &re), "ln_wire_encode failed for %s", name);
        CHECK(re.len == len && memcmp(re.data, bytes, len) == 0,
              "byte mismatch on re-encode for %s (got %zu bytes, want %zu)", name, re.len, len);

        uint64_t h = ln_wire_hash(node);
        CHECK(h == expected_hash, "hash mismatch for %s: got %" PRIu64 " want %" PRIu64, name, h, expected_hash);

        /* Reject trailing byte and truncation */
        uint8_t *extra = (uint8_t *)malloc(len + 1);
        memcpy(extra, bytes, len);
        extra[len] = 0;
        LNNode *bad = NULL;
        CHECK(!ln_wire_decode(extra, len + 1, &bad), "%s accepted trailing byte", name);
        CHECK(!ln_wire_decode(bytes, len - 1, &bad), "%s accepted truncated input", name);
        free(extra);

        ln_buf_free(&re);
        ln_node_free(node);
        free(bytes);
        count++;
    }
    fclose(f);
    CHECK(count == LN_KIND_COUNT, "expected %d UI kinds in golden, got %d", LN_KIND_COUNT, count);
    printf("test_ln_wire: %d/%d UI wire golden entries verified (decode + re-encode + hash)\n", count, LN_KIND_COUNT);
    return 0;
}

static int check_patch_golden(const char *path) {
    FILE *f = fopen(path, "r");
    CHECK(f != NULL, "cannot open %s", path);
    char line[8192];
    int singles = 0, batches = 0;
    while (fgets(line, sizeof(line), f)) {
        char name[64], hex[4096];
        unsigned tag = 0;
        if (sscanf(line, "%63s %u %4095s", name, &tag, hex) != 3) continue;
        uint8_t *bytes = NULL;
        size_t len = 0;
        CHECK(hex_decode(hex, &bytes, &len), "bad hex for patch %s", name);

        if (strcmp(name, "batch") == 0) {
            LNPatchList ps;
            CHECK(ln_patch_list_decode(bytes, len, &ps), "ln_patch_list_decode failed");
            CHECK(ps.count == 7, "expected 7 patches in batch, got %zu", ps.count);
            LNBuf re;
            ln_buf_init(&re);
            CHECK(ln_patch_list_encode(&ps, &re), "ln_patch_list_encode failed");
            CHECK(re.len == len && memcmp(re.data, bytes, len) == 0,
                  "batch re-encode mismatch: got %zu want %zu", re.len, len);
            ln_buf_free(&re);
            ln_patch_list_free(&ps);
            batches++;
        } else {
            LNPatch p;
            CHECK(ln_patch_decode(bytes, len, &p), "ln_patch_decode failed for %s (tag %u)", name, tag);
            CHECK((unsigned)p.tag == tag, "patch tag mismatch for %s: got %u want %u", name, p.tag, tag);
            LNBuf re;
            ln_buf_init(&re);
            CHECK(ln_patch_encode(&p, &re), "ln_patch_encode failed for %s", name);
            CHECK(re.len == len && memcmp(re.data, bytes, len) == 0,
                  "patch %s re-encode mismatch: got %zu want %zu", name, re.len, len);
            ln_buf_free(&re);
            ln_patch_free(&p);
            singles++;
        }
        free(bytes);
    }
    fclose(f);
    CHECK(singles == 7 && batches == 1, "expected 7 single patches and 1 batch, got %d/%d", singles, batches);
    printf("test_ln_wire: %d/7 Patch golden entries + %d batch verified byte-for-byte\n", singles, batches);
    return 0;
}

static int check_varint_and_event(void) {
    /* 9-byte cap: 2^63 - 1 succeeds in 9 bytes; 10-byte / all-0x80 fails; padded 0x80 0x00 fails */
    LNBuf b;
    ln_buf_init(&b);
    uint64_t max_ok = (1ULL << 63) - 1ULL;
    CHECK(ln_put_nat(&b, max_ok), "put 2^63-1 failed");
    CHECK(b.len == 9, "expected 9 bytes for 2^63-1, got %zu", b.len);
    size_t pos = 0;
    uint64_t v = 0;
    CHECK(ln_get_nat(b.data, b.len, &pos, &v) && pos == 9 && v == max_ok, "get 2^63-1 failed");
    ln_buf_free(&b);

    uint8_t padded[2] = { 0x80, 0x00 };
    pos = 0;
    CHECK(!ln_get_nat(padded, 2, &pos, &v), "accepted padded varint");

    uint8_t over9[10] = { 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01 };
    pos = 0;
    CHECK(!ln_get_nat(over9, 10, &pos, &v), "accepted 10-byte varint");

    uint8_t bad_utf8[3] = { 0xED, 0xA0, 0x80 }; /* UTF-16 surrogate */
    CHECK(!ln_is_valid_utf8(bad_utf8, 3), "accepted UTF-16 surrogate");
    uint8_t overlong[2] = { 0xC0, 0xAF };
    CHECK(!ln_is_valid_utf8(overlong, 2), "accepted overlong UTF-8");

    /* Event roundtrip */
    LNStep steps[2];
    steps[0].is_id = true;
    steps[0].id.data = "notes";
    steps[0].id.len = 5;
    steps[0].index = 0;
    steps[1].is_id = false;
    steps[1].id.data = NULL;
    steps[1].id.len = 0;
    steps[1].index = 2;
    uint8_t body_raw[4] = { 3, 'A', 'd', 'a' };
    LNEvent ev = { .frame = 42, .path = steps, .path_len = 2, .kind = LN_KIND_INPUT, .slot = 0,
                   .body = body_raw, .body_len = 4 };
    ln_buf_init(&b);
    CHECK(ln_event_encode(&ev, &b), "event encode failed");
    LNEvent ev2;
    CHECK(ln_event_decode(b.data, b.len, &ev2), "event decode failed");
    CHECK(ev2.frame == 42 && ev2.path_len == 2 && ev2.path[0].is_id &&
          strcmp(ev2.path[0].id.data, "notes") == 0 && !ev2.path[1].is_id &&
          ev2.path[1].index == 2 && ev2.kind == LN_KIND_INPUT && ev2.slot == 0 &&
          ev2.body_len == 4 && memcmp(ev2.body, body_raw, 4) == 0, "event roundtrip mismatch");
    ln_event_free(&ev2);
    ln_buf_free(&b);

    printf("test_ln_wire: varint 9-byte cap, UTF-8 rejection, and Event roundtrip verified\n");
    return 0;
}

static int check_apply_patches_and_cabi(void) {
    /* Build a small col [text "a", button "Go" (disabled)] via wire decode, then mutate with patches */
    uint8_t col_wire[] = {
        1,              /* version */
        1, 0, 0,        /* col, no id, default decor */
        2,              /* 2 kids */
        0, 1, 1, 't', 0, 1, 'a', 1, 0,     /* text id="t" "a" body 0 kids */
        3, 0, 0, 2, 'G', 'o', 0, 0, 0      /* button no-id "Go" plain onClick=false 0 kids */
    };
    LNNode *root = NULL;
    CHECK(ln_wire_decode(col_wire, sizeof(col_wire), &root), "decode col_wire failed");
    CHECK(root->kid_count == 2, "expected 2 kids");

    /* Patch 1: updateSlots on child 1 (enable button) */
    uint8_t slot_patch_bytes[] = { 1, 3, 1, 1, 3, 1 };
    LNPatch sp;
    CHECK(ln_patch_decode(slot_patch_bytes, sizeof(slot_patch_bytes), &sp), "decode slot patch");
    CHECK(ln_apply_patch(&sp, &root), "apply slot patch");
    CHECK(root->kids[1]->slots[0] == true, "button slot not enabled");
    ln_patch_free(&sp);

    /* Patch 2: moveChild 1 -> 0 */
    uint8_t move_bytes[] = { 1, 6, 0, 1, 0 };
    LNPatch mp;
    CHECK(ln_patch_decode(move_bytes, sizeof(move_bytes), &mp), "decode move patch");
    CHECK(ln_apply_patch(&mp, &root), "apply move patch");
    CHECK(root->kids[0]->kind == LN_KIND_BUTTON && root->kids[1]->kind == LN_KIND_TEXT, "moveChild order wrong");
    ln_patch_free(&mp);

    /* Touch moved child 1 ("t"): id-step should be "t" */
    uint64_t places[1] = { 1 };
    LNEvent ev;
    CHECK(ln_wire_touch_event(root, 9, places, 1, 0, NULL, 0, &ev), "touch failed");
    CHECK(ev.frame == 9 && ev.path_len == 1 && ev.path[0].is_id && strcmp(ev.path[0].id.data, "t") == 0,
          "touch id-path wrong");
    ln_event_free(&ev);

    /* Patch 3: removeChild 0 */
    uint8_t rem_bytes[] = { 1, 5, 0, 0 };
    LNPatch rp;
    CHECK(ln_patch_decode(rem_bytes, sizeof(rem_bytes), &rp), "decode remove patch");
    CHECK(ln_apply_patch(&rp, &root), "apply remove patch");
    CHECK(root->kid_count == 1 && root->kids[0]->kind == LN_KIND_TEXT, "removeChild failed");
    ln_patch_free(&rp);
    ln_node_free(root);

    /* StepResult reject decode */
    uint8_t rej_bytes[] = { 1, 1, 2, 7, 0 }; /* ver=1, status=reject, reason=changed(2), frame=7, 0 patches */
    LNStepResult sr;
    CHECK(ln_step_result_decode(rej_bytes, sizeof(rej_bytes), &sr), "step result reject decode failed");
    CHECK(sr.status == LN_STEP_REJECT && sr.reject_reason == LN_REJECT_CHANGED && sr.frame == 7 && sr.patches.count == 0,
          "step result reject mismatch");
    ln_step_result_free(&sr);

    /* AskList decode (1 call ask: id=0, cap=0x0101, req=Codec.alone "hi") */
    uint8_t ask_bytes[] = { 1, 1, 0, 0, 0x81, 0x02, 3, 2, 'h', 'i' };
    LNAskList al;
    CHECK(ln_ask_list_decode(ask_bytes, sizeof(ask_bytes), &al), "ask list decode failed");
    CHECK(al.count == 1 && al.items[0].tag == LN_ASK_CALL && al.items[0].id == 0 && al.items[0].cap == 0x0101,
          "ask list content mismatch");
    ln_ask_list_free(&al);

    printf("test_ln_wire: patch apply, touch event, StepResult, and AskList verified\n");
    return 0;
}

int main(int argc, char **argv) {
    const char *ui_golden = (argc > 1) ? argv[1] : "golden/ui.wire-format.txt";
    const char *patch_golden = (argc > 2) ? argv[2] : "golden/render.patch-format.txt";
    if (check_ui_golden(ui_golden) != 0) return 1;
    if (check_patch_golden(patch_golden) != 0) return 1;
    if (check_varint_and_event() != 0) return 1;
    if (check_apply_patches_and_cabi() != 0) return 1;
    return 0;
}
