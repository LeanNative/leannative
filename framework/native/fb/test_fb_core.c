/* C unit tests and planted negative controls for ln_ttf.c + ln_fb_core.c. */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "ln_fb_core.h"
#include "ln_fonts_data.h"
#include "ln_ttf.h"

#define TEST_STR_CAP 65536

static int g_fails = 0;

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        g_fails++; \
    } \
} while (0)

typedef struct {
    ln_fb_ctx_t ctx;
    ln_fb_config_t cfg;
    uint32_t *fb;
    uint16_t *owner;
    ln_fb_glyph_t *glyphs;
    ln_fb_node_t *nodes;
    ln_fb_json_node_t *json_nodes;
    char *str_arena;
    ln_ttf_scratch_t *scratch;
} harness_t;

static int harness_init(harness_t *t, int w_px, int h_px, float scale, int safe_top, int safe_bot, int dark) {
    memset(t, 0, sizeof(*t));
    ln_fb_default_config(&t->cfg);
    t->cfg.width_px = w_px;
    t->cfg.height_px = h_px;
    t->cfg.scale = scale;
    t->cfg.safe_top_px = safe_top;
    t->cfg.safe_bottom_px = safe_bot;
    t->cfg.dark = dark;
    t->cfg.text_scale = 1.0f;

    size_t npx = (size_t)w_px * (size_t)h_px;
    t->fb = (uint32_t *)calloc(npx, sizeof(uint32_t));
    t->owner = (uint16_t *)calloc(npx, sizeof(uint16_t));
    t->glyphs = (ln_fb_glyph_t *)calloc(LN_FB_MAX_GLYPHS, sizeof(ln_fb_glyph_t));
    t->nodes = (ln_fb_node_t *)calloc(LN_FB_MAX_NODES, sizeof(ln_fb_node_t));
    t->json_nodes = (ln_fb_json_node_t *)calloc(LN_FB_MAX_JSON_NODES, sizeof(ln_fb_json_node_t));
    t->str_arena = (char *)calloc(TEST_STR_CAP, 1);
    t->scratch = (ln_ttf_scratch_t *)calloc(1, sizeof(ln_ttf_scratch_t));
    if (!t->fb || !t->owner || !t->glyphs || !t->nodes ||
        !t->json_nodes || !t->str_arena || !t->scratch) {
        return -1;
    }
    return ln_fb_init(&t->ctx, &t->cfg, t->fb, t->owner,
                      t->glyphs, LN_FB_MAX_GLYPHS,
                      t->nodes, LN_FB_MAX_NODES,
                      t->json_nodes, LN_FB_MAX_JSON_NODES,
                      t->str_arena, TEST_STR_CAP,
                      t->scratch);
}

static void harness_free(harness_t *t) {
    free(t->fb);
    free(t->owner);
    free(t->glyphs);
    free(t->nodes);
    free(t->json_nodes);
    free(t->str_arena);
    free(t->scratch);
    memset(t, 0, sizeof(*t));
}

static int has_issue_kind(const ln_fb_issue_t *issues, int count, const char *kind) {
    for (int i = 0; i < count; i++) {
        if (strcmp(issues[i].kind, kind) == 0) return 1;
    }
    return 0;
}

static void print_issues(const char *tag, const ln_fb_issue_t *issues, int count) {
    for (int i = 0; i < count; i++) {
        fprintf(stderr, "  [%s] %s on \"%s\": %s\n",
                tag, issues[i].kind, issues[i].label, issues[i].detail);
    }
}

static void test_ttf_glyphs(void) {
    ln_ttf_font_t sans, mono;
    ln_ttf_scratch_t *scratch = (ln_ttf_scratch_t *)calloc(1, sizeof(ln_ttf_scratch_t));
    CHECK(scratch != NULL, "alloc scratch");
    if (!scratch) return;

    CHECK(ln_ttf_init(&sans, ln_font_lato_regular, ln_font_lato_regular_len) == 0, "init sans TTF");
    CHECK(ln_ttf_init(&mono, ln_font_scp_regular, ln_font_scp_regular_len) == 0, "init mono TTF");

    const uint32_t cps[] = {
        'A', 'g', '0', 'S', '>',
        0x2212u, /* − */
        0x2022u, /* • */
        0x2713u  /* ✓ */
    };
    const char *names[] = {"A", "g", "0", "S", ">", "U+2212", "U+2022", "U+2713"};
    uint8_t cov[64 * 64];

    for (size_t i = 0; i < sizeof(cps) / sizeof(cps[0]); i++) {
        int xoff = 0, yoff = 0, gw = 0, gh = 0;
        float adv = 0.0f;
        memset(cov, 0, sizeof(cov));
        int rc = ln_ttf_rasterize_glyph(&sans, &mono, scratch, cps[i], 36.0f, 0,
                                        cov, 64, 64, &xoff, &yoff, &gw, &gh, &adv);
        if (rc != 0 || gw <= 0 || gh <= 0 || adv <= 0.0f) {
            fprintf(stderr, "FAIL glyph %s: rc=%d gw=%d gh=%d adv=%.2f\n", names[i], rc, gw, gh, adv);
            g_fails++;
            continue;
        }
        int nonzero = 0;
        int aa_mid = 0;
        for (int p = 0; p < gw * gh; p++) {
            if (cov[p] > 0) nonzero++;
            if (cov[p] > 16 && cov[p] < 240) aa_mid++;
        }
        CHECK(nonzero > 10, "glyph coverage must have substantial lit pixels");
        CHECK(aa_mid > 0, "glyph coverage must be anti-aliased (0 < cov < 255)");
    }
    free(scratch);
}

static const char *kModernWire =
    "{"
      "\"t\":\"tabs\",\"labels\":[\"Phone\",\"Beeper\",\"Settings\"],\"icons\":[\"phone\",\"message\",\"gear\"],\"selected\":2,"
      "\"c\":["
        "{"
          "\"t\":\"screen\",\"title\":\"Silo OS\",\"back\":false,\"refreshable\":false,\"largeTitle\":true,\"depth\":0,"
          "\"c\":["
            "{"
              "\"t\":\"list\",\"c\":["
                "{"
                  "\"t\":\"section\",\"header\":\"Security\",\"footer\":\"Verified at 4.5:1 WCAG AA\",\"c\":["
                    "{\"t\":\"text\",\"s\":\"Shield: Standard\",\"style\":\"title\"},"
                    "{\"t\":\"row\",\"c\":["
                      "{\"t\":\"button\",\"label\":\"\u22121\",\"role\":\"plain\",\"enabled\":true},"
                      "{\"t\":\"spacer\"},"
                      "{\"t\":\"button\",\"label\":\"+1\",\"role\":\"primary\",\"enabled\":true}"
                    "]},"
                    "{\"t\":\"button\",\"label\":\"Lock Device\",\"role\":\"destructive\",\"enabled\":true},"
                    "{\"t\":\"button\",\"label\":\"Disabled\",\"role\":\"plain\",\"enabled\":false},"
                    "{\"t\":\"toggle\",\"label\":\"Airplane Mode\",\"on\":false},"
                    "{\"t\":\"toggle\",\"label\":\"Lockdown\",\"on\":true},"
                    "{\"t\":\"input\",\"kind\":\"plain\",\"label\":\"Name\",\"placeholder\":\"Who is here\",\"value\":\"Ada\",\"submits\":false},"
                    "{\"t\":\"input\",\"kind\":\"secure\",\"label\":\"PIN\",\"placeholder\":\"Enter PIN\",\"value\":\"1337\",\"submits\":false},"
                    "{\"t\":\"labeled\",\"label\":\"Status\",\"value\":\"HTTP 200 \u2022 OK\"},"
                    "{\"t\":\"divider\"},"
                    "{\"t\":\"progress\",\"label\":\"Syncing\"}"
                  "]"
                "},"
                "{"
                  "\"t\":\"section\",\"header\":\"Threads\",\"footer\":\"\",\"c\":["
                    "{\"t\":\"row\",\"id\":\"rowKey:thread:alice\",\"c\":[{\"t\":\"labeled\",\"label\":\"Alice\",\"value\":\"Meet at 14:00?\"}]}"
                  "]"
                "}"
              "]"
            "}"
          "]"
        "}"
      "]"
    "}";

static int find_button_node(const ln_fb_ctx_t *ctx, const char *label) {
    for (int i = 0; i < ctx->node_count; i++) {
        if (strcmp(ctx->nodes[i].role, "button") == 0 && strcmp(ctx->nodes[i].label, label) == 0) {
            return i;
        }
    }
    return -1;
}

static void test_theme_audit(int w_px, int h_px, float scale, int safe_top, int safe_bot, int dark, const char *tag) {
    harness_t t;
    CHECK(harness_init(&t, w_px, h_px, scale, safe_top, safe_bot, dark) == 0, "harness_init");
    if (ln_fb_render_wire_json(&t.ctx, kModernWire, (int)strlen(kModernWire)) != 0) {
        fprintf(stderr, "FAIL [%s]: render failed: %s\n", tag, t.ctx.last_error);
        g_fails++;
        harness_free(&t);
        return;
    }
    ln_fb_audit_rules_t rules;
    ln_fb_default_audit_rules(&t.ctx, &rules);
    rules.safe_top_px = safe_top;
    rules.safe_bottom_px = safe_bot;
    rules.min_contrast_x10 = 45;
    rules.check_occlusion = 1;
    rules.check_clipping = 1;
    rules.check_truncation = 1;
    rules.check_blank = 1;
    rules.check_contrast = 1;

    ln_fb_issue_t issues[LN_FB_MAX_ISSUES];
    int count = ln_fb_audit_visual(&t.ctx, &rules, issues, LN_FB_MAX_ISSUES);
    if (count != 0) {
        fprintf(stderr, "FAIL [%s]: expected 0 audit issues at 4.5:1, got %d:\n", tag, count);
        print_issues(tag, issues, count < LN_FB_MAX_ISSUES ? count : LN_FB_MAX_ISSUES);
        g_fails++;
    }

    int plus_idx = find_button_node(&t.ctx, "+1");
    CHECK(plus_idx >= 0, "found +1 button node");
    if (plus_idx >= 0) {
        const ln_fb_node_t *b = &t.ctx.nodes[plus_idx];
        int cx = b->frame_px.x + b->frame_px.w / 2;
        int cy = b->frame_px.y + b->frame_px.h / 2;
        CHECK(ln_fb_hit_test(&t.ctx, cx, cy) == plus_idx, "hit_test hits +1 button center");
    }
    harness_free(&t);
}

static void test_negative_controls(void) {
    harness_t t;
    CHECK(harness_init(&t, 1344, 2992, 3.0f, 170, 2956, 1) == 0, "neg harness_init");
    CHECK(ln_fb_render_wire_json(&t.ctx, kModernWire, (int)strlen(kModernWire)) == 0, "neg render");

    ln_fb_audit_rules_t rules;
    ln_fb_default_audit_rules(&t.ctx, &rules);
    rules.safe_top_px = 170;
    rules.safe_bottom_px = 2956;
    rules.min_contrast_x10 = 45;

    ln_fb_issue_t issues[LN_FB_MAX_ISSUES];
    int btn_idx = find_button_node(&t.ctx, "+1");
    CHECK(btn_idx >= 0, "neg found +1 button");

    /* (a) Planted occluder over +1 button -> must report occluded and break hit_test. */
    if (btn_idx >= 0) {
        ln_fb_pxrect_t f = t.ctx.nodes[btn_idx].frame_px;
        ln_fb_plant_occluder(&t.ctx, f.x, f.y, f.w, f.h, 0xFFFF0000u, 9999u);
        int cnt = ln_fb_audit_visual(&t.ctx, &rules, issues, LN_FB_MAX_ISSUES);
        CHECK(has_issue_kind(issues, cnt, "occluded"), "planted occluder must trigger occluded");
        CHECK(ln_fb_hit_test(&t.ctx, f.x + f.w / 2, f.y + f.h / 2) != btn_idx,
              "occluded button must fail hit_test");
    }

    /* (b) Planted fg == bg glyph -> must report lowContrast. */
    CHECK(ln_fb_render_wire_json(&t.ctx, kModernWire, (int)strlen(kModernWire)) == 0, "rerender b");
    if (btn_idx >= 0) {
        const ln_fb_node_t *b = &t.ctx.nodes[btn_idx];
        ln_fb_plant_glyph(&t.ctx, b->owner_id, 'X', b->frame_px.x + 8, b->frame_px.y + 8, 16, 16,
                          0xFF123456u, 0xFF123456u);
        int cnt = ln_fb_audit_visual(&t.ctx, &rules, issues, LN_FB_MAX_ISSUES);
        CHECK(has_issue_kind(issues, cnt, "lowContrast"), "planted fg==bg glyph must trigger lowContrast");
    }

    /* (c) Planted pixel leak inside y < safeTop punch-hole band -> must report clipped. */
    CHECK(ln_fb_render_wire_json(&t.ctx, kModernWire, (int)strlen(kModernWire)) == 0, "rerender c");
    ln_fb_plant_pixel_rect(&t.ctx, 200, 20, 80, 40, 0xFFFFFFFFu);
    {
        int cnt = ln_fb_audit_visual(&t.ctx, &rules, issues, LN_FB_MAX_ISSUES);
        CHECK(has_issue_kind(issues, cnt, "clipped"), "planted safeTop leak must trigger clipped");
    }

    /* (d) Uniform blank framebuffer -> must report blankFrame. */
    {
        size_t npx = (size_t)t.cfg.width_px * (size_t)t.cfg.height_px;
        for (size_t i = 0; i < npx; i++) t.fb[i] = 0xFF000000u;
        int cnt = ln_fb_audit_visual(&t.ctx, &rules, issues, LN_FB_MAX_ISSUES);
        CHECK(has_issue_kind(issues, cnt, "blankFrame"), "uniform framebuffer must trigger blankFrame");
    }

    harness_free(&t);
}

static int find_node_role_label(const ln_fb_ctx_t *ctx, const char *role, const char *label) {
    for (int i = 0; i < ctx->node_count; i++) {
        if (strcmp(ctx->nodes[i].role, role) == 0 && strcmp(ctx->nodes[i].label, label) == 0) {
            return i;
        }
    }
    return -1;
}

static void check_strict_audit(harness_t *t, int safe_top, int safe_bot, const char *tag) {
    ln_fb_audit_rules_t rules;
    ln_fb_default_audit_rules(&t->ctx, &rules);
    rules.safe_top_px = safe_top;
    rules.safe_bottom_px = safe_bot;
    rules.min_contrast_x10 = 45;
    rules.check_occlusion = 1;
    rules.check_clipping = 1;
    rules.check_truncation = 1;
    rules.check_blank = 1;
    rules.check_contrast = 1;

    ln_fb_issue_t issues[LN_FB_MAX_ISSUES];
    int count = ln_fb_audit_visual(&t->ctx, &rules, issues, LN_FB_MAX_ISSUES);
    if (count != 0) {
        fprintf(stderr, "FAIL [%s]: expected 0 audit issues at 4.5:1, got %d:\n", tag, count);
        print_issues(tag, issues, count < LN_FB_MAX_ISSUES ? count : LN_FB_MAX_ISSUES);
        g_fails++;
    }
}

static const char *kWidgetMatrixWire =
    "{"
      "\"t\":\"screen\",\"title\":\"Widgets\",\"back\":false,\"refreshable\":false,\"largeTitle\":true,\"depth\":0,"
      "\"c\":["
        "{\"t\":\"list\",\"c\":["
          "{\"t\":\"section\",\"header\":\"Controls\",\"footer\":\"All core widgets\",\"c\":["
            "{\"t\":\"picker\",\"label\":\"Priority\",\"options\":[\"Low\",\"Medium\",\"High\"],\"selected\":1},"
            "{\"t\":\"disclosure\",\"title\":\"Advanced\",\"expanded\":true,\"c\":["
              "{\"t\":\"text\",\"s\":\"Stage-2 enabled\",\"style\":\"footnote\"}"
            "]},"
            "{\"t\":\"stepper\",\"label\":\"Copies\",\"value\":2,\"lo\":1,\"hi\":5},"
            "{\"t\":\"progress\",\"label\":\"Syncing\"},"
            "{\"t\":\"qr\",\"text\":\"silo://pair/12345\"}"
          "]}"
        "]}"
      "]"
    "}";

static const char *kSheetModalWire =
    "{"
      "\"t\":\"screen\",\"title\":\"Widgets\",\"back\":false,\"refreshable\":false,\"largeTitle\":true,\"depth\":0,"
      "\"c\":["
        "{\"t\":\"list\",\"c\":["
          "{\"t\":\"section\",\"header\":\"Behind\",\"footer\":\"\",\"c\":["
            "{\"t\":\"button\",\"label\":\"Background\",\"role\":\"secondary\",\"enabled\":true}"
          "]}"
        "]},"
        "{\"t\":\"sheet\",\"title\":\"Details\",\"dismissable\":true,\"c\":["
          "{\"t\":\"text\",\"s\":\"Sheet body\",\"style\":\"body\"},"
          "{\"t\":\"button\",\"label\":\"Close\",\"role\":\"primary\",\"enabled\":true}"
        "]}"
      "]"
    "}";

static const char *kAlertModalWire =
    "{"
      "\"t\":\"screen\",\"title\":\"Widgets\",\"back\":false,\"refreshable\":false,\"largeTitle\":true,\"depth\":0,"
      "\"c\":["
        "{\"t\":\"list\",\"c\":["
          "{\"t\":\"section\",\"header\":\"Behind\",\"footer\":\"\",\"c\":["
            "{\"t\":\"button\",\"label\":\"Background\",\"role\":\"secondary\",\"enabled\":true}"
          "]}"
        "]},"
        "{\"t\":\"alert\",\"title\":\"Confirm\",\"message\":\"Lock vault now?\",\"c\":["
          "{\"t\":\"button\",\"label\":\"Cancel\",\"role\":\"cancel\",\"enabled\":true},"
          "{\"t\":\"button\",\"label\":\"OK\",\"role\":\"primary\",\"enabled\":true}"
        "]}"
      "]"
    "}";

static void test_widget_matrix(void) {
    for (int dark = 0; dark <= 1; dark++) {
        const char *mode = dark ? "matrix-dark" : "matrix-light";
        harness_t t;
        CHECK(harness_init(&t, 780, 1688, 2.0f, 0, 1688, dark) == 0, "matrix harness_init");
        CHECK(ln_fb_render_wire_json(&t.ctx, kWidgetMatrixWire, (int)strlen(kWidgetMatrixWire)) == 0,
              "matrix render");
        CHECK(t.ctx.node_count > 0, "matrix node_count > 0");
        CHECK(t.ctx.glyph_count > 0, "matrix glyph_count > 0");
        check_strict_audit(&t, 0, 1688, mode);

        CHECK(find_node_role_label(&t.ctx, "picker", "Priority") >= 0, "found picker");
        CHECK(find_node_role_label(&t.ctx, "disclosure", "Advanced") >= 0, "found disclosure");
        CHECK(find_node_role_label(&t.ctx, "progress", "Syncing") >= 0, "found progress");
        CHECK(find_node_role_label(&t.ctx, "qr", "QR code") >= 0, "found qr");

        int st_idx = find_node_role_label(&t.ctx, "stepper", "Copies");
        CHECK(st_idx >= 0, "found stepper");
        if (st_idx >= 0) {
            const ln_fb_node_t *st = &t.ctx.nodes[st_idx];
            CHECK(st->has_stepper_rects != 0, "stepper has minus/plus rects");
            int mx = st->stepper_minus_px.x + st->stepper_minus_px.w / 2;
            int my = st->stepper_minus_px.y + st->stepper_minus_px.h / 2;
            int px = st->stepper_plus_px.x + st->stepper_plus_px.w / 2;
            int py = st->stepper_plus_px.y + st->stepper_plus_px.h / 2;
            CHECK(ln_fb_stepper_hit_delta(&t.ctx, st_idx, mx, my) == -1, "stepper minus hit delta == -1");
            CHECK(ln_fb_stepper_hit_delta(&t.ctx, st_idx, px, py) == 1, "stepper plus hit delta == +1");
        }

        /* Sheet modal: background obscured, Close hit-tests cleanly */
        CHECK(ln_fb_render_wire_json(&t.ctx, kSheetModalWire, (int)strlen(kSheetModalWire)) == 0,
              "sheet render");
        check_strict_audit(&t, 0, 1688, dark ? "sheet-dark" : "sheet-light");
        int bg_idx = find_button_node(&t.ctx, "Background");
        CHECK(bg_idx >= 0 && t.ctx.nodes[bg_idx].obscured == 1, "sheet obscures background button");
        int close_idx = find_button_node(&t.ctx, "Close");
        CHECK(close_idx >= 0, "found sheet Close button");
        if (close_idx >= 0) {
            const ln_fb_node_t *b = &t.ctx.nodes[close_idx];
            CHECK(ln_fb_hit_test(&t.ctx, b->frame_px.x + b->frame_px.w / 2,
                                 b->frame_px.y + b->frame_px.h / 2) == close_idx,
                  "sheet Close button hit_test");
        }

        /* Alert modal: background obscured, OK hit-tests cleanly */
        CHECK(ln_fb_render_wire_json(&t.ctx, kAlertModalWire, (int)strlen(kAlertModalWire)) == 0,
              "alert render");
        check_strict_audit(&t, 0, 1688, dark ? "alert-dark" : "alert-light");
        bg_idx = find_button_node(&t.ctx, "Background");
        CHECK(bg_idx >= 0 && t.ctx.nodes[bg_idx].obscured == 1, "alert obscures background button");
        int ok_idx = find_button_node(&t.ctx, "OK");
        CHECK(ok_idx >= 0, "found alert OK button");
        if (ok_idx >= 0) {
            const ln_fb_node_t *b = &t.ctx.nodes[ok_idx];
            CHECK(ln_fb_hit_test(&t.ctx, b->frame_px.x + b->frame_px.w / 2,
                                 b->frame_px.y + b->frame_px.h / 2) == ok_idx,
                  "alert OK button hit_test");
        }

        harness_free(&t);
    }
}

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec * 1e-6;
}

static void test_glyph_cache_parity_and_perf(void) {
    const size_t w = 1344u, h = 2992u;
    const size_t npx = w * h;
    harness_t ref, cached, tiny;
    CHECK(harness_init(&ref, (int)w, (int)h, 3.0f, 170, 2956, 1) == 0, "gcache ref init");
    CHECK(harness_init(&cached, (int)w, (int)h, 3.0f, 170, 2956, 1) == 0, "gcache cached init");
    CHECK(harness_init(&tiny, (int)w, (int)h, 3.0f, 170, 2956, 1) == 0, "gcache tiny init");

    void *big_buf = calloc(1u, 2u * 1024u * 1024u);
    void *tiny_buf = calloc(1u, 32u * 1024u);
    CHECK(big_buf != NULL && tiny_buf != NULL, "gcache alloc");
    if (!big_buf || !tiny_buf) {
        free(big_buf);
        free(tiny_buf);
        harness_free(&ref);
        harness_free(&cached);
        harness_free(&tiny);
        return;
    }

    ln_fb_set_glyph_cache(&ref.ctx, NULL, 0u);
    ln_fb_set_glyph_cache(&cached.ctx, big_buf, 2u * 1024u * 1024u);
    ln_fb_set_glyph_cache(&tiny.ctx, tiny_buf, 32u * 1024u);

    double t0 = now_ms();
    CHECK(ln_fb_render_wire_json(&ref.ctx, kWidgetMatrixWire, (int)strlen(kWidgetMatrixWire)) == 0,
          "gcache ref render");
    double ref_ms = now_ms() - t0;

    double t1 = now_ms();
    CHECK(ln_fb_render_wire_json(&cached.ctx, kWidgetMatrixWire, (int)strlen(kWidgetMatrixWire)) == 0,
          "gcache cold render");
    double cold_ms = now_ms() - t1;

    uint32_t h1 = 0, m1 = 0;
    ln_fb_glyph_cache_stats(&cached.ctx, &h1, &m1);
    CHECK(m1 > 0, "gcache cold misses > 0");
    CHECK(cached.ctx.node_count == ref.ctx.node_count, "gcache node_count parity");
    CHECK(cached.ctx.glyph_count == ref.ctx.glyph_count, "gcache glyph_count parity");
    CHECK(memcmp(cached.fb, ref.fb, npx * sizeof(uint32_t)) == 0, "gcache cold fb bit-exact parity");
    CHECK(memcmp(cached.owner, ref.owner, npx * sizeof(uint16_t)) == 0, "gcache cold owner bit-exact parity");

    double t2 = now_ms();
    CHECK(ln_fb_render_last(&cached.ctx) == 0, "gcache warm render");
    double warm_ms = now_ms() - t2;

    uint32_t h2 = 0, m2 = 0;
    ln_fb_glyph_cache_stats(&cached.ctx, &h2, &m2);
    CHECK(h2 > h1, "gcache warm hits increased");
    CHECK(m2 == m1, "gcache warm had zero misses");
    CHECK(memcmp(cached.fb, ref.fb, npx * sizeof(uint32_t)) == 0, "gcache warm fb bit-exact parity");
    CHECK(memcmp(cached.owner, ref.owner, npx * sizeof(uint16_t)) == 0, "gcache warm owner bit-exact parity");

    CHECK(ln_fb_render_wire_json(&tiny.ctx, kWidgetMatrixWire, (int)strlen(kWidgetMatrixWire)) == 0,
          "gcache tiny eviction render");
    CHECK(memcmp(tiny.fb, ref.fb, npx * sizeof(uint32_t)) == 0, "gcache tiny fb bit-exact parity");
    CHECK(memcmp(tiny.owner, ref.owner, npx * sizeof(uint16_t)) == 0, "gcache tiny owner bit-exact parity");

    printf("test_fb_core gcache perf (1344x2992): uncached=%.2fms cold=%.2fms warm=%.2fms hits=%u misses=%u\n",
           ref_ms, cold_ms, warm_ms, h2 - h1, m2 - m1);

    free(big_buf);
    free(tiny_buf);
    harness_free(&ref);
    harness_free(&cached);
    harness_free(&tiny);
}

static void test_nav_clip_and_modal_scroll(void) {
    harness_t t;
    CHECK(harness_init(&t, 1080, 2424, 2.75f, 152, 2388, 1) == 0, "nav/modal harness_init");

    const char *longTitleWire =
        "{"
          "\"t\":\"screen\",\"title\":\"Winnow Very Long Signet Title\",\"back\":false,\"refreshable\":false,\"largeTitle\":true,\"depth\":0,"
          "\"c\":["
            "{\"t\":\"toolbar\",\"placement\":\"trailing\",\"c\":["
              "{\"t\":\"button\",\"label\":\"Settings\",\"role\":\"plain\",\"enabled\":true},"
              "{\"t\":\"button\",\"label\":\"Silo\",\"role\":\"plain\",\"enabled\":true}"
            "]},"
            "{\"t\":\"list\",\"c\":[{\"t\":\"section\",\"header\":\"Wallet\",\"footer\":\"\",\"c\":[{\"t\":\"text\",\"s\":\"0 sats\",\"style\":\"title\"}]}]}"
          "]"
        "}";
    CHECK(ln_fb_render_wire_json(&t.ctx, longTitleWire, (int)strlen(longTitleWire)) == 0, "longTitle render");
    int settings_idx = find_button_node(&t.ctx, "Settings");
    CHECK(settings_idx >= 0, "found Settings toolbar button");
    if (settings_idx >= 0) {
        const ln_fb_node_t *sb = &t.ctx.nodes[settings_idx];
        CHECK(ln_fb_hit_test(&t.ctx, sb->frame_px.x + sb->frame_px.w / 2,
                             sb->frame_px.y + sb->frame_px.h / 2) == settings_idx,
              "long nav title must not occlude Settings button");
    }
    check_strict_audit(&t, 152, 2388, "nav-clip");

    const char *tallSheetWire =
        "{"
          "\"t\":\"screen\",\"title\":\"Home\",\"back\":false,\"refreshable\":false,\"largeTitle\":true,\"depth\":0,"
          "\"c\":["
            "{\"t\":\"list\",\"c\":[{\"t\":\"section\",\"header\":\"Bg\",\"footer\":\"\",\"c\":[{\"t\":\"text\",\"s\":\"Behind\",\"style\":\"body\"}]}]},"
            "{\"t\":\"sheet\",\"title\":\"Receive\",\"dismissable\":true,\"c\":["
              "{\"t\":\"qr\",\"text\":\"tb1p0123456789abcdef0123456789abcdef\"},"
              "{\"t\":\"text\",\"s\":\"Line 1\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 2\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 3\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 4\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 5\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 6\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 7\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 8\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 9\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 10\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 11\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 12\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 13\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 14\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 15\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 16\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 17\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 18\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 19\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 20\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 21\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 22\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 23\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 24\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 25\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 26\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 27\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 28\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 29\",\"style\":\"body\"},"
              "{\"t\":\"text\",\"s\":\"Line 30\",\"style\":\"body\"},"
              "{\"t\":\"input\",\"kind\":\"plain\",\"label\":\"Label\",\"placeholder\":\"Their name\",\"value\":\"\",\"submits\":false}"
            "]}"
          "]"
        "}";
    CHECK(ln_fb_render_wire_json(&t.ctx, tallSheetWire, (int)strlen(tallSheetWire)) == 0, "tallSheet render");
    check_strict_audit(&t, 152, 2388, "tall-sheet");
    CHECK(t.ctx.modal_active == 1, "tallSheet modal_active == 1");
    CHECK(t.ctx.modal_max_scroll_y_px > 0, "tallSheet must overflow and be scrollable");
    int dismiss_idx = find_node_role_label(&t.ctx, "dismiss", "Close");
    CHECK(dismiss_idx >= 0, "native modal Close button emitted");
    if (dismiss_idx >= 0) {
        const ln_fb_node_t *db = &t.ctx.nodes[dismiss_idx];
        CHECK(ln_fb_hit_test(&t.ctx, db->frame_px.x + db->frame_px.w / 2,
                             db->frame_px.y + db->frame_px.h / 2) == dismiss_idx,
              "native modal Close button hit_test");
    }
    int scrolled = ln_fb_set_scroll(&t.ctx, 250);
    CHECK(scrolled > 0 && t.ctx.scroll_y_px == 0, "ln_fb_set_scroll scrolls modal without scrolling background");
    check_strict_audit(&t, 152, 2388, "tall-sheet-scrolled");

    harness_free(&t);
}

int main(void) {
    test_ttf_glyphs();
    test_theme_audit(780, 1688, 2.0f, 0, 1688, 0, "phone-light");
    test_theme_audit(780, 1688, 2.0f, 0, 1688, 1, "phone-dark");
    test_theme_audit(1344, 2992, 3.0f, 170, 2956, 1, "pixel-dark");
    test_widget_matrix();
    test_glyph_cache_parity_and_perf();
    test_negative_controls();
    test_nav_clip_and_modal_scroll();

    if (g_fails != 0) {
        fprintf(stderr, "test_fb_core: %d failure(s)\n", g_fails);
        return 1;
    }
    printf("test_fb_core: all checks passed\n");
    return 0;
}
