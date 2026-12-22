// Freestanding execution driver for `LN.Core` + `LN.UI` + `LN.Render` + `Tests.Simple`
// via `Tests.FreestandingProbe` (`scripts/check-freestanding.sh`).
// Links ONLY against `lean-silicon emit-mini-rt --small-nat` + `rt/mini_supp.c` + compiled
// `LN.*`/`Tests.*` + real transitive `Init.*` initializers + system libc.
#include <stdint.h>
#include <stdio.h>

typedef struct { int32_t rc; uint16_t cs_sz; uint8_t other, tag; } O;

extern uint64_t rt_live;
extern uint64_t rt_total;
extern void lean_initialize_runtime_module(void);
extern void lean_dec_ref_cold(O *o);
extern O *runtime_initialize_ln_Tests_FreestandingProbe(uint8_t builtin);
extern uint64_t ln_fs_run(uint8_t seed);
extern uint64_t ln_fs_digest(uint8_t seed);

int main(void) {
  lean_initialize_runtime_module();
  O *res = runtime_initialize_ln_Tests_FreestandingProbe(1);
  if (!res || res->tag != 0) {
    fprintf(stderr, "FAIL: runtime_initialize_ln_Tests_FreestandingProbe failed\n");
    return 1;
  }
  lean_dec_ref_cold(res);
  uint64_t after_init = rt_live;

  // Warm up lazy `_closed_*` once-cells (marked persistent on first call).
  uint64_t r0 = ln_fs_run(0x11);
  uint64_t d0 = ln_fs_digest(0x11);
  if (r0 != 0xff) {
    fprintf(stderr, "FAIL: warmup ln_fs_run(0x11) returned 0x%llx (expected 0xff)\n",
            (unsigned long long)r0);
    return 1;
  }
  if (d0 != 0x1c0dc01b0128a1b6ULL) {
    fprintf(stderr, "FAIL: warmup ln_fs_digest(0x11) returned %016llx (expected 1c0dc01b0128a1b6)\n",
            (unsigned long long)d0);
    return 1;
  }
  uint64_t after_warmup = rt_live;
  uint64_t allocs_before = rt_total;

  // Repeated calls must allocate transient objects and free ALL of them (transient_live == 0).
  const uint8_t seeds[4] = { 0x2A, 0x7F, 0x00, 0xFF };
  const uint64_t expected_digests[4] = {
    0x394cc5f0ab06aad0ULL,
    0x22ea30405632f48aULL,
    0xf6f7d4b1a5eb299aULL,
    0x45e12344d58d8614ULL,
  };
  uint64_t digests[4] = { 0, 0, 0, 0 };
  for (int i = 0; i < 4; i++) {
    uint64_t r = ln_fs_run(seeds[i]);
    if (r != 0xff) {
      fprintf(stderr, "FAIL: ln_fs_run(0x%02x) returned 0x%llx (expected 0xff)\n",
              (unsigned)seeds[i], (unsigned long long)r);
      return 1;
    }
    digests[i] = ln_fs_digest(seeds[i]);
    if (digests[i] != expected_digests[i]) {
      fprintf(stderr, "FAIL: digest mismatch for seed 0x%02x: got %016llx, expected %016llx\n",
              (unsigned)seeds[i], (unsigned long long)digests[i],
              (unsigned long long)expected_digests[i]);
      return 1;
    }
  }

  uint64_t transient_allocs = rt_total - allocs_before;
  uint64_t transient_live = rt_live - after_warmup;
  if (transient_allocs == 0) {
    fprintf(stderr, "FAIL: expected non-zero transient heap allocations\n");
    return 1;
  }
  if (transient_live != 0) {
    fprintf(stderr, "FAIL: freestanding memory leak: rt_live=%llu != after_warmup=%llu\n",
            (unsigned long long)rt_live, (unsigned long long)after_warmup);
    return 1;
  }

  printf("freestanding: PASS (8/8 checks=0xff, digests=%016llx,%016llx,%016llx,%016llx, "
         "warmup=%016llx, persistent=%llu [init=%llu], transient_allocs=%llu, transient_live=%llu)\n",
         (unsigned long long)digests[0], (unsigned long long)digests[1],
         (unsigned long long)digests[2], (unsigned long long)digests[3],
         (unsigned long long)d0,
         (unsigned long long)after_warmup, (unsigned long long)after_init,
         (unsigned long long)transient_allocs, (unsigned long long)transient_live);
  return 0;
}
