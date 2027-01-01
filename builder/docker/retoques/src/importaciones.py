# Lo que lee cada importación, preguntado al Python de tools/ (tools/import_reads.py lee las fuentes del SDK): así
# retoques no duplica esas reglas. argv[1]: la carpeta tools; por la entrada, los nombres.
import sys
sys.path.insert(0, sys.argv[1])
import dead_ctx_defs as dcd  # noqa: E402

for n in sys.stdin.read().split():
    hook, mask = True, 0
    if dcd.IMPORT_READS:
        rl = dcd._reg_liveness()
        u = rl.import_use(n)
        hook = u == rl.HOOK_USE
        mask = 0 if hook else u & dcd.lds.ALL
    print(n, int(bool(dcd.context_export(n))), int(hook), mask)
