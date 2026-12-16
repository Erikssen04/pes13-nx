# qrenderdoc --python: disassembly + constant buffers + bound textures of the PS (and VS) at events RD_EVENTS.
import os, struct, traceback
import renderdoc as rd

CAP = os.environ["RD_CAP"]; OUT = os.environ["RD_OUT"]
EVENTS = [int(x) for x in os.environ["RD_EVENTS"].split(",")]
STAGES = os.environ.get("RD_STAGES", "ps").split(",")
f = open(OUT, "w", encoding="utf-8")
def P(*a):
    f.write(" ".join(str(x) for x in a) + "\n"); f.flush()
try:
    rd.InitialiseReplay(rd.GlobalEnvironment(), [])
    cap = rd.OpenCaptureFile(); cap.OpenFile(CAP, "", None)
    st, ctrl = cap.OpenCapture(rd.ReplayOptions(), None)
    targets = ctrl.GetDisassemblyTargets(True)
    P("targets", list(targets))
    for ev in EVENTS:
        ctrl.SetFrameEvent(ev, True)
        ps = ctrl.GetPipelineState()
        for stname in STAGES:
            stage = rd.ShaderStage.Pixel if stname == "ps" else rd.ShaderStage.Vertex
            refl = ps.GetShaderReflection(stage)
            P("=" * 20, "event", ev, stname, int(ps.GetShader(stage)), "entry", ps.GetShaderEntryPoint(stage))
            if refl is None: P("no reflection"); continue
            pipe = ps.GetGraphicsPipelineObject()
            if os.environ.get("RD_DISASM", "1") == "1":
                P(ctrl.DisassembleShader(pipe, refl, targets[0]))
            for i, cb in enumerate(refl.constantBlocks):
                bind = ps.GetConstantBlock(stage, i, 0)
                P("-- cbuffer", i, cb.name, "bytes", cb.byteSize)
                vars_ = ctrl.GetCBufferVariableContents(pipe, refl.resourceId, stage, ps.GetShaderEntryPoint(stage), i,
                                                       bind.descriptor.resource, bind.descriptor.byteOffset,
                                                       bind.descriptor.byteSize)
                def dump(vs, pre):
                    for v in vs:
                        if v.members: dump(v.members, pre + v.name + "."); continue
                        vals = [v.value.f32v[k] for k in range(v.rows * v.columns)]
                        ints = [v.value.u32v[k] for k in range(v.rows * v.columns)]
                        # pes13-nx (2026-12-10): a word that is an int (Renut's alpha_test_func 4) reads as a float
                        # denormal (5.6e-45) that rounds to 0.0: print the raw words too.
                        if any(x != 0 for x in ints) or os.environ.get("RD_ZEROS") == "1":
                            P("   ", pre + v.name, [round(x, 5) for x in vals], [hex(x) for x in ints])
                dump(vars_, "")
    ctrl.Shutdown(); cap.Shutdown()
except Exception:
    P(traceback.format_exc())
f.close(); os._exit(0)
