# qrenderdoc --python: save the presented image and intermediate targets of frame 1, and the screen bbox of draws.
import os, struct, traceback
import renderdoc as rd

CAP = os.environ["RD_CAP"]; OUT = os.environ["RD_OUT"]; DIR = os.path.dirname(OUT)
EVENTS = [int(x) for x in os.environ.get("RD_EVENTS", "").split(",") if x]
SAVE = [x.split(":") for x in os.environ.get("RD_SAVE", "").split(",") if x]  # event:resid:name
f = open(OUT, "w", encoding="utf-8")
def P(*a):
    f.write(" ".join(str(x) for x in a) + "\n"); f.flush()

def find_tex(ctrl, rid):
    for t in ctrl.GetTextures():
        if int(t.resourceId) == rid: return t.resourceId
    return None

try:
    rd.InitialiseReplay(rd.GlobalEnvironment(), [])
    cap = rd.OpenCaptureFile(); cap.OpenFile(CAP, "", None)
    st, ctrl = cap.OpenCapture(rd.ReplayOptions(), None)
    for ev, rid, name in SAVE:
        ctrl.SetFrameEvent(int(ev), True)
        s = rd.TextureSave(); s.resourceId = find_tex(ctrl, int(rid)); s.destType = rd.FileType.PNG
        s.alpha = rd.AlphaMapping.Discard
        P("save", ev, rid, name, ctrl.SaveTexture(s, os.path.join(DIR, name + ".png")))
    for ev in EVENTS:
        ctrl.SetFrameEvent(ev, True)
        ps = ctrl.GetPipelineState()
        vp = ps.GetViewport(0)
        post = ctrl.GetPostVSData(0, 0, rd.MeshDataStage.VSOut)
        if post.vertexResourceId == rd.ResourceId.Null() or post.numIndices == 0:
            P(ev, "no postvs"); continue
        data = ctrl.GetBufferData(post.vertexResourceId, post.vertexByteOffset, 0)
        stride = post.vertexByteStride
        n = len(data) // stride
        xs, ys, zs, inside = [], [], [], 0
        for i in range(n):
            x, y, z, w = struct.unpack_from("4f", data, i * stride)
            if w <= 0: continue
            nx, ny = x / w, y / w
            if -1 <= nx <= 1 and -1 <= ny <= 1 and 0 <= z / w <= 1: inside += 1
            xs.append((nx * 0.5 + 0.5) * vp.width); ys.append((0.5 - ny * 0.5) * vp.height); zs.append(z / w)
        if not xs: P(ev, "all w<=0"); continue
        P(ev, "verts", n, "inside", inside, "x %.0f..%.0f y %.0f..%.0f z %.4f..%.4f" % (
            min(xs), max(xs), min(ys), max(ys), min(zs), max(zs)))
    ctrl.Shutdown(); cap.Shutdown()
except Exception:
    P(traceback.format_exc())
f.close(); os._exit(0)
