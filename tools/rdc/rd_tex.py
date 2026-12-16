# qrenderdoc --python: the PS textures bound at events RD_EVENTS: id, size, format, min/max per channel, saved PNG.
import os, traceback
import renderdoc as rd

CAP = os.environ["RD_CAP"]; OUT = os.environ["RD_OUT"]; DIR = os.path.dirname(OUT)
EVENTS = [int(x) for x in os.environ["RD_EVENTS"].split(",")]
f = open(OUT, "w", encoding="utf-8")
def P(*a):
    f.write(" ".join(str(x) for x in a) + "\n"); f.flush()
try:
    rd.InitialiseReplay(rd.GlobalEnvironment(), [])
    cap = rd.OpenCaptureFile(); cap.OpenFile(CAP, "", None)
    st, ctrl = cap.OpenCapture(rd.ReplayOptions(), None)
    texs = {t.resourceId: t for t in ctrl.GetTextures()}
    saved = set()
    for ev in EVENTS:
        ctrl.SetFrameEvent(ev, True)
        ps = ctrl.GetPipelineState()
        P("== event", ev)
        used = ps.GetReadOnlyResources(rd.ShaderStage.Pixel, True)
        for u in used:
            rid = u.descriptor.resource
            t = texs.get(rid)
            if not t: continue
            mn, mx = ctrl.GetMinMax(rid, rd.Subresource(0, 0, 0), rd.CompType.Typeless)
            P("  tex", int(rid), "%dx%d mips %d" % (t.width, t.height, t.mips), t.format.Name(),
              "min", [round(v, 3) for v in mn.floatValue[:4]], "max", [round(v, 3) for v in mx.floatValue[:4]])
            if int(rid) not in saved:
                saved.add(int(rid))
                s = rd.TextureSave(); s.resourceId = rid; s.destType = rd.FileType.PNG
                s.alpha = rd.AlphaMapping.Preserve
                ctrl.SaveTexture(s, os.path.join(DIR, "tex_%d.png" % int(rid)))
    ctrl.Shutdown(); cap.Shutdown()
except Exception:
    P(traceback.format_exc())
f.close(); os._exit(0)
