// rexglue ports: leaf write-backs no caller can read (tools/leaf_dead_stores.py)
#ifndef REX_LEAF_DEAD_R
#if defined(REX_LEAF_DEAD_KEEP) || defined(REX_LEAF_LOCALS_OFF)
#define REX_LEAF_DEAD_R(name, reg) REX_LEAF_STORE(name, reg)
#define REX_LEAF_DEAD_F(name, reg) REX_LEAF_STORE(name, reg)
#elif defined(REX_LEAF_DEAD_POISON)
#define REX_LEAF_DEAD_R(name, reg) (ctx.reg.u64 = 0xDEADBEEFDEADBEEFull)
#define REX_LEAF_DEAD_F(name, reg) (ctx.reg.u64 = 0x7FF4DEADBEEF0000ull)
#else
#define REX_LEAF_DEAD_R(name, reg) ((void)0)
#define REX_LEAF_DEAD_F(name, reg) ((void)0)
#endif  // REX_LEAF_DEAD_KEEP
#endif  // REX_LEAF_DEAD_R
// (end of the macros of tools/leaf_dead_stores.py)
