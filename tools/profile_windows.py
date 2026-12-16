"""Ventanas de rex_profile.log: fps y ms de CPU por fotograma de cada hilo.

Uso: python tools/profile_windows.py RUN/rex_profile.log [...] [--rows] [--xt-min 25]
- Resumen: medianas en ventanas de partido (XT@8231A280 > --xt-min %), ms/fotograma = CPU% * 10 / fps.
- --rows: una fila por ventana (fps, CPU total, Main, XT, gameThread, render, relojes, SoC). Sirve para ver mesetas
  (valores de fps clavados varias ventanas seguidas = escena estatica: pausa/menu, no partido jugado).
Nombres de hilo normalizados: split(' (')[0] y sin '#...'.
"""
import re
import statistics as st
import sys

KEYS = ['Main Thread', 'XT@8231A280', 'gameThread', 'renut render']


def norm(n):
    return n.split(' (')[0].split('#')[0]


def parse(path):
    wins, cur = [], None
    for l in open(path, encoding='utf-8', errors='replace'):
        m = re.match(r'==== ([\d.]+) s \| mode: (\S+) \| game ([\d.]+) fps \| CPU total (\d+)%', l)
        if m:
            cur = {'i': len(wins) + 1, 'fps': float(m[3]), 'tot': int(m[4]), 'th': {}}
            wins.append(cur)
            continue
        if cur is None:
            continue
        m = re.search(r'clocks: CPU ([\d.]+) MHz, GPU ([\d.]+).*SoC ([\d.]+) C', l)
        if m:
            cur.update(cpu=float(m[1]), gpu=float(m[2]), soc=float(m[3]))
        m = re.match(r'-- thread \d+ "([^"]*)": CPU ([\d.]+)%', l)
        if m:
            k = norm(m[1])
            cur['th'][k] = cur['th'].get(k, 0) + float(m[2])
    return wins


def ms(w, k):
    return w['th'].get(k, 0) * 10 / w['fps'] if w['fps'] > 0 else 0


def main():
    args = sys.argv[1:]
    rows = '--rows' in args
    xt_min = 25.0
    if '--xt-min' in args:
        xt_min = float(args[args.index('--xt-min') + 1])
    paths = [a for a in args if a.endswith('.log')]
    for p in paths:
        wins = parse(p)
        sel = [w for w in wins if w['th'].get('XT@8231A280', 0) > xt_min and w['fps'] > 0]
        print(f'## {p}: {len(wins)} ventanas, {len(sel)} de partido (XT > {xt_min} %)')
        if rows:
            for w in wins:
                print('%3d %5.1f fps tot%4d%% | Main %5.1f%% %5.1f ms | XT %5.1f%% %5.1f ms | game %5.1f ms | render %5.1f ms | CPU %s GPU %s SoC %s'
                      % (w['i'], w['fps'], w['tot'], w['th'].get('Main Thread', 0), ms(w, 'Main Thread'),
                         w['th'].get('XT@8231A280', 0), ms(w, 'XT@8231A280'), ms(w, 'gameThread'),
                         ms(w, 'renut render'), w.get('cpu'), w.get('gpu'), w.get('soc')))
        if sel:
            print('  mediana: %.1f fps | ' % st.median(w['fps'] for w in sel)
                  + ' | '.join('%s %.1f ms' % (k, st.median(ms(w, k) for w in sel)) for k in KEYS))
            print('  relojes CPU:', sorted({w.get('cpu') for w in sel}))


if __name__ == '__main__':
    main()
