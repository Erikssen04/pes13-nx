# qrenderdoc --python: debug the pixel RD_PIX (x:y) of event RD_EV; print final values of variables in RD_VARS.
import os, traceback
import renderdoc as rd

CAP = os.environ["RD_CAP"]; OUT = os.environ["RD_OUT"]; EV = int(os.environ["RD_EV"])
X, Y = [int(v) for v in os.environ["RD_PIX"].split(":")]
WANT = set(os.environ["RD_VARS"].split(","))
f = open(OUT, "w", encoding="utf-8")
def P(*a):
    f.write(" ".join(str(x) for x in a) + "\n"); f.flush()
def val(v):
    n = max(1, v.rows * v.columns)
    return [v.value.f32v[i] for i in range(n)], [v.value.u32v[i] for i in range(n)]
try:
    rd.InitialiseReplay(rd.GlobalEnvironment(), [])
    cap = rd.OpenCaptureFile(); cap.OpenFile(CAP, "", None)
    st, ctrl = cap.OpenCapture(rd.ReplayOptions(), None)
    ctrl.SetFrameEvent(EV, True)
    ps = ctrl.GetPipelineState()
    for u in ps.GetReadOnlyResources(rd.ShaderStage.Pixel, True):
        P("ro", "bind", u.access.index, "elem", u.access.arrayElement, "res", int(u.descriptor.resource))
    inp = rd.DebugPixelInputs()
    trace = ctrl.DebugPixel(X, Y, inp)
    if trace.debugger is None:
        P("no debugger"); raise SystemExit
    last = {}
    steps = 0
    while True:
        states = ctrl.ContinueDebug(trace.debugger)
        if not states: break
        for s in states:
            steps += 1
            for c in s.changes:
                nm = c.after.name
                if nm in WANT or nm.startswith("_IN"):
                    last[nm] = val(c.after)
    P("steps", steps)
    for k in sorted(last, key=lambda s: (len(s), s)):
        fl, u = last[k]
        P(k, [round(x, 5) for x in fl], [hex(x) for x in u])
    ctrl.FreeDebugger(trace.debugger)
    ctrl.Shutdown(); cap.Shutdown()
except SystemExit:
    pass
except Exception:
    P(traceback.format_exc())
f.close(); os._exit(0)
