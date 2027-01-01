// cpu_aggressive: link-register write-backs proven to store the value ctx.lr holds (lr_preserve.py)
#ifndef REX_LR_WRITE_SAME
#if defined(REX_LR_WRITE_SAME_OFF)
#define REX_LR_WRITE_SAME(reg) REX_LR_WRITE(reg)
#elif defined(REX_LR_WRITE_SAME_CHECK)
extern "C" void RexLrWriteMismatch(unsigned long long held, unsigned long long written) noexcept;
extern "C" volatile unsigned long long g_rex_lr_write_checked;
#define REX_LR_WRITE_SAME(reg)                                              \
  do {                                                                      \
    g_rex_lr_write_checked = g_rex_lr_write_checked + 1;                    \
    if (ctx.lr != (reg).u64) [[unlikely]] RexLrWriteMismatch(ctx.lr, (reg).u64); \
    REX_LR_WRITE(reg);                                                      \
  } while (0)
#else
#define REX_LR_WRITE_SAME(reg) ((void)0)
#endif
#endif
