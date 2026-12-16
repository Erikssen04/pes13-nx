# qrenderdoc --python: vertex inputs (format, offset, buffer) and the raw bytes of the first vertices at events RD_EVENTS.
# pes13-nx (2026-12-11): to see what a 2D UI draw's POSITION0 really holds (format, w) in the guest's vertex data.
import os, struct, traceback
import renderdoc as rd

CAP = os.environ["RD_CAP"]; OUT = os.environ["RD_OUT"]
EVENTS = [int(x) for x in os.environ["RD_EVENTS"].split(",")]
NV = int(os.environ.get("RD_NV", "4"))
f = open(OUT, "w", encoding="utf-8")
def P(*a):
    f.write(" ".join(str(x) for x in a) + "\n"); f.flush()
try:
    rd.InitialiseReplay(rd.GlobalEnvironment(), [])
    cap = rd.OpenCaptureFile(); cap.OpenFile(CAP, "", None)
    st, ctrl = cap.OpenCapture(rd.ReplayOptions(), None)
    for ev in EVENTS:
        ctrl.SetFrameEvent(ev, True)
        ps = ctrl.GetPipelineState()
        vbs = ps.GetVBuffers()
        P("== event", ev)
        for i, vb in enumerate(vbs):
            if vb.resourceId == rd.ResourceId.Null():
                continue
            P("  vb", i, "res", vb.resourceId, "offset", vb.byteOffset, "stride", vb.byteStride, "size", vb.byteSize)
        for a in ps.GetVertexInputs():
            if not a.used:
                continue
            P("  in", a.name, "vb", a.vertexBuffer, "off", a.byteOffset, "fmt", a.format.Name(), "perInst", a.perInstance)
            vb = vbs[a.vertexBuffer]
            stride = vb.byteStride or 16
            data = ctrl.GetBufferData(vb.resourceId, vb.byteOffset, stride * NV)
            for v in range(min(NV, len(data) // max(stride, 1))):
                raw = data[v * stride + a.byteOffset: v * stride + a.byteOffset + 16]
                P("    v%d" % v, raw.hex(" ", 4), " f32le", ["%.6g" % x for x in struct.unpack_from("<%df" % (len(raw) // 4), raw)])
    ctrl.Shutdown(); cap.Shutdown()
except Exception:
    P(traceback.format_exc())
f.close(); os._exit(0)
