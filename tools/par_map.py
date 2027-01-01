"""Build time (pes-retoques): the items of a list through a function in forked processes, results in the list's order.
The function and the items are inherited by the fork (nothing to pickle on the way in). Without fork (Windows), with one
processor, or with RENUT_POST_JOBS=1: one after the other in this process."""
import gc
import multiprocessing
import os

_work = None


def cpus():
    n = len(os.sched_getaffinity(0)) if hasattr(os, 'sched_getaffinity') else os.cpu_count() or 1
    try:
        with open('/sys/fs/cgroup/cpu.max', encoding='ascii') as f:  # docker --cpus
            quota, period = f.read().split()
        if quota != 'max':
            n = min(n, max(1, int(quota) // int(period)))
    except (OSError, ValueError):
        pass
    return n


def free_gb():
    """What this process may still take: the machine's MemAvailable, and under a cgroup limit what is left of it."""
    free = None
    try:
        with open('/proc/meminfo', encoding='ascii') as f:
            for line in f:
                if line.startswith('MemAvailable:'):
                    free = int(line.split()[1]) / 1048576
        with open('/sys/fs/cgroup/memory.max', encoding='ascii') as f:
            limit = f.read().strip()
        if limit != 'max':
            with open('/sys/fs/cgroup/memory.stat', encoding='ascii') as f:
                anon = next(int(line.split()[1]) for line in f if line.startswith('anon '))
            left = (int(limit) - anon) / 1073741824
            free = left if free is None else min(free, left)
    except (OSError, ValueError, StopIteration):
        pass
    return 0 if free is None else free


def jobs():
    """RENUT_POST_JOBS: a number, or "auto" (the default): one per processor, at most 8 and two per free GB."""
    asked = os.environ.get('RENUT_POST_JOBS') or 'auto'
    if asked != 'auto':
        return max(1, int(asked))
    return max(1, min(cpus(), 8, int(2 * free_gb())))


def _call(i):
    function, items = _work
    return function(items[i])


def par_map(function, items):
    global _work
    items = list(items)
    n = min(jobs(), len(items))
    if n < 2 or 'fork' not in multiprocessing.get_all_start_methods() or multiprocessing.current_process().daemon:
        return [function(item) for item in items]
    _work = (function, items)
    gc.freeze()  # (the collector would otherwise touch, and so copy, every inherited object in each child)
    try:
        with multiprocessing.get_context('fork').Pool(n) as pool:
            return pool.map(_call, range(len(items)), chunksize=1)
    finally:
        gc.unfreeze()
        _work = None
