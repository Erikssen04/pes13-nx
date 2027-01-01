#!/usr/bin/env python3
"""Build time (pes-retoques): a run of consecutive per-file steps of post_codegen.py in one go. N forked workers, each
with its share of the split files (<project>_recomp.N.cpp, hot/n_*) and all the common ones; every worker runs all the
steps, in order, keeping the files it reads and writes in memory (no new Python start and no write between steps).
The tree is written only when every worker has finished every step and they agree on the common files; otherwise
nothing is written and the exit code is 3 (post_codegen then runs the steps one by one).

  python tools/post_batch.py <gen> <jobs> <steps.json>      steps: [[tool path, argument, ...], ...]
"""
import builtins
import gc
import glob
import io
import json
import multiprocessing
import os
import re
import runpy
import sys
import time
import traceback

SPLIT_FILE = re.compile(r'(?:^[^/]*_recomp\.\d+\.cpp|^hot/n_[^/]*)$')
PART = '.batchpart'


class Tree:
    """The generated tree as one worker sees it: open / glob / listdir under it go through here."""

    def __init__(self, gen, owned):
        self.gen = os.path.abspath(gen)
        self.prefix = self.gen + os.sep
        self.owned = owned              # relative names of the split files this worker has
        self.data = {}                  # path -> bytes now
        self.disk = {}                  # path -> bytes on disk (None: not there)
        self.times = {}
        self.open, self.listdir, self.glob = io.open, os.listdir, glob.glob  # (glob.glob calls glob.iglob itself)

    def key(self, path):
        if not isinstance(path, (str, os.PathLike)):
            return None
        full = os.path.abspath(os.fspath(path))
        return full if full.startswith(self.prefix) else None

    def hidden(self, path):
        full = os.path.abspath(path)
        if not full.startswith(self.prefix):
            return False
        rel = full[len(self.prefix):].replace(os.sep, '/')
        return rel.endswith(PART) or (bool(SPLIT_FILE.search(rel)) and rel not in self.owned)

    def read(self, key):
        if key not in self.data:
            with self.open(key, 'rb') as f:
                self.data[key] = self.disk[key] = f.read()
        return self.data[key]

    def fake_open(self, file, mode='r', buffering=-1, encoding=None, errors=None, newline=None, closefd=True, opener=None):
        key = self.key(file)
        if key is None:
            return self.open(file, mode, buffering, encoding, errors, newline, closefd, opener)
        kind = mode.replace('t', '').replace('b', '')
        if kind == 'r':
            raw = io.BytesIO(self.read(key))
        elif kind == 'w':
            tree = self
            if key not in self.disk:
                try:
                    with self.open(key, 'rb') as f:
                        self.disk[key] = f.read()
                except FileNotFoundError:
                    self.disk[key] = None

            class Written(io.BytesIO):
                def close(self):
                    if not self.closed:
                        tree.data[key] = self.getvalue()
                    super().close()
            raw = Written()
        else:
            raise OSError('post_batch: unsupported mode %r for %s' % (mode, file))
        if 'b' in mode:
            return raw
        return io.TextIOWrapper(raw, encoding=encoding or 'utf-8', errors=errors, newline=newline)

    def install(self):
        def listdir(path='.'):
            names = self.listdir(path)
            return [n for n in names if not self.hidden(os.path.join(os.fspath(path), n))]

        def fake_glob(pattern, *a, **k):
            return [p for p in self.glob(pattern, *a, **k) if not self.hidden(p)]

        builtins.open = io.open = self.fake_open
        os.listdir = listdir
        glob.glob = fake_glob

    def changed(self):
        return {k: v for k, v in self.data.items() if v != self.disk.get(k)}


def work(index, gen, owned, steps, pipe):
    try:
        gc.disable()  # (the steps build millions of small objects and no cycles worth collecting)
        tree = Tree(gen, owned)
        tree.install()
        tools = os.path.dirname(os.path.abspath(__file__))
        base_modules = set(sys.modules)
        base_path = list(sys.path)
        logs, times = [], []
        for step in steps:
            start = time.monotonic()
            out = io.StringIO()
            sys.argv = list(step)
            sys.path[:] = [os.path.dirname(os.path.abspath(step[0]))] + base_path[1:]
            old = sys.stdout, sys.stderr
            sys.stdout = sys.stderr = out
            code = 0
            try:
                runpy.run_path(step[0], run_name='__main__')
            except SystemExit as e:
                code = e.code
            finally:
                sys.stdout, sys.stderr = old
            logs.append(out.getvalue())
            times.append(time.monotonic() - start)
            if code not in (None, 0):
                pipe.send(('fail', '%s: %s\n%s' % (os.path.basename(step[0]), code, out.getvalue())))
                return
            # each step starts with the tools' modules not yet imported, as in its own process
            for name in set(sys.modules) - base_modules:
                if str(getattr(sys.modules[name], '__file__', '') or '').startswith(tools):
                    del sys.modules[name]
        common = {}
        for key, value in tree.changed().items():
            rel = key[len(tree.prefix):].replace(os.sep, '/')
            if rel in owned:
                os.makedirs(os.path.dirname(key), exist_ok=True)
                with tree.open(key + PART, 'wb') as f:
                    f.write(value)
            elif SPLIT_FILE.search(rel):
                pipe.send(('fail', 'a part wrote the split file %s of another' % rel))
                return
            else:
                common[rel] = value
        pipe.send(('ok', common, logs, times))
    except BaseException:
        pipe.send(('fail', traceback.format_exc()))


def main():
    gen, jobs, steps = os.path.abspath(sys.argv[1]), int(sys.argv[2]), json.load(open(sys.argv[3], encoding='utf-8'))
    start = time.monotonic()
    names = []
    for folder, sub in ((gen, ''), (os.path.join(gen, 'hot'), 'hot/')):
        if os.path.isdir(folder):
            names += [sub + n for n in os.listdir(folder) if SPLIT_FILE.search(sub + n) and not n.endswith(PART)]
    sizes = {n: os.path.getsize(os.path.join(gen, n)) for n in names}
    jobs = max(1, min(jobs, sum(1 for n in names if not n.startswith('hot/'))))
    load, owned = [0] * jobs, [set() for _ in range(jobs)]
    for name in sorted(names, key=lambda n: (-sizes[n], n)):  # by size, the biggest first into the lightest part
        i = load.index(min(load))
        load[i] += sizes[name]
        owned[i].add(name)
    context = multiprocessing.get_context('fork')
    gc.freeze()
    workers = []
    for i in range(jobs):
        receive, send = context.Pipe(False)
        process = context.Process(target=work, args=(i, gen, owned[i], steps, send))
        process.start()
        send.close()
        workers.append((process, receive))
    results = []
    for process, receive in workers:
        try:
            results.append(receive.recv())
        except EOFError:
            results.append(('fail', 'a worker died (out of memory?)'))
        process.join()
    why = next((r[1] for r in results if r[0] != 'ok'), None)
    if why is None:
        first = results[0][1]
        if any(r[1] != first for r in results[1:]):
            why = 'the parts disagree on a common file: ' + ', '.join(
                sorted({k for r in results for k, v in r[1].items() if first.get(k) != v}))
    parts = [os.path.join(gen, n) + PART for n in names]
    if why is not None:
        for part in parts:
            if os.path.exists(part):
                os.remove(part)
        print('post_batch: ' + why)
        sys.exit(3)
    for part in parts:
        if os.path.exists(part):
            os.replace(part, part[:-len(PART)])
    for rel, value in results[0][1].items():
        path = os.path.join(gen, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, 'wb') as f:
            f.write(value)
    for k, step in enumerate(steps):
        for i, r in enumerate(results):
            sys.stdout.write(''.join('[part %d] %s\n' % (i, line) for line in r[2][k].splitlines()))
        print('post_batch: step %s %s %.1f s' % (os.path.basename(step[0]),
              ' '.join(a for a in step[1:] if a.startswith('--')), max(r[3][k] for r in results)))
    print('post_batch: %d steps in %d parts %.1f s' % (len(steps), jobs, time.monotonic() - start))


if __name__ == '__main__':
    main()
