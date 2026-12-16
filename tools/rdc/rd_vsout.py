# qrenderdoc --python: VS output signature and min/max of every output (component-wise) at events RD_EVENTS.
import os, struct, traceback
import renderdoc as rd

CAP = os.environ["RD_CAP"]; OUT = os.environ["RD_OUT"]
EVENTS = [int(x) for x in os.environ["RD_EVENTS"].split(",")]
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
        refl = ps.GetShaderReflection(rd.ShaderStage.Vertex)
        post = ctrl.GetPostVSData(0, 0, rd.MeshDataStage.VSOut)
        data = ctrl.GetBufferData(post.vertexResourceId, post.vertexByteOffset, 0)
        stride = post.vertexByteStride; n = len(data) // stride
        P("== event", ev, "verts", n, "stride", stride)
        off = 0
        for sig in refl.outputSignature:
            comps = sig.compCount
            name = "%s%d" % (sig.semanticName, sig.semanticIndex) if sig.semanticName else sig.varName
            vals = [[] for _ in range(comps)]
            for i in range(n):
                for c in range(comps):
                    vals[c].append(struct.unpack_from("f", data, i * stride + off + 4 * c)[0])
            P("  ", name, "comps", comps, " ".join("[%.4g..%.4g]" % (min(v), max(v)) for v in vals))
            off += 4 * comps
    ctrl.Shutdown(); cap.Shutdown()
except Exception:
    P(traceback.format_exc())
f.close(); os._exit(0)
