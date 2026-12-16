/* Interactive macOS AppKit desktop simulator for LeanNative FramebufferShell.
 *
 * Pure Objective-C (ARC, zero Swift). Links any LeanNative native-mode app
 * (`leannative.h`) with the freestanding C99 renderer (`ln_ttf.c` + `ln_fb_core.c`).
 *
 * Usage:
 *   fb-sim-app [--smoke-test [out.png]]
 *
 * Environment variables:
 *   FB_VIEWPORT     WxH@scale (default: 390x844@2; W >= 1000 treated as physical px)
 *   FB_SAFE_TOP     top safe-area inset in physical pixels (default: 0)
 *   FB_SAFE_BOTTOM  bottom safe-area boundary y in physical pixels (default: height)
 *   FB_DARK         initial dark mode flag 0/1 (default: 0)
 */
#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "leannative.h"
#include "ln_fb_core.h"
#include "ln_fb_host.h"
#include "ln_ttf.h"

#define SIM_STR_ARENA_CAP 65536
#define SIM_MAX_CAP_ROUNDS 16

__attribute__((weak))
int leannative_fb_cap_handler(const char *name, const char *args_json,
                              char *out_json, size_t out_cap) {
    (void)name;
    (void)args_json;
    (void)out_json;
    (void)out_cap;
    return 0;
}

static uint64_t sim_fnv1a64(const void *data, size_t len) {
    const uint8_t *p = (const uint8_t *)data;
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint64_t)p[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static void sim_parse_config(ln_fb_config_t *cfg) {
    ln_fb_default_config(cfg);
    const char *vp = getenv("FB_VIEWPORT");
    if (vp && vp[0]) {
        int w = 0, h = 0;
        float sc = 2.0f;
        int matched = sscanf(vp, "%dx%d@%f", &w, &h, &sc);
        if (matched >= 2 && w > 0 && h > 0) {
            if (matched < 3 || sc <= 0.0f) sc = 2.0f;
            cfg->scale = sc;
            if (w >= 1000) {
                cfg->width_px = w;
                cfg->height_px = h;
            } else {
                cfg->width_px = (int)lrintf((float)w * sc);
                cfg->height_px = (int)lrintf((float)h * sc);
            }
        }
    }
    const char *st = getenv("FB_SAFE_TOP");
    if (st && st[0]) {
        int v = atoi(st);
        if (v >= 0 && v < cfg->height_px) cfg->safe_top_px = v;
    }
    const char *sb = getenv("FB_SAFE_BOTTOM");
    if (sb && sb[0]) {
        int v = atoi(sb);
        if (v > cfg->safe_top_px && v <= cfg->height_px) cfg->safe_bottom_px = v;
        else cfg->safe_bottom_px = cfg->height_px;
    } else {
        cfg->safe_bottom_px = cfg->height_px;
    }
    const char *dk = getenv("FB_DARK");
    if (dk && dk[0]) {
        cfg->dark = (atoi(dk) != 0) ? 1 : 0;
    }
}

typedef struct {
    ln_fb_ctx_t ctx;
    ln_fb_config_t cfg;
    uint32_t *fb;
    uint16_t *owner;
    ln_fb_glyph_t *glyphs;
    ln_fb_node_t *nodes;
    ln_fb_json_node_t *json_nodes;
    char *str_arena;
    ln_ttf_scratch_t *ttf_scratch;
    void *glyph_cache;
    char *view_json;
    size_t view_len;
    int64_t seq;
    uint32_t frame_id;
    uint64_t fb_hash;
    int last_issues;
    char clipboard[4096];
} sim_engine_t;

static void sim_engine_free(sim_engine_t *e) {
    free(e->fb);
    free(e->owner);
    free(e->glyphs);
    free(e->nodes);
    free(e->json_nodes);
    free(e->str_arena);
    free(e->ttf_scratch);
    free(e->glyph_cache);
    free(e->view_json);
    memset(e, 0, sizeof(*e));
}

static int sim_engine_init(sim_engine_t *e) {
    memset(e, 0, sizeof(*e));
    sim_parse_config(&e->cfg);
    size_t npx = (size_t)e->cfg.width_px * (size_t)e->cfg.height_px;
    e->fb = (uint32_t *)calloc(npx, sizeof(uint32_t));
    e->owner = (uint16_t *)calloc(npx, sizeof(uint16_t));
    e->glyphs = (ln_fb_glyph_t *)calloc(LN_FB_MAX_GLYPHS, sizeof(ln_fb_glyph_t));
    e->nodes = (ln_fb_node_t *)calloc(LN_FB_MAX_NODES, sizeof(ln_fb_node_t));
    e->json_nodes = (ln_fb_json_node_t *)calloc(LN_FB_MAX_JSON_NODES, sizeof(ln_fb_json_node_t));
    e->str_arena = (char *)calloc(SIM_STR_ARENA_CAP, 1);
    e->ttf_scratch = (ln_ttf_scratch_t *)calloc(1, sizeof(ln_ttf_scratch_t));
    e->glyph_cache = calloc(1u, 1024u * 1024u);
    if (!e->fb || !e->owner || !e->glyphs || !e->nodes ||
        !e->json_nodes || !e->str_arena || !e->ttf_scratch || !e->glyph_cache) {
        fprintf(stderr, "fb-sim: out of memory allocating framebuffer buffers\n");
        sim_engine_free(e);
        return -1;
    }
    if (ln_fb_init(&e->ctx, &e->cfg, e->fb, e->owner,
                   e->glyphs, LN_FB_MAX_GLYPHS,
                   e->nodes, LN_FB_MAX_NODES,
                   e->json_nodes, LN_FB_MAX_JSON_NODES,
                   e->str_arena, SIM_STR_ARENA_CAP,
                   e->ttf_scratch) != 0) {
        fprintf(stderr, "fb-sim: ln_fb_init failed: %s\n", e->ctx.last_error);
        sim_engine_free(e);
        return -1;
    }
    ln_fb_set_glyph_cache(&e->ctx, e->glyph_cache, 1024u * 1024u);
    return 0;
}

static BOOL sim_save_png(const sim_engine_t *e, NSString *path, NSError **errOut) {
    size_t w = (size_t)e->cfg.width_px;
    size_t h = (size_t)e->cfg.height_px;
    size_t bpr = w * 4;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, e->fb, bpr * h, NULL);
    CGImageRef img = CGImageCreate(
        w, h, 8, 32, bpr, cs,
        kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Host,
        dp, NULL, false, kCGRenderingIntentDefault);
    BOOL ok = NO;
    if (img) {
        NSURL *url = [NSURL fileURLWithPath:path];
        CGImageDestinationRef dest =
            CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
        if (dest) {
            CGImageDestinationAddImage(dest, img, NULL);
            ok = CGImageDestinationFinalize(dest) ? YES : NO;
            CFRelease(dest);
        }
        CGImageRelease(img);
    }
    CGDataProviderRelease(dp);
    CGColorSpaceRelease(cs);
    if (!ok && errOut) {
        *errOut = [NSError errorWithDomain:@"fb-sim" code:1
                                  userInfo:@{NSLocalizedDescriptionKey: @"failed to write PNG"}];
    }
    return ok;
}

@interface LNSimController : NSObject
@property (nonatomic, assign) sim_engine_t *engine;
@property (nonatomic, strong) NSMutableArray<NSString *> *logLines;
@property (nonatomic, assign) int focusedNodeIdx;
@property (nonatomic, strong) NSMutableString *focusedText;
@property (nonatomic, assign) BOOL hasFocusedField;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *focusedPath;
@property (nonatomic, copy) void (^onStateChanged)(void);

- (instancetype)initWithEngine:(sim_engine_t *)engine;
- (void)appendLog:(NSString *)line;
- (BOOL)bootAndStart:(NSString **)errOut;
- (BOOL)resetApp:(NSString **)errOut;
- (BOOL)renderAndAudit:(NSString **)errOut issues:(ln_fb_issue_t *)issues maxIssues:(int)maxIssues;
- (BOOL)dispatchEventAtPath:(NSArray<NSNumber *> *)path event:(NSDictionary *)ev;
- (void)handleClickAtPx:(int)px py:(int)py;
- (void)handleKeyEvent:(NSEvent *)event;
- (void)handleScrollDeltaPx:(int)deltaPx;
- (void)toggleAppearance;
- (NSString *)saveScreenshotToPath:(NSString *)path;
@end

@implementation LNSimController

- (instancetype)initWithEngine:(sim_engine_t *)engine {
    self = [super init];
    if (self) {
        _engine = engine;
        _logLines = [NSMutableArray array];
        _focusedNodeIdx = -1;
        _focusedText = [NSMutableString string];
        _focusedPath = [NSMutableArray array];
    }
    return self;
}

- (void)appendLog:(NSString *)line {
    if (!line) return;
    [self.logLines addObject:line];
    if (self.logLines.count > 400) {
        [self.logLines removeObjectAtIndex:0];
    }
}

- (NSString *)handleCapName:(NSString *)name args:(id)argsObj {
    NSString *argsJson = @"null";
    if (argsObj && [NSJSONSerialization isValidJSONObject:argsObj]) {
        NSData *d = [NSJSONSerialization dataWithJSONObject:argsObj options:0 error:nil];
        if (d) argsJson = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"null";
    }
    char custom[4096];
    custom[0] = '\0';
    if (leannative_fb_cap_handler(name.UTF8String, argsJson.UTF8String, custom, sizeof(custom)) == 1) {
        return custom[0] ? [NSString stringWithUTF8String:custom] : @"null";
    }
    if ([name isEqualToString:@"open"] || [name isEqualToString:@"clipboard.set"]) {
        if ([name isEqualToString:@"clipboard.set"] && [argsObj isKindOfClass:[NSDictionary class]]) {
            NSString *txt = argsObj[@"text"] ?: argsObj[@"value"] ?: @"";
            snprintf(self.engine->clipboard, sizeof(self.engine->clipboard), "%s", txt.UTF8String);
        }
        return @"{\"ok\":true}";
    }
    if ([name isEqualToString:@"build"]) return @"{\"debug\":true}";
    if ([name isEqualToString:@"device"]) return @"{\"idiom\":\"phone\"}";
    if ([name isEqualToString:@"appearance"]) {
        if ([argsObj isKindOfClass:[NSDictionary class]]) {
            id dk = argsObj[@"dark"];
            if ([dk isKindOfClass:[NSNumber class]]) {
                self.engine->cfg.dark = [dk boolValue] ? 1 : 0;
            } else {
                NSString *mode = argsObj[@"mode"] ?: argsObj[@"value"] ?: @"";
                if ([mode isEqualToString:@"dark"]) self.engine->cfg.dark = 1;
                else if ([mode isEqualToString:@"light"]) self.engine->cfg.dark = 0;
            }
            ln_fb_set_config(&self.engine->ctx, &self.engine->cfg);
        }
        return @"{\"ok\":true}";
    }
    if ([name isEqualToString:@"conditions"]) {
        return [NSString stringWithFormat:
                @"{\"network\":\"wifi\",\"online\":true,\"lowPower\":false,"
                 "\"thermal\":\"nominal\",\"reduceMotion\":false,\"dark\":%s}",
                self.engine->cfg.dark ? "true" : "false"];
    }
    if ([name isEqualToString:@"clipboard.get"]) {
        NSDictionary *d = @{@"text": [NSString stringWithUTF8String:self.engine->clipboard] ?: @""};
        NSData *jd = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
        return [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] ?: @"{\"text\":\"\"}";
    }
    return @"{\"ok\":false,\"error\":\"unsupported-cap\"}";
}

- (BOOL)absorbReplyCStr:(char *)reply hadCaps:(BOOL *)outHadCaps error:(NSString **)errOut {
    if (outHadCaps) *outHadCaps = NO;
    if (!reply) {
        if (errOut) *errOut = @"Lean runtime returned NULL";
        return NO;
    }
    NSData *data = [NSData dataWithBytes:reply length:strlen(reply)];
    free(reply);
    NSError *jerr = nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jerr];
    if (![root isKindOfClass:[NSDictionary class]]) {
        if (errOut) *errOut = [NSString stringWithFormat:@"invalid Lean JSON: %@", jerr.localizedDescription ?: @"?"];
        return NO;
    }
    NSDictionary *dict = (NSDictionary *)root;
    if ([dict[@"error"] isKindOfClass:[NSString class]]) {
        if (errOut) *errOut = [NSString stringWithFormat:@"lean error: %@ (%@)",
                               dict[@"error"], dict[@"detail"] ?: @""];
        return NO;
    }
    if ([dict[@"seq"] isKindOfClass:[NSNumber class]]) {
        self.engine->seq = [dict[@"seq"] longLongValue];
    }
    id viewObj = dict[@"view"];
    if (viewObj && [NSJSONSerialization isValidJSONObject:viewObj]) {
        NSData *vd = [NSJSONSerialization dataWithJSONObject:viewObj options:0 error:nil];
        if (vd) {
            char *nv = (char *)malloc(vd.length + 1);
            if (nv) {
                memcpy(nv, vd.bytes, vd.length);
                nv[vd.length] = '\0';
                free(self.engine->view_json);
                self.engine->view_json = nv;
                self.engine->view_len = vd.length;
            }
        }
    }
    NSArray *caps = [dict[@"caps"] isKindOfClass:[NSArray class]] ? dict[@"caps"] : nil;
    if (caps.count > 0) {
        if (outHadCaps) *outHadCaps = YES;
        for (id item in caps) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            long long cid = [item[@"id"] longLongValue];
            NSString *cname = [item[@"name"] isKindOfClass:[NSString class]] ? item[@"name"] : @"";
            id cargs = item[@"args"];
            NSString *resJson = [self handleCapName:cname args:cargs];
            [self appendLog:[NSString stringWithFormat:@"CAP #%lld %@ -> %@", cid, cname, resJson]];
            NSString *msg = [NSString stringWithFormat:@"{\"id\":%lld,\"result\":%@}", cid, resJson];
            leannative_cap_result(msg.UTF8String);
        }
    }
    return YES;
}

- (BOOL)drainReply:(char *)initialReply error:(NSString **)errOut {
    BOOL hadCaps = NO;
    if (![self absorbReplyCStr:(initialReply ? initialReply : leannative_drain())
                       hadCaps:&hadCaps error:errOut]) {
        return NO;
    }
    for (int i = 0; i < SIM_MAX_CAP_ROUNDS && hadCaps; i++) {
        if (![self absorbReplyCStr:leannative_drain() hadCaps:&hadCaps error:errOut]) {
            return NO;
        }
    }
    return YES;
}

- (BOOL)renderAndAudit:(NSString **)errOut issues:(ln_fb_issue_t *)issues maxIssues:(int)maxIssues {
    if (!self.engine->view_json) {
        if (errOut) *errOut = @"no view JSON available";
        return NO;
    }
    if (ln_fb_render_wire_json(&self.engine->ctx, self.engine->view_json,
                               (int)self.engine->view_len) != 0) {
        if (errOut) *errOut = [NSString stringWithUTF8String:self.engine->ctx.last_error] ?: @"render failed";
        return NO;
    }
    ln_fb_audit_rules_t rules;
    ln_fb_default_audit_rules(&self.engine->ctx, &rules);
    rules.min_contrast_x10 = 45;
    ln_fb_issue_t localIssues[LN_FB_MAX_ISSUES];
    ln_fb_issue_t *dst = issues ? issues : localIssues;
    int cap = issues ? maxIssues : LN_FB_MAX_ISSUES;
    int cnt = ln_fb_audit_visual(&self.engine->ctx, &rules, dst, cap);
    self.engine->last_issues = cnt;
    size_t fbBytes = (size_t)self.engine->cfg.width_px * (size_t)self.engine->cfg.height_px * sizeof(uint32_t);
    self.engine->fb_hash = sim_fnv1a64(self.engine->fb, fbBytes);
    self.engine->frame_id++;
    if (self.onStateChanged) self.onStateChanged();
    return YES;
}

- (BOOL)bootAndStart:(NSString **)errOut {
    if (leannative_boot() != 0) {
        if (errOut) *errOut = @"leannative_boot() failed";
        return NO;
    }
    return [self resetApp:errOut];
}

- (BOOL)resetApp:(NSString **)errOut {
    self.hasFocusedField = NO;
    self.focusedNodeIdx = -1;
    [self.focusedPath removeAllObjects];
    [self.focusedText setString:@""];
    ln_fb_set_focus(&self.engine->ctx, NULL, 0);
    if (![self drainReply:leannative_start() error:errOut]) return NO;
    if (![self renderAndAudit:errOut issues:NULL maxIssues:0]) return NO;
    [self appendLog:[NSString stringWithFormat:@"START seq=%lld issues=%d nodes=%d glyphs=%d hash=0x%016llx",
                     (long long)self.engine->seq, self.engine->last_issues,
                     self.engine->ctx.node_count, self.engine->ctx.glyph_count,
                     (unsigned long long)self.engine->fb_hash]];
    return YES;
}

- (BOOL)dispatchEventAtPath:(NSArray<NSNumber *> *)path event:(NSDictionary *)ev {
    NSDictionary *payload = @{
        @"seq": @(self.engine->seq),
        @"path": path ?: @[],
        @"event": ev ?: @{},
    };
    NSData *d = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!d) return NO;
    NSString *jsonStr = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    [self appendLog:[NSString stringWithFormat:@"EVT path=%@ %@", [path componentsJoinedByString:@"."],
                     ev[@"k"] ?: @"?"]];
    NSString *err = nil;
    if (![self drainReply:leannative_event(jsonStr.UTF8String) error:&err]) {
        [self appendLog:[NSString stringWithFormat:@"ERR %@", err ?: @"event failed"]];
        return NO;
    }
    if (![self renderAndAudit:&err issues:NULL maxIssues:0]) {
        [self appendLog:[NSString stringWithFormat:@"ERR %@", err ?: @"render failed"]];
        return NO;
    }
    [self appendLog:[NSString stringWithFormat:@"FRM #%u issues=%d hash=0x%016llx",
                     self.engine->frame_id, self.engine->last_issues,
                     (unsigned long long)self.engine->fb_hash]];
    return YES;
}

- (void)handleClickAtPx:(int)px py:(int)py {
    if (self.engine->cfg.safe_top_px > 0 && py < self.engine->cfg.safe_top_px) {
        [self appendLog:[NSString stringWithFormat:@"EL2 BAND tap (%d,%d) ignored (trusted y < %d)",
                         px, py, self.engine->cfg.safe_top_px]];
        if (self.onStateChanged) self.onStateChanged();
        return;
    }
    int idx = ln_fb_hit_test(&self.engine->ctx, px, py);
    if (idx < 0) {
        self.hasFocusedField = NO;
        ln_fb_set_focus(&self.engine->ctx, NULL, 0);
        [self appendLog:[NSString stringWithFormat:@"HIT (%d,%d) -> none", px, py]];
        (void)[self renderAndAudit:nil issues:NULL maxIssues:0];
        return;
    }
    const ln_fb_node_t *nd = &self.engine->ctx.nodes[idx];
    NSMutableArray<NSNumber *> *path = [NSMutableArray arrayWithCapacity:(NSUInteger)nd->wire_path_len];
    for (int i = 0; i < nd->wire_path_len; i++) [path addObject:@(nd->wire_path[i])];
    NSString *role = [NSString stringWithUTF8String:nd->role] ?: @"";
    NSString *label = [NSString stringWithUTF8String:nd->label] ?: @"";
    [self appendLog:[NSString stringWithFormat:@"HIT (%d,%d) -> %@ \"%@\"", px, py, role, label]];

    if ([role isEqualToString:@"field"] || [role isEqualToString:@"secureField"] ||
        [role isEqualToString:@"textArea"]) {
        self.hasFocusedField = YES;
        self.focusedNodeIdx = idx;
        [self.focusedPath setArray:path];
        [self.focusedText setString:[NSString stringWithUTF8String:nd->value] ?: @""];
        if ([role isEqualToString:@"secureField"]) [self.focusedText setString:@""];
        ln_fb_set_focus(&self.engine->ctx, nd->wire_path, nd->wire_path_len);
        (void)[self renderAndAudit:nil issues:NULL maxIssues:0];
        return;
    }
    self.hasFocusedField = NO;
    ln_fb_set_focus(&self.engine->ctx, NULL, 0);

    if ([role isEqualToString:@"button"] || [role isEqualToString:@"share"] ||
        [role isEqualToString:@"link"]) {
        [self dispatchEventAtPath:path event:@{@"k": @"click"}];
    } else if ([role isEqualToString:@"toggle"] || [role isEqualToString:@"disclosure"]) {
        BOOL curOn = [role isEqualToString:@"disclosure"] ? (nd->expanded != 0) : (nd->toggle_on != 0);
        [self dispatchEventAtPath:path event:@{@"k": @"toggle", @"value": @(!curOn)}];
    } else if ([role isEqualToString:@"tab"]) {
        [self dispatchEventAtPath:path event:@{@"k": @"select", @"value": @(nd->tab_index)}];
    } else if ([role isEqualToString:@"picker"] && nd->option_count > 0) {
        int nextOpt = (nd->option_selected + 1) % nd->option_count;
        [self dispatchEventAtPath:path event:@{@"k": @"select", @"value": @(nextOpt)}];
    } else if ([role isEqualToString:@"stepper"]) {
        int d = ln_fb_stepper_hit_delta(&self.engine->ctx, idx, px, py);
        if (d != 0) {
            int nv = nd->stepper_val + d;
            if (nv < nd->stepper_lo) nv = nd->stepper_lo;
            if (nv > nd->stepper_hi) nv = nd->stepper_hi;
            [self dispatchEventAtPath:path event:@{@"k": @"select", @"value": @(nv)}];
        }
    } else if ([role isEqualToString:@"navBack"]) {
        [self dispatchEventAtPath:path event:@{@"k": @"dismiss"}];
    }
}

- (void)handleKeyEvent:(NSEvent *)event {
    if (!self.hasFocusedField || self.focusedPath.count == 0) return;
    NSString *chars = event.characters;
    if (!chars || chars.length == 0) return;
    unichar c = [chars characterAtIndex:0];
    if (c == '\r' || c == '\n') {
        [self dispatchEventAtPath:[self.focusedPath copy] event:@{@"k": @"submit"}];
        return;
    }
    if (c == 0x7F || c == NSDeleteFunctionKey) {
        if (self.focusedText.length > 0) {
            [self.focusedText deleteCharactersInRange:NSMakeRange(self.focusedText.length - 1, 1)];
        }
    } else if (c >= 0x20 && c < 0xF700) {
        [self.focusedText appendString:chars];
    } else {
        return;
    }
    [self dispatchEventAtPath:[self.focusedPath copy]
                        event:@{@"k": @"input", @"value": [self.focusedText copy]}];
}

- (void)handleScrollDeltaPx:(int)deltaPx {
    if (deltaPx == 0) return;
    ln_fb_set_scroll(&self.engine->ctx, deltaPx);
    size_t fbBytes = (size_t)self.engine->cfg.width_px * (size_t)self.engine->cfg.height_px * sizeof(uint32_t);
    self.engine->fb_hash = sim_fnv1a64(self.engine->fb, fbBytes);
    if (self.onStateChanged) self.onStateChanged();
}

- (void)toggleAppearance {
    self.engine->cfg.dark = self.engine->cfg.dark ? 0 : 1;
    ln_fb_set_config(&self.engine->ctx, &self.engine->cfg);
    [self appendLog:[NSString stringWithFormat:@"THEME -> %s", self.engine->cfg.dark ? "dark" : "light"]];
    (void)[self renderAndAudit:nil issues:NULL maxIssues:0];
}

- (NSString *)saveScreenshotToPath:(NSString *)path {
    NSError *err = nil;
    if (sim_save_png(self.engine, path, &err)) {
        [self appendLog:[NSString stringWithFormat:@"PNG saved -> %@", path]];
    } else {
        [self appendLog:[NSString stringWithFormat:@"PNG error: %@", err.localizedDescription ?: @"?"]];
    }
    if (self.onStateChanged) self.onStateChanged();
    return path;
}

@end

@interface LNPhoneCanvasView : NSView
@property (nonatomic, strong) LNSimController *controller;
@end

@implementation LNPhoneCanvasView

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    sim_engine_t *e = self.controller.engine;
    if (!e || !e->fb) return;

    NSRect bounds = self.bounds;
    [[NSColor colorWithSRGBRed:0.06 green:0.08 blue:0.12 alpha:1.0] setFill];
    NSRectFill(bounds);

    size_t w = (size_t)e->cfg.width_px;
    size_t h = (size_t)e->cfg.height_px;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, e->fb, w * h * 4, NULL);
    CGImageRef img = CGImageCreate(
        w, h, 8, 32, w * 4, cs,
        kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Host,
        dp, NULL, true, kCGRenderingIntentDefault);
    if (img) {
        CGContextRef cg = [[NSGraphicsContext currentContext] CGContext];
        CGContextSaveGState(cg);
        CGContextTranslateCTM(cg, 0, bounds.size.height);
        CGContextScaleCTM(cg, 1.0, -1.0);
        CGContextSetInterpolationQuality(cg, kCGInterpolationHigh);
        CGContextDrawImage(cg, CGRectMake(0, 0, bounds.size.width, bounds.size.height), img);
        CGContextRestoreGState(cg);
        CGImageRelease(img);
    }
    CGDataProviderRelease(dp);
    CGColorSpaceRelease(cs);

    /* Subtle split-trust EL2 overlay band painted strictly in AppKit (never mutates ctx.fb). */
    if (e->cfg.safe_top_px > 0) {
        CGFloat bandH = bounds.size.height * ((CGFloat)e->cfg.safe_top_px / (CGFloat)e->cfg.height_px);
        NSRect bandRect = NSMakeRect(0, 0, bounds.size.width, bandH);
        [[NSColor colorWithSRGBRed:0.02 green:0.16 blue:0.14 alpha:0.86] setFill];
        NSRectFillUsingOperation(bandRect, NSCompositingOperationSourceOver);
        [[NSColor colorWithSRGBRed:0.0 green:1.0 blue:0.61 alpha:0.55] setFill];
        NSRectFill(NSMakeRect(0, bandH - 1.0, bounds.size.width, 1.0));
        NSString *label = [NSString stringWithFormat:@"EL2 SILO · TRUSTED BAND [0, %d)", e->cfg.safe_top_px];
        NSDictionary *attrs = @{
            NSFontAttributeName: [NSFont monospacedSystemFontOfSize:10.0 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName: [NSColor colorWithSRGBRed:0.55 green:1.0 blue:0.82 alpha:1.0],
        };
        NSSize sz = [label sizeWithAttributes:attrs];
        [label drawAtPoint:NSMakePoint((bounds.size.width - sz.width) * 0.5,
                                       (bandH - sz.height) * 0.5)
            withAttributes:attrs];
    }
}

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    sim_engine_t *e = self.controller.engine;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (self.bounds.size.width <= 0 || self.bounds.size.height <= 0) return;
    int px = (int)lrint((p.x / self.bounds.size.width) * (double)e->cfg.width_px);
    int py = (int)lrint((p.y / self.bounds.size.height) * (double)e->cfg.height_px);
    [self.controller handleClickAtPx:px py:py];
}

- (void)keyDown:(NSEvent *)event {
    [self.controller handleKeyEvent:event];
}

- (void)scrollWheel:(NSEvent *)event {
    sim_engine_t *e = self.controller.engine;
    double dy = event.scrollingDeltaY;
    if (event.hasPreciseScrollingDeltas) {
        [self.controller handleScrollDeltaPx:(int)lrint(-dy * e->cfg.scale)];
    } else {
        [self.controller handleScrollDeltaPx:(int)lrint(-dy * 24.0 * e->cfg.scale)];
    }
}

@end

@interface LNSimAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) LNSimController *controller;
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) LNPhoneCanvasView *canvas;
@property (nonatomic, strong) NSTextField *auditLabel;
@property (nonatomic, strong) NSTextView *logView;
@end

@implementation LNSimAppDelegate

- (void)refreshUI {
    [self.canvas setNeedsDisplay:YES];
    sim_engine_t *e = self.controller.engine;
    if (e->last_issues == 0) {
        self.auditLabel.stringValue = @"Audit 4.5:1: 0 issues";
        self.auditLabel.textColor = [NSColor systemGreenColor];
    } else {
        self.auditLabel.stringValue = [NSString stringWithFormat:@"Audit 4.5:1: %d issues", e->last_issues];
        self.auditLabel.textColor = [NSColor systemRedColor];
    }
    NSString *fullLog = [self.controller.logLines componentsJoinedByString:@"\n"];
    self.logView.string = fullLog ?: @"";
    [self.logView scrollRangeToVisible:NSMakeRange(fullLog.length, 0)];
}

- (void)onToggleTheme:(id)sender {
    (void)sender;
    [self.controller toggleAppearance];
}

- (void)onSavePng:(id)sender {
    (void)sender;
    [self.controller saveScreenshotToPath:@"/tmp/fb-sim-shot.png"];
}

- (void)onReset:(id)sender {
    (void)sender;
    NSString *err = nil;
    if (![self.controller resetApp:&err]) {
        [self.controller appendLog:[NSString stringWithFormat:@"RESET ERR: %@", err ?: @"?"]];
        [self refreshUI];
    }
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    sim_engine_t *e = self.controller.engine;
    CGFloat maxCanvasH = 880.0;
    CGFloat aspect = (CGFloat)e->cfg.width_px / (CGFloat)e->cfg.height_px;
    CGFloat canvasH = maxCanvasH;
    CGFloat canvasW = round(canvasH * aspect);
    CGFloat inspW = 380.0;
    CGFloat pad = 16.0;
    CGFloat winW = canvasW + inspW + pad * 3.0;
    CGFloat winH = canvasH + pad * 2.0;

    NSRect frame = NSMakeRect(120, 80, winW, winH);
    NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable;
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:style
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.title = @"Silo / LeanNative FramebufferShell Simulator";
    NSView *content = self.window.contentView;

    self.canvas = [[LNPhoneCanvasView alloc] initWithFrame:NSMakeRect(pad, pad, canvasW, canvasH)];
    self.canvas.controller = self.controller;
    [content addSubview:self.canvas];

    CGFloat rx = pad * 2.0 + canvasW;
    CGFloat topY = winH - pad;

    NSButton *themeBtn = [NSButton buttonWithTitle:@"Dark / Light" target:self action:@selector(onToggleTheme:)];
    themeBtn.frame = NSMakeRect(rx, topY - 30, 118, 28);
    [content addSubview:themeBtn];

    NSButton *saveBtn = [NSButton buttonWithTitle:@"Save PNG" target:self action:@selector(onSavePng:)];
    saveBtn.frame = NSMakeRect(rx + 126, topY - 30, 108, 28);
    [content addSubview:saveBtn];

    NSButton *resetBtn = [NSButton buttonWithTitle:@"Reset" target:self action:@selector(onReset:)];
    resetBtn.frame = NSMakeRect(rx + 242, topY - 30, 82, 28);
    [content addSubview:resetBtn];

    self.auditLabel = [NSTextField labelWithString:@"Audit 4.5:1: --"];
    self.auditLabel.frame = NSMakeRect(rx, topY - 62, inspW, 22);
    self.auditLabel.font = [NSFont monospacedSystemFontOfSize:12.0 weight:NSFontWeightSemibold];
    [content addSubview:self.auditLabel];

    CGFloat logH = winH - pad * 2.0 - 74.0;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(rx, pad, inspW, logH)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    self.logView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, inspW, logH)];
    self.logView.editable = NO;
    self.logView.font = [NSFont monospacedSystemFontOfSize:11.0 weight:NSFontWeightRegular];
    scroll.documentView = self.logView;
    [content addSubview:scroll];

    __weak typeof(self) weakSelf = self;
    self.controller.onStateChanged = ^{
        [weakSelf refreshUI];
    };
    [self refreshUI];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

@end

int main(int argc, char **argv) {
    @autoreleasepool {
        BOOL smokeTest = NO;
        NSString *smokeOutPath = nil;
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--smoke-test") == 0) {
                smokeTest = YES;
                if (i + 1 < argc && argv[i + 1][0] != '-') {
                    smokeOutPath = [NSString stringWithUTF8String:argv[++i]];
                }
            }
        }

        sim_engine_t engine;
        if (sim_engine_init(&engine) != 0) return 1;

        LNSimController *ctrl = [[LNSimController alloc] initWithEngine:&engine];
        NSString *err = nil;
        if (![ctrl bootAndStart:&err]) {
            fprintf(stderr, "fb-sim: boot/start failed: %s\n", err.UTF8String ?: "unknown");
            sim_engine_free(&engine);
            return 1;
        }

        if (smokeTest) {
            ln_fb_issue_t issues[LN_FB_MAX_ISSUES];
            if (![ctrl renderAndAudit:&err issues:issues maxIssues:LN_FB_MAX_ISSUES]) {
                fprintf(stderr, "fb-sim smoke-test FAIL: %s\n", err.UTF8String ?: "render failed");
                sim_engine_free(&engine);
                return 1;
            }
            if (engine.last_issues != 0 || engine.ctx.node_count <= 0 || engine.ctx.glyph_count <= 0) {
                fprintf(stderr, "fb-sim smoke-test FAIL: issues=%d nodes=%d glyphs=%d\n",
                        engine.last_issues, engine.ctx.node_count, engine.ctx.glyph_count);
                for (int i = 0; i < engine.last_issues && i < LN_FB_MAX_ISSUES; i++) {
                    fprintf(stderr, "  [%s] %s: %s\n",
                            issues[i].kind, issues[i].label, issues[i].detail);
                }
                sim_engine_free(&engine);
                return 1;
            }
            if (smokeOutPath) {
                NSError *perr = nil;
                if (!sim_save_png(&engine, smokeOutPath, &perr)) {
                    fprintf(stderr, "fb-sim smoke-test FAIL: png write failed: %s\n",
                            perr.localizedDescription.UTF8String ?: "unknown");
                    sim_engine_free(&engine);
                    return 1;
                }
            }
            printf("fb-sim smoke-test: PASS (%dx%d@%.1f, issues=0, nodes=%d, glyphs=%d, fb_hash=0x%016llx)\n",
                   engine.cfg.width_px, engine.cfg.height_px, engine.cfg.scale,
                   engine.ctx.node_count, engine.ctx.glyph_count,
                   (unsigned long long)engine.fb_hash);
            sim_engine_free(&engine);
            return 0;
        }

        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        LNSimAppDelegate *del = [[LNSimAppDelegate alloc] init];
        del.controller = ctrl;
        app.delegate = del;
        [app run];
        sim_engine_free(&engine);
        return 0;
    }
}
