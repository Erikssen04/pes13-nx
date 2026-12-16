# tools/rdc — scripts de RenderDoc para qrenderdoc --python (pes13-nx, 2026-12-10)

Se ejecutan dentro de `local/RenderDoc_1.46_64/qrenderdoc.exe --python <script>` (Python embebido con el módulo
`renderdoc`); leen la configuración del entorno y escriben a `RD_OUT`. Ejemplo (PowerShell):

    $env:RD_CAP="...\banjo_capture.rdc"; $env:RD_OUT="...\salida.txt"; $env:RD_EVENTS="1595"
    $p = Start-Process local/RenderDoc_1.46_64/qrenderdoc.exe -ArgumentList "--python","tools\rdc\rd_shader.py" -PassThru
    $p.WaitForExit(600000)

| Script | Qué hace | Variables |
|---|---|---|
| `rd_dump.py` | Todas las acciones: draws con targets, shaders, viewport/scissor y conteos; copias/clears | `RD_CAP`, `RD_OUT` |
| `rd_bbox.py` | Guarda targets como PNG y el bbox en pantalla (post-VS) de cada draw | `RD_SAVE=ev:resid:nombre,...`, `RD_EVENTS` |
| `rd_hist.py` | Historial de píxel (qué draw pasa/falla y por qué: `shaderDiscarded`, `depthTestFailed`...) | `RD_TEX`, `RD_EV`, `RD_PIX=x:y,...` |
| `rd_shader.py` | Desensamblado del PS/VS y contenido de sus cbuffers (floats **y** palabras crudas) | `RD_EVENTS`, `RD_STAGES=ps,vs`, `RD_DISASM=0/1`, `RD_ZEROS=1` |
| `rd_vin.py` | Entradas de vértices (formato, offset, buffer) y bytes crudos de los primeros vértices | `RD_EVENTS`, `RD_NV` |
| `rd_vsout.py` | Rango min/max de cada salida del VS | `RD_EVENTS` |
| `rd_tex.py` | Texturas del PS: tamaño, formato, min/max por canal; las guarda como PNG | `RD_EVENTS` |
| `rd_debug.py` | Depurador de shaders en un píxel: valor final de las variables pedidas | `RD_EV`, `RD_PIX=x:y`, `RD_VARS=_79,_1901` |

Captura: `tools/run_pc.ps1 ... -RenderDoc -Extra "--banjo_renderdoc_game_s=85"` (3 frames de juego a los 85 s del
primer frame) → `out/pc_runs/<Nombre>/banjo_capture.rdc`. El PC usa D3D12.
