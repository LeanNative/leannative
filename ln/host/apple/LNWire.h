#ifndef LN_WIRE_H
#define LN_WIRE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Canonical wire constants matching LN/Core/Codec.lean, LN/Core/Wire.lean, LN/Render/Wire.lean */
#define LN_WIRE_VERSION       1u
#define LN_PATCH_WIRE_VERSION 1u
#define LN_MAX_VARINT_BYTES   9u
#define LN_MAX_VARINT         (1ULL << 63)
#define LN_MAX_DEPTH          256u
#define LN_MAX_SLOTS          2u

/* UI.Kind enum values matching LN/UI.lean declaration order (0..28) */
typedef enum {
    LN_KIND_TEXT       = 0,
    LN_KIND_COL        = 1,
    LN_KIND_ROW        = 2,
    LN_KIND_BUTTON     = 3,
    LN_KIND_FIELD      = 4,
    LN_KIND_TOGGLE     = 5,
    LN_KIND_DIVIDER    = 6,
    LN_KIND_SPACER     = 7,
    LN_KIND_INPUT      = 8,
    LN_KIND_LIST       = 9,
    LN_KIND_SECTION    = 10,
    LN_KIND_LABELED    = 11,
    LN_KIND_SCREEN     = 12,
    LN_KIND_TOOLBAR    = 13,
    LN_KIND_TABS       = 14,
    LN_KIND_SPLIT      = 15,
    LN_KIND_SHEET      = 16,
    LN_KIND_ALERT      = 17,
    LN_KIND_PICKER     = 18,
    LN_KIND_PROGRESS   = 19,
    LN_KIND_ICON       = 20,
    LN_KIND_QR         = 21,
    LN_KIND_SHARE      = 22,
    LN_KIND_LINK       = 23,
    LN_KIND_PAGE       = 24,
    LN_KIND_DOCUMENT   = 25,
    LN_KIND_EMPTY      = 26,
    LN_KIND_DISCLOSURE = 27,
    LN_KIND_STEPPER    = 28,
    LN_KIND_COUNT      = 29
} LNKind;

typedef enum {
    LN_TEXT_TITLE       = 0,
    LN_TEXT_BODY        = 1,
    LN_TEXT_CAPTION     = 2,
    LN_TEXT_LARGE_TITLE = 3,
    LN_TEXT_TITLE3      = 4,
    LN_TEXT_HEADLINE    = 5,
    LN_TEXT_SUBHEADLINE = 6,
    LN_TEXT_CALLOUT     = 7,
    LN_TEXT_FOOTNOTE    = 8,
    LN_TEXT_CAPTION2    = 9,
    LN_TEXT_STYLE_COUNT = 10
} LNTextStyle;

typedef enum {
    LN_TONE_STANDARD  = 0,
    LN_TONE_SECONDARY = 1,
    LN_TONE_TINT      = 2,
    LN_TONE_POSITIVE  = 3,
    LN_TONE_NEGATIVE  = 4,
    LN_TONE_WARNING   = 5,
    LN_TONE_COUNT     = 6
} LNTone;

typedef enum {
    LN_SWIPE_NONE     = 0,
    LN_SWIPE_LEADING  = 1,
    LN_SWIPE_TRAILING = 2,
    LN_SWIPE_COUNT    = 3
} LNSwipe;

typedef enum {
    LN_PLACEMENT_TRAILING = 0,
    LN_PLACEMENT_LEADING  = 1,
    LN_PLACEMENT_CANCEL   = 2,
    LN_PLACEMENT_CONFIRM  = 3,
    LN_PLACEMENT_BOTTOM   = 4,
    LN_PLACEMENT_COUNT    = 5
} LNPlacement;

typedef enum {
    LN_SHEET_LARGE  = 0,
    LN_SHEET_MEDIUM = 1,
    LN_SHEET_COUNT  = 2
} LNSheetSize;

typedef enum {
    LN_ALERT_ALERT        = 0,
    LN_ALERT_ACTION_SHEET = 1,
    LN_ALERT_STYLE_COUNT  = 2
} LNAlertStyle;

typedef enum {
    LN_BTN_PLAIN       = 0,
    LN_BTN_PRIMARY     = 1,
    LN_BTN_DESTRUCTIVE = 2,
    LN_BTN_SECONDARY   = 3,
    LN_BTN_CANCEL      = 4,
    LN_BTN_ROLE_COUNT  = 5
} LNButtonRole;

typedef enum {
    LN_INPUT_PLAIN     = 0,
    LN_INPUT_SECURE    = 1,
    LN_INPUT_MULTILINE = 2,
    LN_INPUT_NUMBER    = 3,
    LN_INPUT_DECIMAL   = 4,
    LN_INPUT_EMAIL     = 5,
    LN_INPUT_LETTER    = 6,
    LN_INPUT_COUNT     = 7
} LNInputKind;

typedef struct {
    char *data;   /* NUL-terminated UTF-8 heap copy (always non-NULL after init) */
    size_t len;   /* byte length excluding NUL */
} LNStr;

typedef struct {
    LNStr *items;
    size_t count;
} LNStrList;

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
} LNBuf;

typedef struct {
    LNTone tone;
    bool mono;
    bool badge;
    bool centered;
    LNStr symbol;
    bool chevron;
    LNSwipe swipe;
    bool selected;
    bool menu;
    LNStr key;
    LNStrList keys;
    bool over_field;
    LNStr pointer;
    bool selectable;
    bool autofocus;
} LNDecor;

typedef union {
    struct { LNStr s; LNTextStyle style; } text;
    struct { LNStr label; LNButtonRole role; } button;
    struct { LNStr placeholder; LNStr value; } field;
    struct { LNStr label; bool on; } toggle;
    struct { LNInputKind kind; LNStr label; LNStr placeholder; LNStr value; } input;
    struct { LNStr header; LNStr footer; } section;
    struct { LNStr label; LNStr value; } labeled;
    struct { LNStr title; bool large_title; uint64_t depth; } screen;
    struct { LNPlacement placement; } toolbar;
    struct { LNStrList labels; LNStrList icons; uint64_t selected; } tabs;
    struct { uint64_t shown; } split;
    struct { LNStr title; bool large_title; LNSheetSize size; } sheet;
    struct { LNStr title; LNStr message; LNAlertStyle style; } alert;
    struct { LNStr label; LNStrList options; uint64_t selected; } picker;
    struct { LNStr label; } progress;
    struct { LNStr name; } icon;
    struct { LNStr text; } qr;
    struct { LNStr label; LNStr text; bool file; } share;
    struct { LNStr label; LNStr url; } link;
    struct { LNStr path; } page;
    struct { LNStr doc; bool remote; } document;
    struct { LNStr title; LNStr icon; LNStr message; } empty;
    struct { LNStr title; bool expanded; } disclosure;
    struct { LNStr label; uint64_t value; uint64_t lo; uint64_t hi; LNStr detail; } stepper;
} LNProps;

typedef struct LNNode LNNode;

struct LNNode {
    LNKind kind;
    bool has_id;
    LNStr id;
    LNDecor decor;
    LNProps props;
    bool slots[LN_MAX_SLOTS];
    uint8_t slot_count;
    LNNode **kids;
    size_t kid_count;
};

/* Patch tags matching LN/Render/Wire.lean */
typedef enum {
    LN_PATCH_REPLACE_ROOT = 0,
    LN_PATCH_UPDATE_DECOR = 1,
    LN_PATCH_UPDATE_PROPS = 2,
    LN_PATCH_UPDATE_SLOTS = 3,
    LN_PATCH_INSERT_CHILD = 4,
    LN_PATCH_REMOVE_CHILD = 5,
    LN_PATCH_MOVE_CHILD   = 6
} LNPatchTag;

typedef struct {
    LNPatchTag tag;
    uint64_t *path;
    size_t path_len;
    LNKind kind; /* for UPDATE_PROPS / UPDATE_SLOTS */
    union {
        LNNode *tree;                               /* REPLACE_ROOT, INSERT_CHILD */
        LNDecor decor;                              /* UPDATE_DECOR */
        LNProps props;                              /* UPDATE_PROPS */
        struct { bool vals[LN_MAX_SLOTS]; uint8_t count; } slots; /* UPDATE_SLOTS */
        struct { uint64_t index; LNNode *child; } insert_child;
        struct { uint64_t index; } remove_child;
        struct { uint64_t from_idx; uint64_t to_idx; } move_child;
    } u;
} LNPatch;

typedef struct {
    LNPatch *items;
    size_t count;
} LNPatchList;

/* Event types matching LN/Core/Tree.lean + LN/Core/Wire.lean */
typedef struct {
    bool is_id;
    LNStr id;
    uint64_t index;
} LNStep;

typedef struct {
    uint64_t frame;
    LNStep *path;
    size_t path_len;
    uint64_t kind;
    uint64_t slot;
    uint8_t *body;
    size_t body_len;
} LNEvent;

/* StepResult & AskList matching LN/Render/CAbi.lean */
typedef enum {
    LN_STEP_PRESENT = 0,
    LN_STEP_REJECT  = 1,
    LN_STEP_ERROR   = 2
} LNStepStatus;

typedef enum {
    LN_REJECT_STALE     = 0,
    LN_REJECT_GONE      = 1,
    LN_REJECT_CHANGED   = 2,
    LN_REJECT_BAD_EVENT = 3
} LNRejectReason;

typedef struct {
    LNStepStatus status;
    LNRejectReason reject_reason;
    uint64_t frame;
    LNPatchList patches;
} LNStepResult;

typedef enum {
    LN_ASK_CALL        = 0,
    LN_ASK_SEND        = 1,
    LN_ASK_WITH_SECRET = 2,
    LN_ASK_TIMER       = 3,
    LN_ASK_LISTEN      = 4,
    LN_ASK_STOP        = 5
} LNAskTag;

typedef struct {
    LNAskTag tag;
    uint64_t id;
    uint64_t cap;   /* cap id or secret ref */
    uint64_t extra; /* secret op or timer ms */
    uint8_t *bytes;
    size_t bytes_len;
} LNAsk;

typedef struct {
    LNAsk *items;
    size_t count;
} LNAskList;

/* Buffer & primitive codec API */
void ln_buf_init(LNBuf *b);
void ln_buf_free(LNBuf *b);
bool ln_buf_push(LNBuf *b, uint8_t v);
bool ln_buf_append(LNBuf *b, const uint8_t *data, size_t len);

bool ln_put_bool(LNBuf *b, bool v);
bool ln_get_bool(const uint8_t *s, size_t len, size_t *pos, bool *out);
bool ln_put_nat(LNBuf *b, uint64_t n);
bool ln_get_nat(const uint8_t *s, size_t len, size_t *pos, uint64_t *out);
bool ln_put_bytes(LNBuf *b, const uint8_t *data, size_t n);
bool ln_get_bytes(const uint8_t *s, size_t len, size_t *pos, uint8_t **out, size_t *out_len);
bool ln_put_str(LNBuf *b, const char *str, size_t n);
bool ln_get_str(const uint8_t *s, size_t len, size_t *pos, LNStr *out);
bool ln_is_valid_utf8(const uint8_t *s, size_t len);

/* Slot count for a UI.Kind */
uint8_t ln_kind_slot_count(LNKind k);

/* Wire UI encode / decode / hash / free */
bool ln_wire_encode(const LNNode *root, LNBuf *out);
bool ln_wire_decode(const uint8_t *data, size_t len, LNNode **out_root);
uint64_t ln_wire_hash(const LNNode *node);
void ln_node_free(LNNode *node);
void ln_decor_free(LNDecor *d);
void ln_props_free(LNKind k, LNProps *p);
LNNode *ln_node_clone(const LNNode *node);

/* Patch UI encode / decode / free / apply */
bool ln_patch_encode(const LNPatch *p, LNBuf *out);
bool ln_patch_decode(const uint8_t *data, size_t len, LNPatch *out);
bool ln_patch_list_encode(const LNPatchList *ps, LNBuf *out);
bool ln_patch_list_decode(const uint8_t *data, size_t len, LNPatchList *out);
void ln_patch_free(LNPatch *p);
void ln_patch_list_free(LNPatchList *ps);
bool ln_apply_patch(const LNPatch *p, LNNode **root);
bool ln_apply_patches(const LNPatchList *ps, LNNode **root);

/* Event encode / decode / touch helper */
bool ln_event_encode(const LNEvent *ev, LNBuf *out);
bool ln_event_decode(const uint8_t *data, size_t len, LNEvent *out);
void ln_event_free(LNEvent *ev);
bool ln_wire_touch_event(const LNNode *root, uint64_t frame,
                         const uint64_t *places, size_t places_len,
                         uint64_t slot, const uint8_t *body, size_t body_len,
                         LNEvent *out);

/* CAbi StepResult & AskList decoders */
bool ln_step_result_decode(const uint8_t *data, size_t len, LNStepResult *out);
void ln_step_result_free(LNStepResult *res);
bool ln_ask_list_decode(const uint8_t *data, size_t len, LNAskList *out);
void ln_ask_list_free(LNAskList *asks);

/* Pure-C backend table connecting LNAppleHost to any Lean app exporting LN.Render.CAbi */
typedef struct {
    uint64_t (*init_fn)(uint32_t width, uint8_t dark);
    uint8_t *(*take_patches_fn)(uint64_t handle, size_t *out_len);
    uint8_t *(*step_event_fn)(uint64_t handle, const uint8_t *ev, size_t ev_len, size_t *out_len);
    uint8_t *(*reply_cap_fn)(uint64_t handle, uint64_t call_id, uint8_t is_ok, uint32_t err_code,
                             const uint8_t *payload, size_t payload_len, size_t *out_len);
    uint8_t *(*set_env_fn)(uint64_t handle, uint32_t width, uint8_t dark, size_t *out_len);
    uint8_t *(*drain_asks_fn)(uint64_t handle, size_t *out_len);
    void (*free_fn)(uint64_t handle);
    uint8_t *(*fire_timer_fn)(uint64_t handle, uint64_t timer_id, size_t *out_len);
    uint8_t *(*emit_sub_fn)(uint64_t handle, uint64_t sub_id, const uint8_t *payload, size_t payload_len,
                            size_t *out_len);
} LNHostBackend;

#ifdef __cplusplus
}
#endif

#endif /* LN_WIRE_H */
