// Reference-count and COW unit tests for ln/rt/mini_supp.c linked against lean-silicon's MiniRt.
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

typedef struct { int32_t rc; uint16_t cs_sz; uint8_t other, tag; } O;
typedef struct { O h; O *f[]; } Ctor;
typedef struct { O h; void *fun; uint16_t arity, nfixed; O *f[]; } Clo;
typedef struct { O h; size_t size, cap; O *f[]; } Arr;
typedef struct { O h; size_t size, cap; uint8_t d[]; } SArr;
typedef struct { O h; size_t size, cap, len; char d[]; } Str;

extern uint64_t rt_live;
extern O *lean_alloc_object(size_t);
extern O *lean_alloc_sarray(unsigned, size_t, size_t);
extern void lean_dec_ref_cold(O *);
extern O *lean_byte_array_push(O *, uint8_t);
extern O *lean_byte_array_copy_slice(O *, O *, O *, O *, O *, uint8_t);
extern O *lean_mk_string_unchecked(const char *, size_t, size_t);
extern O *lean_string_to_utf8(O *);
extern O *lean_string_mk(O *);
extern O *lean_string_append(O *, O *);
extern O *lean_array_mk(O *);
extern O *lean_array_push(O *, O *);
extern O *lean_array_to_list(O *);
extern O *lean_int_neg_succ_of_nat(O *);
extern int32_t rt_utf8_strict(uint32_t, uint32_t, uint32_t, uint32_t, size_t);
extern void lean_internal_panic_unreachable(void);

#define BOX(n) ((O *)(uintptr_t)(((size_t)(n) << 1) | 1))

#define CHECK(cond, msg) do { \
  if (!(cond)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, msg); \
    exit(1); \
  } \
} while (0)

static O *mk_ctor1(uint8_t tag, O *child) {
  Ctor *c = (Ctor *)lean_alloc_object(sizeof(Ctor) + sizeof(O *));
  c->h.rc = 1; c->h.cs_sz = 0; c->h.other = 1; c->h.tag = tag;
  c->f[0] = child;
  return &c->h;
}

static O *mk_cons(uint32_t ch, O *tail) {
  Ctor *c = (Ctor *)lean_alloc_object(sizeof(Ctor) + 2 * sizeof(O *));
  c->h.rc = 1; c->h.cs_sz = 0; c->h.other = 2; c->h.tag = 1;
  c->f[0] = BOX(ch);
  c->f[1] = tail;
  return &c->h;
}

static O *mk_clo1(O *captured) {
  Clo *c = (Clo *)lean_alloc_object(sizeof(Clo) + sizeof(O *));
  c->h.rc = 1; c->h.cs_sz = 0; c->h.other = 0; c->h.tag = 245;
  c->fun = NULL; c->arity = 2; c->nfixed = 1;
  c->f[0] = captured;
  return &c->h;
}

static O *mk_arr2(O *a, O *b) {
  Arr *r = (Arr *)lean_alloc_object(sizeof(Arr) + 2 * sizeof(O *));
  r->h.rc = 1; r->h.cs_sz = 0; r->h.other = 0; r->h.tag = 246;
  r->size = 2; r->cap = 2;
  r->f[0] = a; r->f[1] = b;
  return &r->h;
}

static O *mk_bytes(const uint8_t *data, size_t size, size_t cap) {
  SArr *a = (SArr *)lean_alloc_sarray(1, size, cap);
  for (size_t i = 0; i < size; i++) a->d[i] = data[i];
  return &a->h;
}

static void test_dec_ref_cold(void) {
  // Scalar and persistent objects are untouched.
  lean_dec_ref_cold(BOX(42));
  CHECK(rt_live == 0, "scalar dec changed rt_live");

  O *pers = mk_ctor1(0, BOX(7));
  pers->rc = 0;
  uint64_t live_pers = rt_live;
  lean_dec_ref_cold(pers);
  CHECK(rt_live == live_pers, "persistent dec freed object");
  // Restore rc to 1 so we can free it cleanly.
  pers->rc = 1;
  lean_dec_ref_cold(pers);
  CHECK(rt_live == 0, "restored persistent object leaked");

  // Mixed ctor -> closure -> array -> shared leaf graph.
  O *leaf = lean_mk_string_unchecked("leaf", 4, 4);
  leaf->rc = 2;
  O *arr = mk_arr2(leaf, mk_ctor1(0, BOX(1)));
  O *clo = mk_clo1(arr);
  O *root = mk_ctor1(0, clo);
  root->rc = 2;
  lean_dec_ref_cold(root);
  CHECK(root->rc == 1 && leaf->rc == 2, "shared root dec did not decrement properly");
  lean_dec_ref_cold(root);
  CHECK(rt_live == 1 && leaf->rc == 1, "shared leaf not preserved with rc == 1");
  lean_dec_ref_cold(leaf);
  CHECK(rt_live == 0, "leaf leaked");

  // Deep chain (50,000 nodes) verifies iterative drop with no stack overflow.
  O *chain = BOX(0);
  for (int i = 0; i < 50000; i++) chain = mk_ctor1(0, chain);
  CHECK(rt_live == 50000, "chain allocation count mismatch");
  lean_dec_ref_cold(chain);
  CHECK(rt_live == 0, "deep chain leaked");
}

static void test_byte_array_push(void) {
  // Exclusive in-place push.
  const uint8_t init[2] = { 10, 20 };
  O *a = mk_bytes(init, 2, 4);
  O *b = lean_byte_array_push(a, 30);
  CHECK(b == a, "exclusive push with spare capacity reallocated");
  CHECK(((SArr *)b)->size == 3 && ((SArr *)b)->d[2] == 30, "exclusive push content wrong");

  // Exclusive growth push.
  O *c = lean_byte_array_push(b, 40);
  O *d = lean_byte_array_push(c, 50);
  CHECK(d != c, "exclusive push at full capacity did not grow");
  CHECK(((SArr *)d)->size == 5 && ((SArr *)d)->d[4] == 50, "grown push content wrong");

  // Shared COW push leaves original unchanged and decrements its rc.
  d->rc = 2;
  O *e = lean_byte_array_push(d, 99);
  CHECK(e != d, "shared push mutated in place");
  CHECK(d->rc == 1 && ((SArr *)d)->size == 5 && ((SArr *)d)->d[0] == 10, "shared original corrupted");
  CHECK(((SArr *)e)->size == 6 && ((SArr *)e)->d[5] == 99, "shared copy wrong");
  lean_dec_ref_cold(d);
  lean_dec_ref_cold(e);
  CHECK(rt_live == 0, "byte_array_push leaked");
}

static void test_byte_array_copy_slice(void) {
  const uint8_t src_data[5] = { 1, 2, 3, 4, 5 };
  const uint8_t dst_data[3] = { 9, 9, 9 };
  O *src = mk_bytes(src_data, 5, 5);
  O *dst = mk_bytes(dst_data, 3, 8);

  // Exclusive in-place copy_slice (src is borrowed).
  O *r1 = lean_byte_array_copy_slice(src, BOX(1), dst, BOX(2), BOX(3), 0);
  CHECK(r1 == dst, "exclusive copy_slice with capacity reallocated");
  CHECK(src->rc == 1, "borrowed src rc changed");
  CHECK(((SArr *)r1)->size == 5, "copy_slice size wrong");
  const uint8_t exp1[5] = { 9, 9, 2, 3, 4 };
  CHECK(memcmp(((SArr *)r1)->d, exp1, 5) == 0, "exclusive copy_slice bytes wrong");

  // Shared COW copy_slice with growth and clamped length.
  r1->rc = 2;
  O *r2 = lean_byte_array_copy_slice(src, BOX(2), r1, BOX(99), BOX(99), 0);
  CHECK(r2 != r1, "shared copy_slice mutated in place");
  CHECK(r1->rc == 1 && ((SArr *)r1)->size == 5, "shared dst rc/size corrupted");
  CHECK(((SArr *)r2)->size == 8, "clamped copy_slice size wrong");
  const uint8_t exp2[8] = { 9, 9, 2, 3, 4, 3, 4, 5 };
  CHECK(memcmp(((SArr *)r2)->d, exp2, 8) == 0, "shared copy_slice bytes wrong");

  // Out-of-bounds src offset returns dst unchanged.
  O *r3 = lean_byte_array_copy_slice(src, BOX(5), r2, BOX(0), BOX(2), 0);
  CHECK(r3 == r2 && ((SArr *)r3)->size == 8, "oob copy_slice changed dst");

  // Zero-length copy returns dst unchanged.
  O *r4 = lean_byte_array_copy_slice(src, BOX(0), r3, BOX(0), BOX(0), 0);
  CHECK(r4 == r3 && ((SArr *)r4)->size == 8, "zero-len copy_slice changed dst");

  // Self-copy with growth reallocation (src == dst, rc == 1, cap == size): must not UAF src.
  const uint8_t self_init[4] = { 1, 2, 3, 4 };
  O *self1 = mk_bytes(self_init, 4, 4);
  O *self2 = lean_byte_array_copy_slice(self1, BOX(1), self1, BOX(4), BOX(3), 0);
  CHECK(self2 != self1 && ((SArr *)self2)->size == 7, "self copy_slice growth size wrong");
  const uint8_t exp_self2[7] = { 1, 2, 3, 4, 2, 3, 4 };
  CHECK(memcmp(((SArr *)self2)->d, exp_self2, 7) == 0, "self copy_slice growth bytes wrong");

  // Self-copy overlapping in place (dn > so).
  O *self3 = lean_byte_array_copy_slice(self2, BOX(0), self2, BOX(2), BOX(4), 0);
  CHECK(self3 == self2 && ((SArr *)self3)->size == 7, "self overlap copy_slice reallocated");
  const uint8_t exp_self3[7] = { 1, 2, 1, 2, 3, 4, 4 };
  CHECK(memcmp(((SArr *)self3)->d, exp_self3, 7) == 0, "self overlap copy_slice bytes wrong");

  lean_dec_ref_cold(self3);
  lean_dec_ref_cold(r1);
  lean_dec_ref_cold(r4);
  lean_dec_ref_cold(src);
  CHECK(rt_live == 0, "byte_array_copy_slice leaked");
}

static void test_string_to_utf8(void) {
  // Exclusive string consumed.
  O *s1 = lean_mk_string_unchecked("hé", 3, 2);
  O *b1 = lean_string_to_utf8(s1);
  const uint8_t exp[3] = { 'h', 0xc3, 0xa9 };
  CHECK(((SArr *)b1)->size == 3 && memcmp(((SArr *)b1)->d, exp, 3) == 0, "exclusive to_utf8 wrong");
  lean_dec_ref_cold(b1);
  CHECK(rt_live == 0, "exclusive to_utf8 leaked");

  // Shared string decremented, not freed.
  O *s2 = lean_mk_string_unchecked("", 0, 0);
  s2->rc = 2;
  O *b2 = lean_string_to_utf8(s2);
  CHECK(s2->rc == 1 && ((SArr *)b2)->size == 0, "shared empty to_utf8 wrong");
  lean_dec_ref_cold(b2);
  lean_dec_ref_cold(s2);
  CHECK(rt_live == 0, "shared to_utf8 leaked");
}

static void test_string_mk(void) {
  // Empty list.
  O *e = lean_string_mk(BOX(0));
  CHECK(((Str *)e)->size == 1 && ((Str *)e)->len == 0 && ((Str *)e)->d[0] == 0, "empty string_mk wrong");
  lean_dec_ref_cold(e);
  CHECK(rt_live == 0, "empty string_mk leaked");

  // 1-, 2-, 3-, and 4-byte UTF-8 codepoints: 'A', U+00E9, U+20AC, U+1D11E.
  O *tail = mk_cons(0x1D11E, BOX(0));
  tail->rc = 2; // Share tail to verify COW / refcount decrement.
  O *list = mk_cons('A', mk_cons(0x00E9, mk_cons(0x20AC, tail)));
  O *s = lean_string_mk(list);
  const char exp[] = { 'A', (char)0xc3, (char)0xa9, (char)0xe2, (char)0x82, (char)0xac,
                       (char)0xf0, (char)0x9d, (char)0x84, (char)0x9e, 0 };
  CHECK(((Str *)s)->len == 4 && ((Str *)s)->size == sizeof(exp), "utf8 string_mk lengths wrong");
  CHECK(memcmp(((Str *)s)->d, exp, sizeof(exp)) == 0, "utf8 string_mk bytes wrong");
  CHECK(tail->rc == 1, "shared tail rc not decremented");
  lean_dec_ref_cold(s);
  lean_dec_ref_cold(tail);
  CHECK(rt_live == 0, "string_mk leaked");
}

static void test_string_append(void) {
  // Exclusive growth append (second arg is borrowed).
  O *a = lean_mk_string_unchecked("ab", 2, 2);
  O *b = lean_mk_string_unchecked("cde", 3, 3);
  O *c = lean_string_append(a, b);
  CHECK(b->rc == 1, "borrowed append rhs rc changed");
  CHECK(((Str *)c)->size == 6 && ((Str *)c)->len == 5 && strcmp(((Str *)c)->d, "abcde") == 0,
        "grown string_append wrong");

  // Exclusive in-place append (alloc_str doubled cap to 12).
  O *d = lean_string_append(c, b);
  CHECK(d == c, "exclusive string_append with spare capacity reallocated");
  CHECK(((Str *)d)->size == 9 && ((Str *)d)->len == 8 && strcmp(((Str *)d)->d, "abcdecde") == 0,
        "in-place string_append wrong");

  // Shared COW append leaves original untouched.
  d->rc = 2;
  O *e = lean_string_append(d, b);
  CHECK(e != d, "shared string_append mutated in place");
  CHECK(d->rc == 1 && strcmp(((Str *)d)->d, "abcdecde") == 0, "shared append original corrupted");
  CHECK(strcmp(((Str *)e)->d, "abcdecdecde") == 0 && ((Str *)e)->len == 11, "shared append result wrong");

  // Empty append (including when shared).
  O *empty = lean_mk_string_unchecked("", 0, 0);
  O *f = lean_string_append(e, empty);
  CHECK(f == e && strcmp(((Str *)f)->d, "abcdecdecde") == 0 && ((Str *)f)->len == 11, "empty append wrong");

  // Self-append: reallocating and in-place (must preserve NUL terminator).
  O *self_a = lean_mk_string_unchecked("hi", 2, 2);
  O *self_b = lean_string_append(self_a, self_a);
  CHECK(((Str *)self_b)->size == 5 && ((Str *)self_b)->len == 4 &&
        strcmp(((Str *)self_b)->d, "hihi") == 0 && ((Str *)self_b)->d[4] == 0,
        "reallocating self string_append wrong");
  // self_b has cap == 10 >= 9, so appending self_b to itself runs in place!
  O *self_c = lean_string_append(self_b, self_b);
  CHECK(self_c == self_b && ((Str *)self_c)->size == 9 && ((Str *)self_c)->len == 8 &&
        strcmp(((Str *)self_c)->d, "hihihihi") == 0 && ((Str *)self_c)->d[8] == 0,
        "in-place self string_append corrupted NUL or bytes");

  lean_dec_ref_cold(self_c);
  lean_dec_ref_cold(d);
  lean_dec_ref_cold(f);
  lean_dec_ref_cold(b);
  lean_dec_ref_cold(empty);
  CHECK(rt_live == 0, "string_append leaked");
}

static void test_panic_unreachable(void) {
  int pfd[2];
  CHECK(pipe(pfd) == 0, "pipe failed");
  pid_t pid = fork();
  CHECK(pid >= 0, "fork failed");
  if (pid == 0) {
    close(pfd[0]);
    dup2(pfd[1], STDERR_FILENO);
    close(pfd[1]);
    lean_internal_panic_unreachable();
    _exit(99);
  }
  close(pfd[1]);
  char buf[128];
  ssize_t n = read(pfd[0], buf, sizeof(buf) - 1);
  close(pfd[0]);
  buf[n > 0 ? n : 0] = 0;
  int status = 0;
  CHECK(waitpid(pid, &status, 0) == pid, "waitpid failed");
  CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 3, "panic_unreachable exit code != 3");
  CHECK(strcmp(buf, "stop: unreachable\n") == 0, "panic_unreachable stderr mismatch");
}

static void test_array_push_to_list(void) {
  // Exclusive push with growth, then COW shared push, then array_to_list on both exclusive and shared.
  O *a = lean_array_mk(BOX(0));
  O *s1 = lean_mk_string_unchecked("one", 3, 3);
  O *s2 = lean_mk_string_unchecked("two", 3, 3);
  O *s3 = lean_mk_string_unchecked("three", 5, 5);
  a = lean_array_push(a, s1);
  a = lean_array_push(a, s2);
  CHECK(((Arr *)a)->size == 2 && ((Arr *)a)->f[0] == s1 && ((Arr *)a)->f[1] == s2,
        "exclusive array_push wrong");

  // Shared COW push leaves original intact and increments element refcounts.
  a->rc = 2;
  O *b = lean_array_push(a, s3);
  CHECK(b != a && a->rc == 1 && ((Arr *)a)->size == 2 && ((Arr *)b)->size == 3,
        "shared array_push COW wrong");
  CHECK(s1->rc == 2 && s2->rc == 2 && s3->rc == 1, "shared array_push element rc wrong");

  // Shared array_to_list preserves array and increments elements.
  a->rc = 2;
  O *la = lean_array_to_list(a);
  CHECK(a->rc == 1 && ((Ctor *)la)->f[0] == s1 && ((Ctor *)((Ctor *)la)->f[1])->f[0] == s2,
        "shared array_to_list wrong");

  // Exclusive array_to_list consumes array without leaking.
  O *lb = lean_array_to_list(b);
  CHECK(((Ctor *)lb)->f[0] == s1 && ((Ctor *)((Ctor *)((Ctor *)lb)->f[1])->f[1])->f[0] == s3,
        "exclusive array_to_list wrong");

  lean_dec_ref_cold(la);
  lean_dec_ref_cold(lb);
  lean_dec_ref_cold(a);
  CHECK(rt_live == 0, "array_push / array_to_list leaked");
}

static void test_int_neg_succ(void) {
  O *m1 = lean_int_neg_succ_of_nat(BOX(0));
  O *m2 = lean_int_neg_succ_of_nat(BOX(1));
  O *m42 = lean_int_neg_succ_of_nat(BOX(41));
  CHECK((int32_t)((uintptr_t)m1 >> 1) == -1, "neg_succ 0 != -1");
  CHECK((int32_t)((uintptr_t)m2 >> 1) == -2, "neg_succ 1 != -2");
  CHECK((int32_t)((uintptr_t)m42 >> 1) == -42, "neg_succ 41 != -42");
  CHECK(rt_live == 0, "int_neg_succ allocated heap");
}

static void test_utf8_strict(void) {
  // Valid 1-, 2-, 3-, 4-byte UTF-8 sequences.
  CHECK(rt_utf8_strict('A', 0, 0, 0, 1) == 1, "1-byte ASCII");
  CHECK(rt_utf8_strict(0xCE, 0xB1, 0, 0, 2) == 2, "2-byte alpha");
  CHECK(rt_utf8_strict(0xE2, 0x88, 0x92, 0, 3) == 3, "3-byte minus");
  CHECK(rt_utf8_strict(0xF0, 0x9D, 0x84, 0x9E, 4) == 4, "4-byte treble clef");
  // Rejected: overlong, surrogate, >U+10FFFF, truncated, stray continuation.
  CHECK(rt_utf8_strict(0xC0, 0xAF, 0, 0, 2) == 0, "overlong 2-byte");
  CHECK(rt_utf8_strict(0xE0, 0x80, 0xAF, 0, 3) == 0, "overlong 3-byte");
  CHECK(rt_utf8_strict(0xED, 0xA0, 0x80, 0, 3) == 0, "UTF-16 surrogate");
  CHECK(rt_utf8_strict(0xF4, 0x90, 0x80, 0x80, 4) == 0, ">U+10FFFF");
  CHECK(rt_utf8_strict(0xE2, 0x88, 0x92, 0, 2) == 0, "truncated 3-byte");
  CHECK(rt_utf8_strict(0x80, 0, 0, 0, 1) == 0, "stray continuation");
}

int main(void) {
  test_dec_ref_cold();
  test_byte_array_push();
  test_byte_array_copy_slice();
  test_string_to_utf8();
  test_string_mk();
  test_string_append();
  test_array_push_to_list();
  test_int_neg_succ();
  test_utf8_strict();
  test_panic_unreachable();
  CHECK(rt_live == 0, "leaked objects remain at exit");
  printf("test_mini_rc: 10 groups passed, rt_live=%llu\n", (unsigned long long)rt_live);
  return 0;
}
