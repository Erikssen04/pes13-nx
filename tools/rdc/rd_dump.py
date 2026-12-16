# qrenderdoc --python: dump every action of a capture with its targets, shaders, viewport and counts.
import os, sys, traceback
import renderdoc as rd

CAP = os.environ["RD_CAP"]
OUT = os.environ["RD_OUT"]
f = open(OUT, "w", encoding="utf-8")
def P(*a):
    f.write(" ".join(str(x) for x in a) + "\n"); f.flush()

try:
    rd.InitialiseReplay(rd.GlobalEnvironment(), [])
    cap = rd.OpenCaptureFile()
    res = cap.OpenFile(CAP, "", None)
    P("open", res)
    st, ctrl = cap.OpenCapture(rd.ReplayOptions(), None)
    P("capture", st)
    texs = {t.resourceId: t for t in ctrl.GetTextures()}
    names = {r.resourceId: r.name for r in ctrl.GetResources()}
    def tdesc(rid):
        if rid == rd.ResourceId.Null(): return "-"
        t = texs.get(rid)
        if not t: return str(int(rid))
        return "%d:%dx%d:%s" % (int(rid), t.width, t.height, t.format.Name())
    acts = []
    def walk(a, depth):
        acts.append((a, depth))
        for c in a.children: walk(c, depth + 1)
    for a in ctrl.GetRootActions(): walk(a, 0)
    P("actions", len(acts))
    for a, d in acts:
        flags = a.flags
        name = a.GetName(ctrl.GetStructuredFile())
        line = "%6d %s%s" % (a.eventId, "  " * d, name)
        if flags & rd.ActionFlags.Drawcall:
            ctrl.SetFrameEvent(a.eventId, False)
            ps = ctrl.GetPipelineState()
            outs = [tdesc(o.resource) for o in ps.GetOutputTargets() if o.resource != rd.ResourceId.Null()]
            dep = ps.GetDepthTarget()
            vs = ps.GetShader(rd.ShaderStage.Vertex); pxs = ps.GetShader(rd.ShaderStage.Pixel)
            vp = ps.GetViewport(0); sc = ps.GetScissor(0)
            line += " | n=%d inst=%d | rt=%s ds=%s | vs=%d ps=%d | vp=%d,%d %dx%d sc=%d,%d %dx%d" % (
                a.numIndices, a.numInstances, ",".join(outs), tdesc(dep.resource), int(vs), int(pxs),
                vp.x, vp.y, vp.width, vp.height, sc.x, sc.y, sc.width, sc.height)
        elif flags & (rd.ActionFlags.Clear | rd.ActionFlags.Copy | rd.ActionFlags.Resolve | rd.ActionFlags.Present):
            line += " | dst=%s src=%s" % (tdesc(a.copyDestination), tdesc(a.copySource))
        P(line)
    ctrl.Shutdown(); cap.Shutdown()
except Exception:
    P(traceback.format_exc())
f.close()
os._exit(0)
