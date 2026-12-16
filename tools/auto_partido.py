#!/usr/bin/env python3
"""pes13-nx (2026-12-13): una tanda de partido COM contra COM en consola sin que el usuario toque nada salvo lanzar el juego.

Uso (Git Bash: export MSYS_NO_PATHCONV=1):
    C:/Python314/python.exe tools/auto_partido.py NOMBRE [--minutes 10] [--gap 2.5] [--check 15] [--no-close] [--dry]

1. Espera a que aparezca un renut_NNN.log nuevo en logs/ (el usuario lanza el forwarder cuando quiera; hasta --wait min).
2. Espera --boot s (30) a la pantalla de titulo (el log no se puede leer por FTP mientras el juego lo tiene abierto: 450).
3. Pulsa la secuencia del usuario (modo espectador, mismo estadio y clima; botones de Switch):
       + B B abajo x3 B B B B B izquierda B abajo derecha abajo derecha abajo derecha A derecha B
   con --gap s entre pulsaciones (TOKEN:segundos fija la espera tras ese boton). Una captura por paso en OUT/shots/.
4. Temporizador de --minutes desde la ultima pulsacion. Cada --check s una captura (pixelPeek); si la imagen no cambia
   entre dos capturas seguidas (escena estatica: gestor de repeticiones tras un gol / espera de saque) pulsa + (START);
   si sigue estatica en la siguiente comprobacion, pulsa B. Cada captura y pulsacion queda en OUT/eventos.txt con la
   hora, para descartar esas ventanas del perfil [hipotesis: una captura cada 15 s apenas pesa; sin medir].
5. Cierra el juego (HOME, X, A), espera y baja renut_NNN.log, rex_profile.log y rex_stderr.log a OUT; pasa
   tools/profile_windows.py.
OUT = out/console_runs/NOMBRE. --dry: solo imprime lo que haria (no conecta).
"""
import argparse
import io
import os
import re
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import switch_remote as sr  # noqa: E402

ROOT = '/switch/pes13-nx'
SEQ = 'PLUS:5 B B DDOWN DDOWN DDOWN B B B B B DLEFT B DDOWN DRIGHT DDOWN DRIGHT DDOWN DRIGHT A DRIGHT B'
REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')

ev_file = None


def ev(msg):
    line = '%s %s' % (time.strftime('%H:%M:%S'), msg)
    print(line, flush=True)
    if ev_file:
        ev_file.write(line + '\n')
        ev_file.flush()


def renut_logs(host):
    sizes = sr.ftp_sizes(host, sr.sd_path('logs'))
    return {n: s for n, s in sizes.items() if re.match(r'renut_\d+\.log$', n)}


def small(path):
    from PIL import Image
    return Image.open(path).convert('L').resize((160, 90))


def diff(a, b):
    import numpy as np
    return float(np.abs(np.asarray(a, dtype=np.int16) - np.asarray(b, dtype=np.int16)).mean())


def shot(host, out):
    b = sr.Bot(host)
    try:
        n = b.shot(out)
    finally:
        b.close()
    return n


def click(host, btn):
    b = sr.Bot(host)
    try:
        b.send('click ' + btn)
        time.sleep(0.3)
    finally:
        b.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('name')
    ap.add_argument('--minutes', type=float, default=10.0)
    ap.add_argument('--gap', type=float, default=2.5)
    ap.add_argument('--check', type=float, default=15.0)
    ap.add_argument('--still', type=float, default=1.5, help='diferencia media (0-255) por debajo = imagen estatica')
    ap.add_argument('--boot', type=float, default=30.0, help='segundos desde el log nuevo hasta la pantalla de titulo')
    ap.add_argument('--wait', type=float, default=60.0, help='minutos esperando a que se lance el juego')
    ap.add_argument('--seq', default=SEQ)
    ap.add_argument('--route', default='', help='copia local de la ruta (input_play): sin secuencia por sys-botbase; el usuario '
                    'pulsa - en el titulo y el juego reproduce su ruta como mando 1')
    ap.add_argument('--root', default=ROOT, help='carpeta del port en la SD (por defecto %s)' % ROOT)
    ap.add_argument('--no-close', action='store_true')
    ap.add_argument('--dry', action='store_true')
    a = ap.parse_args()

    seq = []
    for tok in a.seq.split():
        btn, _, w = tok.partition(':')
        seq.append((btn.upper(), float(w) if w else a.gap))
    if a.dry:
        print('secuencia:', ' '.join('%s(+%.1fs)' % s for s in seq))
        print('partido %.1f min, comprobacion cada %.0f s, cierre %s' % (a.minutes, a.check, 'no' if a.no_close else 'si'))
        return

    global ev_file
    out = os.path.join(REPO, 'out', 'console_runs', a.name)
    os.makedirs(os.path.join(out, 'shots'), exist_ok=True)
    ev_file = open(os.path.join(out, 'eventos.txt'), 'a', encoding='utf-8')
    sr.SD_ROOT = a.root
    host = sr.host_of([])

    # 1. un log nuevo = el juego se ha lanzado
    before = renut_logs(host)
    ev('logs previos: %s; esperando lanzamiento (hasta %.0f min)' % (max(before) if before else '-', a.wait))
    t_end = time.time() + a.wait * 60
    new = None
    while time.time() < t_end:
        names = [n for n in renut_logs(host) if n not in before]
        if names:
            new = max(names)
            break
        time.sleep(5)
    if not new:
        ev('no se lanzo el juego: fin')
        return
    ev('juego lanzado: %s' % new)

    # 2. pantalla de titulo: espera fija (el log esta abierto por el juego: el FTP da 450 al leerlo)
    ev('espero %.0f s a la pantalla de titulo' % a.boot)
    time.sleep(a.boot)
    # 2026-12-13: en C3b_com hubo un arranque de 14 s (renut_037, 60 lineas) y la sesion real fue renut_038:
    # quedarse con el log mas nuevo tras la espera.
    names = [n for n in renut_logs(host) if n not in before]
    if names and max(names) != new:
        new = max(names)
        ev('hubo otro arranque: la sesion es %s' % new)

    # 3. secuencia (por sys-botbase el mando virtual es otro jugador: el juego le crea un perfil nuevo; 2026-12-13)
    if a.route:
        last = 0
        for line in open(a.route, encoding='utf-8'):
            if line.strip():
                last = int(line.split('\t')[0])
        ev('ruta %s: %.1f s; el usuario pulsa - en el titulo; espero %.0f s mas' % (a.route, last / 1000, last / 1000 + 10))
        time.sleep(last / 1000 + 10)
        seq = []
    for i, (btn, w) in enumerate(seq):
        click(host, btn)
        ev('pulsado %d/%d %s' % (i + 1, len(seq), btn))
        time.sleep(w)
        try:
            shot(host, os.path.join(out, 'shots', 'seq_%02d_%s.jpg' % (i + 1, btn)))
        except Exception as e:  # noqa: BLE001
            ev('captura fallida: %s' % e)
    t0 = time.time()
    ev('PARTIDO: temporizador de %.1f min' % a.minutes)

    # 4. vigilancia
    prev, still, k = None, 0, 0
    while time.time() - t0 < a.minutes * 60:
        time.sleep(a.check)
        k += 1
        p = os.path.join(out, 'shots', 'match_%03d.jpg' % k)
        try:
            shot(host, p)
            img = small(p)
        except Exception as e:  # noqa: BLE001
            ev('captura fallida: %s' % e)
            continue
        d = diff(prev, img) if prev is not None else 99.0
        prev = img
        if d < a.still:
            still += 1
            btn = 'PLUS' if still % 2 == 1 else 'B'
            click(host, btn)
            ev('captura %d estatica (dif %.2f): pulsado %s' % (k, d, btn))
            prev = None  # la siguiente compara contra una nueva
        else:
            still = 0
            ev('captura %d (dif %.2f)' % (k, d))

    # 5. cierre y descarga
    if not a.no_close:
        for btn, w in (('HOME', 3.0), ('X', 2.0), ('A', 4.0)):
            click(host, btn)
            ev('cierre: %s' % btn)
            time.sleep(w)
        try:
            shot(host, os.path.join(out, 'shots', 'cerrado.jpg'))
        except Exception:  # noqa: BLE001
            pass
        time.sleep(5)
    for remote in ('logs/' + new, 'logs/rex/rex_profile.log', 'logs/rex/rex_stderr.log'):
        local = os.path.join(out, os.path.basename(remote))
        try:
            ev('bajado %s: %s B' % (remote, sr.ftp_get_file(host, sr.sd_path(remote), local)))
        except Exception as e:  # noqa: BLE001
            ev('fallo al bajar %s: %s' % (remote, e))
    try:
        rex_files = sr.ftp_sizes(host, sr.sd_path('logs/rex'))
        for name in sorted(rex_files):
            if name in ('rex_profile.log', 'rex_stderr.log'):
                continue
            local = os.path.join(out, name)
            try:
                ev('bajado logs/rex/%s: %s B' % (name, sr.ftp_get_file(host, sr.sd_path('logs/rex/' + name), local)))
            except Exception as e:  # noqa: BLE001
                ev('fallo al bajar logs/rex/%s: %s' % (name, e))
    except Exception:  # noqa: BLE001
        pass
    prof = os.path.join(out, 'rex_profile.log')
    if os.path.exists(prof):
        r = subprocess.run([sys.executable, os.path.join(REPO, 'tools', 'profile_windows.py'), prof],
                           capture_output=True, text=True)
        open(os.path.join(out, 'ventanas.txt'), 'w', encoding='utf-8').write(r.stdout + r.stderr)
        print(r.stdout + r.stderr)
    ev('fin')


if __name__ == '__main__':
    main()
