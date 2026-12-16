# qrenderdoc --python: pixel history of target RD_TEX at pixels RD_PIX (x:y,...) at event RD_EV.
import os, traceback
import renderdoc as rd

CAP = os.environ["RD_CAP"]; OUT = os.environ["RD_OUT"]
TEX = int(os.environ["RD_TEX"]); EV = int(os.environ["RD_EV"])
PIX = [tuple(int(v) for v in p.split(":")) for p in os.environ["RD_PIX"].split(",")]
f = open(OUT, "w", encoding="utf-8")
def P(*a):
    f.write(" ".join(str(x) for x in a) + "\n"); f.flush()
try:
    rd.InitialiseReplay(rd.GlobalEnvironment(), [])
    cap = rd.OpenCaptureFile(); cap.OpenFile(CAP, "", None)
    st, ctrl = cap.OpenCapture(rd.ReplayOptions(), None)
    tex = [t for t in ctrl.GetTextures() if int(t.resourceId) == TEX][0]
    ctrl.SetFrameEvent(EV, True)
    for x, y in PIX:
        P("== pixel", x, y)
        hist = ctrl.PixelHistory(tex.resourceId, x, y, rd.Subresource(0, 0, 0), rd.CompType.Typeless)
        for m in hist:
            fails = []
            for nm in ("sampleMasked", "backfaceCulled", "depthClipped", "depthBoundsFailed", "viewClipped",
                       "scissorClipped", "shaderDiscarded", "depthTestFailed", "stencilTestFailed",
                       "predicationSkipped", "unboundPS"):
                if getattr(m, nm, False): fails.append(nm)
            P(m.eventId, "prim", m.primitiveID, "pre", [round(v, 3) for v in m.preMod.col.floatValue[:4]],
              "depth %.5f" % m.preMod.depth, "shader", [round(v, 3) for v in m.shaderOut.col.floatValue[:4]],
              "sdepth %.5f" % m.shaderOut.depth, "post", [round(v, 3) for v in m.postMod.col.floatValue[:4]],
              "pdepth %.5f" % m.postMod.depth, "FAIL" if fails else "ok", ",".join(fails))
    ctrl.Shutdown(); cap.Shutdown()
except Exception:
    P(traceback.format_exc())
f.close(); os._exit(0)
