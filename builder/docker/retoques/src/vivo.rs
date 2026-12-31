//! dead_ctx_defs.py y leaf_dead_stores.py: qué registros puede leer alguien después de cada función (LiveOut).
use crate::json::J;
use crate::{Args, Reloj};
use rayon::prelude::*;
use regex::Regex;
use retoques::arbol::{self, es_palabra, Cuerpo, Fichero};
use retoques::funcion::{backward, forward_undefined, preds, regs, Contexto, Funcion, ALL};
use retoques::tomadas::{self, Motivo, DATO, ENTRADA, LIS, PROMOVIDA};
use retoques::Res;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::fs;
use std::io::Write;
use std::process::{Command, Stdio};

const fn rango(a: u32, b: u32, base: u32) -> u64 {
    let mut m = 0;
    let mut n = a;
    while n < b {
        m |= 1u64 << (base + n);
        n += 1;
    }
    m
}

const VOLATILE: u64 = 1 | rango(3, 13, 0) | rango(0, 14, 32);
const ALWAYS: u64 = 1 << 1 | 1 << 2 | 1 << 13 | 1 << 3 | 1 << 33;
const NEVER_DEAD: u64 = 1 << 1 | 1 << 2 | 1 << 13 | rango(14, 32, 0) | rango(14, 32, 32);
const ABI_OUT: u64 = !VOLATILE | ALWAYS | 1 << 4 | 1 << 34 | 1 << 35 | 1 << 36;
const ABI_IN: u64 = ALL & !(1 | 1 << 11 | 1 << 12 | 1 << 32);

/// Counter de Python: cuenta en orden de primera aparición.
#[derive(Default)]
struct Cuenta(Vec<(String, usize)>);

impl Cuenta {
    fn suma(&mut self, k: &str) {
        match self.0.iter_mut().find(|x| x.0 == k) {
            Some(x) => x.1 += 1,
            None => self.0.push((k.to_string(), 1)),
        }
    }
    fn most_common(&self) -> Vec<(&str, usize)> {
        let mut v: Vec<(&str, usize)> = self.0.iter().map(|x| (x.0.as_str(), x.1)).collect();
        v.sort_by_key(|x| std::cmp::Reverse(x.1));
        v
    }
}

/// Lo común de los dos pasos antes de analizar: el árbol, las funciones y las direcciones usadas.
struct Base<'a> {
    cuerpos: Vec<Cuerpo<'a>>,
    cx_named: Vec<(&'a str, u32)>,
    hooks: HashSet<String>,
    hooked: HashSet<String>,
    idx: HashMap<u32, usize>,
    taken: HashMap<u32, Motivo>,
}

fn base<'a>(a: &Args, ficheros: &'a [Fichero], named: &'a [(String, u32)]) -> Res<Base<'a>> {
    let set: HashSet<&str> = named.iter().map(|(n, _)| n.as_str()).collect();
    let hooked = arbol::hooked_names(&a.root, &set);
    // Como Python: estos dos pasos no llaman a load_mid_asm_hooks(a.gen), así que parse_function toma los ganchos de
    // ROOT/app/generated aunque --gen sea otro árbol (r1_preserve y lr_preserve sí usan --gen).
    let por_defecto = a.root.join("app").join("generated");
    let hooks = if std::path::absolute(&a.gen).map_err(|e| e.to_string())? == por_defecto {
        arbol::mid_asm_hooks(ficheros)
    } else if por_defecto.is_dir() {
        match arbol::cargar(&por_defecto) {
            Ok(f) => arbol::mid_asm_hooks(&f),
            Err(e) if e.starts_with("no hay ficheros") => HashSet::new(),
            Err(e) => return Err(e),
        }
    } else {
        HashSet::new()
    };
    let cuerpos = arbol::all_functions(ficheros, named);
    let idx: HashMap<u32, usize> = cuerpos.iter().enumerate().map(|(i, c)| (c.addr, i)).collect();
    let starts: HashSet<u32> = idx.keys().copied().collect();
    let image = a.image.clone().unwrap_or_else(|| a.root.join("out").join("renut_image.bin"));
    let taken = tomadas::address_taken(&a.root, &a.gen, &image, &starts, &cuerpos)?;
    let cx_named = named.iter().map(|(n, a)| (n.as_str(), *a)).collect();
    Ok(Base { cuerpos, cx_named, hooks, hooked, idx, taken })
}

fn analizar<'a>(b: &mut Base<'a>) -> Vec<Funcion<'a>> {
    let cx = Contexto {
        tablas: Default::default(),
        hooks: std::mem::take(&mut b.hooks),
        named: b.cx_named.iter().copied().collect(),
        hooked: std::mem::take(&mut b.hooked),
    };
    b.cuerpos.par_iter().map(|c| cx.parse(c.texto)).collect()
}

/// Las llamadas por un gancho a estas funciones cuentan como llamadas a la original.
fn como_originales(parsed: &mut [Funcion], quienes: &HashSet<u32>) -> usize {
    parsed
        .par_iter_mut()
        .map(|f| {
            let mut n = 0;
            for node in &mut f.nodes {
                if let Some((t, false)) = node.call {
                    if quienes.contains(&t) {
                        node.call = Some((t, true));
                        n += 1;
                    }
                }
            }
            n
        })
        .sum()
}

struct Vivo {
    /// lo que lee cada llamada (según lo que la llamada alcanza a leer antes de escribir)
    ue: Vec<u64>,
    live_out: Vec<u64>,
}

fn uso(f: &Funcion, i: usize, ue: &[u64], idx: &HashMap<u32, usize>) -> u64 {
    let node = &f.nodes[i];
    match node.call {
        Some((t, known)) => node.uso | if known { idx.get(&t).map_or(ALL, |&j| ue[j]) } else { ALL },
        None => node.uso,
    }
}

/// Pasos 1 a 3 de los dos Python. `abi` = None: leaf_dead_stores; Some(abi_indirect): dead_ctx_defs.
/// Los dos puntos fijos son uniones que solo crecen: el orden no cambia el resultado.
fn vivos(parsed: &[Funcion], b: &Base, abi_indirect: bool) -> Res<Vivo> {
    let idx = &b.idx;
    let n = parsed.len();
    let resumen: Vec<(u64, Vec<(u32, bool, u64)>)> = parsed
        .par_iter()
        .map(|f| {
            let undefined = forward_undefined(f);
            let mut local = 0;
            let mut calls = Vec::new();
            for (node, &state) in f.nodes.iter().zip(&undefined) {
                local |= node.uso & state;
                if let Some((t, k)) = node.call {
                    calls.push((t, k, state));
                }
            }
            (local, calls)
        })
        .collect();
    let mut ue: Vec<u64> = resumen.iter().map(|s| s.0).collect();
    let mut callers_of: Vec<Vec<u32>> = vec![Vec::new(); n];
    for (i, (_, calls)) in resumen.iter().enumerate() {
        for &(t, _, _) in calls {
            if let Some(&j) = idx.get(&t) {
                if callers_of[j].last() != Some(&(i as u32)) {
                    callers_of[j].push(i as u32);
                }
            }
        }
    }
    let mut queued = vec![true; n];
    let mut work: Vec<usize> = (0..n).collect();
    while let Some(i) = work.pop() {
        queued[i] = false;
        let (local, calls) = &resumen[i];
        let mut new = *local;
        for &(t, known, state) in calls {
            new |= if known { idx.get(&t).map_or(ALL, |&j| ue[j]) } else { ALL } & state;
        }
        if new != ue[i] {
            ue[i] = new;
            for &c in &callers_of[i] {
                if !queued[c as usize] {
                    queued[c as usize] = true;
                    work.push(c as usize);
                }
            }
        }
    }
    drop(resumen);

    // por sitio de llamada: (llamado, A, T)
    type Sitios = (Vec<(u32, u64, u64)>, Vec<u32>, Vec<u32>);
    let por_funcion: Vec<Sitios> = parsed
        .par_iter()
        .map(|f| {
            let (mut sites, mut tails, mut direct) = (Vec::new(), Vec::new(), Vec::new());
            if !f.nodes.iter().any(|x| x.call.is_some()) {
                return (sites, tails, direct);
            }
            let p = preds(f);
            let live_a = backward(f, &p, |i| uso(f, i, &ue, idx), 0);
            let live_t = backward(f, &p, |_| 0, ALL);
            for (i, node) in f.nodes.iter().enumerate() {
                let Some((t, known)) = node.call else { continue };
                direct.push(t);
                if !known {
                    continue;
                }
                if node.tail {
                    tails.push(t);
                }
                if !node.tail || !f.succ(i).is_empty() {
                    let mut out_a = 0;
                    let mut out_t = if node.exit && !node.tail { ALL } else { 0 };
                    for &s in f.succ(i) {
                        out_a |= live_a[s as usize];
                        out_t |= live_t[s as usize];
                    }
                    sites.push((t, out_a, out_t));
                }
            }
            (sites, tails, direct)
        })
        .collect();
    let mut sites: Vec<Vec<(u32, u64, u64)>> = vec![Vec::new(); n];
    let mut tails: Vec<Vec<u32>> = vec![Vec::new(); n];
    let mut callees_of: Vec<Vec<u32>> = vec![Vec::new(); n];
    let mut direct = vec![false; n];
    // una función llama (de cola o no) a una dirección que no está en el árbol: Python muere (KeyError) si su
    // LiveOut llega a cambiar, así que aquí también se para
    let mut fuera: Vec<Option<u32>> = vec![None; n];
    for (i, (s, t, d)) in por_funcion.into_iter().enumerate() {
        for (callee, a, tt) in s {
            match idx.get(&callee) {
                Some(&j) => {
                    sites[j].push((i as u32, a, tt));
                    callees_of[i].push(j as u32);
                }
                None => fuera[i] = Some(callee),
            }
        }
        for callee in t {
            match idx.get(&callee) {
                Some(&j) => {
                    tails[j].push(i as u32);
                    callees_of[i].push(j as u32);
                }
                None => fuera[i] = Some(callee),
            }
        }
        for callee in d {
            if let Some(&j) = idx.get(&callee) {
                direct[j] = true;
            }
        }
    }
    let mut live_out: Vec<u64> = (0..n)
        .map(|i| match b.taken.get(&b.cuerpos[i].addr) {
            Some(m) => {
                let solo_punteros = m.en.is_empty() && m.marcas & (ENTRADA | PROMOVIDA) == 0;
                if abi_indirect && solo_punteros {
                    ABI_OUT
                } else {
                    ALL
                }
            }
            None if !direct[i] => {
                if parsed[i].nodes.len() == 4 && parsed[i].nodes[3].tail {
                    0
                } else {
                    ALL
                }
            }
            None => 0,
        })
        .collect();
    for f in parsed {
        for node in &f.nodes {
            if let Some((t, false)) = node.call {
                if let Some(&j) = idx.get(&t) {
                    live_out[j] = ALL;
                }
            }
        }
    }
    let mut work: Vec<usize> = (0..n).filter(|&i| live_out[i] != ALL).collect();
    let mut queued = vec![false; n];
    work.iter().for_each(|&i| queued[i] = true);
    while let Some(i) = work.pop() {
        queued[i] = false;
        if live_out[i] == ALL {
            continue;
        }
        let mut new = live_out[i];
        for &(c, a, t) in &sites[i] {
            new |= a | (live_out[c as usize] & t);
        }
        for &c in &tails[i] {
            new |= live_out[c as usize];
        }
        if new != live_out[i] {
            live_out[i] = new;
            if let Some(f) = fuera[i] {
                return Err(format!("llamada a sub_{f:08X}, que no está en el árbol (árbol incompleto)"));
            }
            for &c in &callees_of[i] {
                if !queued[c as usize] {
                    queued[c as usize] = true;
                    work.push(c as usize);
                }
            }
        }
    }
    Ok(Vivo { ue, live_out })
}

/// Las direcciones que abren una línea de hand.txt o de las listas de copias.
fn direcciones(text: &str, re: &Regex) -> HashSet<u32> {
    text.split('\n').filter_map(|l| re.captures(l)).map(|c| u32::from_str_radix(&c[1], 16).unwrap()).collect()
}

fn escribir_macros(gen: &std::path::Path, macros: &str, marker: &str, end: &str, paso: &str) -> Res<()> {
    let pch = arbol::nombres(gen)?.into_iter().find(|n| n.ends_with("_pch.h")).ok_or("no hay *_pch.h en el árbol")?;
    let p = gen.join(&pch);
    let mut t = arbol::leer(&p)?;
    if t.contains(macros) {
        return Ok(());
    }
    let anchor = "#define REX_LOAD_U8(x)";
    if let Some(begin) = t.find(marker) {
        let fin = t[begin..].find(end).ok_or(format!("{paso}: faltan las macros del final en el pch"))? + begin + end.len();
        t = format!("{}{}{}", &t[..begin], macros, &t[fin..]);
    } else if t.contains(anchor) {
        t = t.replacen(anchor, &format!("{macros}{anchor}"), 1);
    } else {
        return Err(format!("{paso}: no REX_LOAD_U8 in {}", p.display()));
    }
    arbol::escribir(&p, &t)
}

fn recomp(gen: &std::path::Path) -> Res<Vec<std::path::PathBuf>> {
    Ok(arbol::nombres(gen)?
        .into_iter()
        .filter(|n| !n.starts_with('.') && n.ends_with(".cpp") && n[..n.len() - 4].contains("_recomp."))
        .map(|n| gen.join(n))
        .collect())
}

// --- dead_ctx_defs ---------------------------------------------------------------------------------------------------

const DEAD_MARKER: &str = "// rexglue ports: guest register writes nothing reads (tools/dead_ctx_defs.py)";
const DEAD_END: &str = "// (end of the macros of tools/dead_ctx_defs.py)\n";
const DEAD_MACROS: &str = include_str!("dead_macros.h");

type Antes = HashMap<std::path::PathBuf, (String, std::time::SystemTime, std::time::SystemTime)>;

/// dead_ctx_defs.restore: quita las macros de una pasada anterior.
fn restaurar_dead(gen: &std::path::Path) -> Res<Antes> {
    let def = Regex::new(r"^(\s*)REX_DEAD_DEF\(\w+, (.*)\);$").unwrap();
    let rec = Regex::new(
        r"^(\s*)REX_DEAD_REC\((\w+), (ctx\.\w+\.\w+ = .*), rex_dead\.\w+ = .*, cr0\.compare<int32_t>\(rex_dead\.s32, 0, xer\)\);$",
    )
    .unwrap();
    let hechos = recomp(gen)?
        .into_par_iter()
        .map(|path| {
            let text = arbol::leer(&path)?;
            if !text.contains("REX_DEAD_DEF(") && !text.contains("REX_DEAD_REC(") {
                return Ok(None);
            }
            let meta = fs::metadata(&path).map_err(|e| e.to_string())?;
            let tiempos = (
                meta.accessed().map_err(|e| e.to_string())?,
                meta.modified().map_err(|e| e.to_string())?,
            );
            let lines: Vec<&str> = text.split('\n').collect();
            let mut out: Vec<String> = Vec::with_capacity(lines.len());
            let mut k = 0;
            while k < lines.len() {
                let line = lines[k];
                let marcada = line.contains("REX_DEAD_DEF(") || line.contains("REX_DEAD_REC(");
                if marcada {
                    if let Some(m) = def.captures(line) {
                        out.push(format!("{}{};", &m[1], &m[2]));
                    } else if let Some(m) = rec.captures(line) {
                        out.push(format!("{}{};", &m[1], &m[3]));
                        out.push(format!("{}cr0.compare<int32_t>(ctx.{}.s32, 0, xer);", &m[1], &m[2]));
                        k += if lines.get(k + 1) == Some(&"") { 2 } else { 1 };
                        continue;
                    } else {
                        return Err(format!(
                            "dead_ctx_defs: cannot restore {} line {}: {}",
                            path.display(),
                            k + 1,
                            line.trim()
                        ));
                    }
                } else {
                    out.push(line.to_string());
                }
                k += 1;
            }
            arbol::escribir(&path, &out.join("\n"))?;
            Ok(Some((path, (text, tiempos.0, tiempos.1))))
        })
        .collect::<Res<Vec<_>>>()?;
    Ok(hechos.into_iter().flatten().collect())
}

struct Patrones {
    assign: Regex,
    lr_read: Regex,
    record: Regex,
    efectos: Regex,
    formas: Regex,
    switch: Regex,
    mtctr: Regex,
}

impl Patrones {
    fn new() -> Self {
        let re = |s: &str| Regex::new(s).unwrap();
        Patrones {
            assign: re(r"^ctx\.([rf]\d+)\.(u64|s64|u32|s32|f64|u8|s8|u16|s16)\s*=\s*(.+);$"),
            lr_read: re(r"^REX_LR_READ\(ctx\.(r\d+)\);$"),
            record: re(r"^cr0\.compare<int32_t>\(ctx\.(r\d+)\.s32, 0, xer\);$"),
            efectos: re(r"\(ctx, base\)|\+\+|--|REX_CALL|ppc_trap|__builtin_trap|REX_STORE|=\s*[^=]*="),
            formas: re(concat!(
                r"^(?:addic|addc|adde|addme|addze|subfc|subfe|subfme|subfze|subfic|srawi?|mtxer|mfxer|",
                r"mtcrf|mtspr|mfspr|mtctr|mtlr|lwarx|ldarx|stwcx|stdcx|mffs|mtfs.*|\w+u|\w+ux)\.?$"
            )),
            switch: re(r"switch \(ctx\.(r\d+)\.u32\)"),
            mtctr: re(r"^ctr\.u64 = ctx\.r\d+\.u64;$"),
        }
    }
}

/// Las escrituras que se pueden dejar fuera: (qué, [(línea, texto nuevo)]) o el motivo de no hacerlo.
type Veredicto = Result<(&'static str, Vec<(u32, String)>), &'static str>;

fn removable(p: &Patrones, f: &Funcion, i: usize) -> Veredicto {
    let node = &f.nodes[i];
    let st = f.sentencias(i);
    if node.call.is_some() || p.formas.is_match(node.mn) {
        return Err("form with other effects");
    }
    if node.mn.ends_with('.') {
        let otra = Err("record form of another shape");
        if st.len() != 2 {
            return otra;
        }
        let ((k0, t0), (k1, t1)) = (st[0], st[1]);
        let (Some(m), Some(c)) = (p.assign.captures(t0), p.record.captures(t1)) else { return otra };
        if m[1] != c[1] || p.efectos.is_match(&m[3]) || regs(&m[1]) != node.defn {
            return otra;
        }
        let (reg, field, expr) = (&m[1], &m[2], &m[3]);
        let text = format!(
            "REX_DEAD_REC({reg}, {}, rex_dead.{field} = {expr}, {})",
            &t0[..t0.len() - 1],
            t1[..t1.len() - 1].replace(&format!("ctx.{reg}.s32"), "rex_dead.s32")
        );
        return Ok(("record forms (cr0 kept)", vec![(k0, text + ";"), (k1, String::new())]));
    }
    if st.len() != 1 {
        return Err("not one statement");
    }
    let (k, text) = st[0];
    let def = |reg: &str| format!("REX_DEAD_DEF({reg}, {});", &text[..text.len() - 1]);
    if let Some(m) = p.lr_read.captures(text) {
        if regs(&m[1]) != node.defn {
            return Err("writes another register");
        }
        return Ok(("mflr", vec![(k, def(&m[1]))]));
    }
    let Some(m) = p.assign.captures(text).filter(|m| !p.efectos.is_match(&m[3])) else {
        return Err("not a plain ctx assignment");
    };
    if regs(&m[1]) != node.defn {
        return Err("writes another register");
    }
    Ok(("plain writes", vec![(k, def(&m[1]))]))
}

/// Los nombres de `\b(\w+)\(ctx, base\)` en las sentencias de un nodo.
fn llamados<'a>(f: &Funcion<'a>, i: usize) -> Vec<&'a str> {
    let mut v = Vec::new();
    for &(_, t) in f.sentencias(i) {
        for (p, _) in t.match_indices("(ctx, base)") {
            let ini = t[..p].rfind(|c| !es_palabra(c)).map_or(0, |k| k + t[k..].chars().next().unwrap().len_utf8());
            if ini < p {
                v.push(&t[ini..p]);
            }
        }
    }
    v
}

fn es_importacion(f: &Funcion, i: usize) -> bool {
    let node = &f.nodes[i];
    node.uso == ALL && node.call.is_none() && !["REX_CALL_INDIRECT", "REX_PROMOTED", "ppc_trap"].iter().any(|s| f.contiene(i, s))
}

/// nombre -> (captura el contexto, lee lo de un gancho, máscara)
fn preguntar(a: &Args, names: &BTreeSet<&str>) -> Res<HashMap<String, (bool, bool, u64)>> {
    let tools = a.tools.clone().unwrap_or_else(|| a.root.join("tools"));
    let python = std::env::var("RETOQUES_PYTHON").unwrap_or_else(|_| "python3".into());
    let mal = |e: std::io::Error| format!("no se puede preguntar las importaciones a {python}: {e}");
    let mut child = Command::new(&python)
        .args(["-c", include_str!("importaciones.py")])
        .arg(&tools)
        .env("PYTHONDONTWRITEBYTECODE", "1")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .map_err(mal)?;
    let lista: Vec<&str> = names.iter().copied().collect();
    child.stdin.take().unwrap().write_all(lista.join("\n").as_bytes()).map_err(mal)?;
    let out = child.wait_with_output().map_err(mal)?;
    if !out.status.success() {
        return Err(format!("las importaciones ({}) fallaron en Python: {}", tools.display(), out.status));
    }
    let mut m = HashMap::new();
    for l in String::from_utf8_lossy(&out.stdout).lines() {
        let v: Vec<&str> = l.split(' ').collect();
        if v.len() == 4 && names.contains(v[0]) {
            m.insert(v[0].to_string(), (v[1] == "1", v[2] == "1", v[3].parse().map_err(|_| "máscara ilegible")?));
        }
    }
    if m.len() != names.len() {
        return Err(format!("las importaciones: Python contestó {} de {}", m.len(), names.len()));
    }
    Ok(m)
}

/// dcd.fix_switches y dcd.fix_imports
fn arreglos(a: &Args, p: &Patrones, parsed: &mut [Funcion]) -> Res<()> {
    let abi = a.abi_indirect;
    let importados: Option<HashMap<String, (bool, bool, u64)>> = if abi {
        let names: BTreeSet<&str> = parsed
            .par_iter()
            .flat_map_iter(|f| {
                (0..f.nodes.len())
                    .filter(|&i| es_importacion(f, i))
                    .map(|i| llamados(f, i))
                    .filter(|v| !v.is_empty() && v.iter().all(|n| n.starts_with("__imp__") && !n.starts_with("__imp__sub_")))
                    .flatten()
                    .collect::<Vec<_>>()
            })
            .collect::<Vec<_>>()
            .into_iter()
            .collect();
        Some(if names.is_empty() { HashMap::new() } else { preguntar(a, &names)? })
    } else {
        None
    };
    parsed.par_iter_mut().for_each(|f| {
        for i in 0..f.nodes.len() {
            let text: Vec<&str> = f.sentencias(i).iter().map(|x| x.1).collect();
            let text = text.join(" ");
            if abi && (text.contains("REX_CALL_INDIRECT") || text.contains("REX_PROMOTED")) && !text.contains("ppc_trap") {
                f.nodes[i].uso = ABI_IN;
            }
            let Some(m) = p.switch.captures(&text) else { continue };
            f.nodes[i].uso |= regs(&m[1]);
            if i > 0 && f.nodes[i - 1].mn == "mtctr" {
                let st = f.sentencias(i - 1);
                if st.len() == 1 && p.mtctr.is_match(st[0].1) {
                    f.nodes[i - 1].uso = 0;
                }
            }
        }
        let Some(tabla) = &importados else { return };
        for i in 0..f.nodes.len() {
            if !es_importacion(f, i) {
                continue;
            }
            let names = llamados(f, i);
            if names.is_empty()
                || !names.iter().all(|n| {
                    n.starts_with("__imp__") && !n.starts_with("__imp__sub_") && tabla.get(*n).is_some_and(|x| !x.0)
                })
            {
                continue;
            }
            f.nodes[i].uso = if names.iter().any(|n| tabla[*n].1) {
                ABI_IN
            } else {
                names.iter().fold(0, |m, n| m | tabla[*n].2)
            };
        }
    });
    Ok(())
}

pub fn dead_ctx(a: &Args) -> Res<()> {
    if a.restore_only {
        println!("dead_ctx_defs: off (experimental): {} files restored to their statements", restaurar_dead(&a.gen)?.len());
        return Ok(());
    }
    let mut reloj = Reloj::new();
    let mut antes = Antes::new();
    if !a.check {
        antes = restaurar_dead(&a.gen)?;
        if !antes.is_empty() {
            println!("dead_ctx_defs: {} files restored to their statements before the analysis", antes.len());
        }
    }
    let ficheros = arbol::cargar(&a.gen)?;
    let named = arbol::named_functions(&a.gen)?;
    reloj.paso("cargar");
    let mut b = base(a, &ficheros, &named)?;
    for (name, addr) in &named {
        if b.taken.get(addr).is_some_and(|m| !m.en.is_empty()) {
            b.hooked.insert(name.clone());
        }
    }
    reloj.paso("funciones y direcciones");
    let p = Patrones::new();
    let mut parsed = analizar(&mut b);
    arreglos(a, &p, &mut parsed)?;
    let hand = a.root.join("app/src/cpu/hot/hand.txt");
    if hand.exists() {
        let re = Regex::new(r"^([0-9A-Fa-f]{8})\b").unwrap();
        como_originales(&mut parsed, &direcciones(&arbol::leer(&hand)?, &re));
    }
    reloj.paso("analizar");
    let v = vivos(&parsed, &b, a.abi_indirect)?;
    reloj.paso("vivos");

    struct Hecho {
        kept: Vec<String>,
        left: Vec<&'static str>,
        edits: Vec<(u32, String, String)>,
    }
    let idx = &b.idx;
    let hechos: Vec<Hecho> = parsed
        .par_iter()
        .enumerate()
        .map(|(fi, f)| {
            let mut h = Hecho { kept: vec![], left: vec![], edits: vec![] };
            let n = f.nodes.len();
            if n == 0 {
                return h;
            }
            let pr = preds(f);
            let fuera = v.live_out[fi];
            let mut removed = vec![false; n];
            let mut orden: Vec<(&'static str, Vec<(u32, String)>)> = Vec::new();
            let mut dropped = vec![false; n];
            let una = |i: usize| {
                let d = f.nodes[i].defn;
                d != 0 && d & (d - 1) == 0
            };
            let salida = |i: usize, live: &[u64]| {
                f.succ(i).iter().fold(if f.nodes[i].exit { fuera } else { 0 }, |m, &s| m | live[s as usize])
            };
            let live_in = loop {
                let live_in = backward(f, &pr, |i| if dropped[i] { 0 } else { uso(f, i, &v.ue, idx) }, fuera);
                let mut new = false;
                for i in 0..n {
                    if removed[i] || !una(i) || f.nodes[i].defn & NEVER_DEAD != 0 {
                        continue;
                    }
                    if f.nodes[i].defn & salida(i, &live_in) != 0 {
                        continue;
                    }
                    let Ok(verdict) = removable(&p, f, i) else { continue };
                    removed[i] = true;
                    if verdict.0 != "record forms (cr0 kept)" {
                        dropped[i] = true;
                    }
                    orden.push(verdict);
                    new = true;
                }
                if !new {
                    break live_in;
                }
            };
            for i in 0..n {
                if !una(i) || removed[i] {
                    continue;
                }
                if f.nodes[i].defn & salida(i, &live_in) == 0 {
                    let why = match removable(&p, f, i) {
                        Ok(x) => x.0,
                        Err(e) => e,
                    };
                    h.kept.push(format!("kept: {why}"));
                }
            }
            let lines: Vec<&str> = b.cuerpos[fi].texto.split('\n').collect();
            for (what, edits) in orden {
                h.left.push(what);
                for (k, new) in edits {
                    h.edits.push((k, lines[k as usize].trim().to_string(), new));
                }
            }
            h
        })
        .collect();
    let mut counts = Cuenta::default();
    let mut per_function: Vec<(u32, usize)> = Vec::new();
    // fichero -> {(función, línea): (texto, sustituto)}
    let mut rewrite: HashMap<usize, HashMap<(u32, u32), (String, String)>> = HashMap::new();
    for (fi, h) in hechos.into_iter().enumerate() {
        h.kept.iter().for_each(|k| counts.suma(k));
        h.left.iter().for_each(|k| counts.suma(&format!("left out: {k}")));
        let c = &b.cuerpos[fi];
        if !h.left.is_empty() {
            per_function.push((c.addr, h.left.len()));
        }
        for (k, orig, new) in h.edits {
            rewrite.entry(c.fichero).or_default().insert((c.addr, k), (orig, new));
        }
    }
    for (k, n) in counts.most_common() {
        println!("dead_ctx_defs: {n:8}  {k}");
    }
    println!("dead_ctx_defs: {} functions with writes left out", per_function.len());
    if let Some(list) = &a.list {
        per_function.sort_by_key(|x| std::cmp::Reverse(x.1));
        let t: String = per_function.iter().map(|(a, n)| format!("sub_{a:08X} {n}\n")).collect();
        arbol::escribir(list, &t)?;
    }
    if a.check {
        return Ok(());
    }
    reloj.paso("elegir");
    let por_nombre: HashMap<&str, u32> = b.cx_named.iter().copied().collect();
    let changed = ficheros
        .par_iter()
        .enumerate()
        .map(|(fi, f)| {
            let text = &f.texto;
            if text.contains("REX_DEAD_DEF(") || text.contains("REX_DEAD_REC(") {
                return Err(format!("dead_ctx_defs: {} still has the macros of this step after restore()", f.ruta.display()));
            }
            let Some(dead) = rewrite.get(&fi) else { return Ok(0) };
            let mut lines: Vec<std::borrow::Cow<str>> = text.split('\n').map(Into::into).collect();
            let mut i = 0;
            while i < lines.len() {
                let name = lines[i].strip_prefix("DEFINE_REX_FUNC(").and_then(|s| s.strip_suffix(") {")).map(|s| {
                    s.strip_prefix("__imp__").filter(|r| !r.is_empty()).unwrap_or(s).to_string()
                });
                let Some(name) = name.filter(|n| !n.is_empty() && n.chars().all(es_palabra)) else {
                    i += 1;
                    continue;
                };
                let addr = match name.strip_prefix("sub_").filter(|h| {
                    h.len() == 8 && h.bytes().all(|b| b.is_ascii_digit() || (b'A'..=b'F').contains(&b))
                }) {
                    Some(h) => u32::from_str_radix(h, 16).ok(),
                    None => por_nombre.get(name.as_str()).copied(),
                };
                let mut j = i + 1;
                while j < lines.len() && lines[j] != "}" {
                    j += 1;
                }
                if let Some(addr) = addr {
                    for k in i + 1..j {
                        let Some((original, new)) = dead.get(&(addr, (k - i - 1) as u32)) else { continue };
                        if lines[k].trim() != original {
                            return Err(format!(
                                "dead_ctx_defs: {} line {} is not the analysed statement",
                                f.ruta.display(),
                                k + 1
                            ));
                        }
                        let indent = &lines[k][..lines[k].len() - lines[k].trim_start().len()];
                        lines[k] = if new.is_empty() { "".into() } else { format!("{indent}{new}").into() };
                    }
                }
                i = j + 1;
            }
            let new = lines.join("\n");
            if new == *text {
                return Ok(0);
            }
            arbol::escribir(&f.ruta, &new)?;
            match antes.get(&f.ruta) {
                Some((before, at, mt)) if *before == new => {
                    let times = fs::FileTimes::new().set_accessed(*at).set_modified(*mt);
                    fs::File::options()
                        .write(true)
                        .open(&f.ruta)
                        .and_then(|h| h.set_times(times))
                        .map_err(|e| e.to_string())?;
                    Ok(0)
                }
                _ => Ok(1),
            }
        })
        .collect::<Res<Vec<usize>>>()?;
    escribir_macros(&a.gen, DEAD_MACROS, DEAD_MARKER, DEAD_END, "dead_ctx_defs")?;
    println!("dead_ctx_defs: {} files changed", changed.iter().sum::<usize>());
    reloj.paso("escribir");
    Ok(())
}

// --- leaf_dead_stores ------------------------------------------------------------------------------------------------

const LEAF_MARKER: &str = "// rexglue ports: leaf write-backs no caller can read (tools/leaf_dead_stores.py)";
const LEAF_END: &str = "// (end of the macros of tools/leaf_dead_stores.py)\n";
const LEAF_MACROS: &str = include_str!("leaf_macros.h");

fn reg_name(bit: u32) -> String {
    if bit < 32 {
        format!("r{bit}")
    } else {
        format!("f{}", bit - 32)
    }
}

pub fn leaf(a: &Args) -> Res<()> {
    let mut reloj = Reloj::new();
    let ficheros = arbol::cargar(&a.gen)?;
    let named = arbol::named_functions(&a.gen)?;
    reloj.paso("cargar");
    let mut b = base(a, &ficheros, &named)?;
    reloj.paso("funciones y direcciones");
    let mut parsed = analizar(&mut b);
    let primera = Regex::new(r"^([0-9A-Fa-f]{8})\b").unwrap();
    let hand = arbol::leer(&a.root.join("app/src/cpu/hot/hand.txt"))?;
    como_originales(&mut parsed, &direcciones(&hand, &primera));
    let starts: HashSet<u32> = b.idx.keys().copied().collect();
    if !std::env::var("SASRT_LIVE_OUT_LISTS_NAMED").is_ok_and(|v| v == "1") {
        let re = Regex::new(r"^\s*(?:sub_)?([0-9A-Fa-f]{8})\b").unwrap();
        let mut listed = HashSet::new();
        for n in ["localized.txt", "localized_bulk.txt"] {
            if let Some(t) = arbol::leer_tolerante(&a.root.join("app/src/cpu/hot").join(n)) {
                listed.extend(direcciones(&t, &re));
            }
        }
        let copies: HashSet<u32> =
            listed.into_iter().filter(|x| starts.contains(x) && !b.taken.contains_key(x)).collect();
        let n = como_originales(&mut parsed, &copies);
        println!(
            "leaf_dead_stores: {n} calls through {} localized copies' hooks counted as calls of the original",
            copies.len()
        );
    }
    println!(
        "leaf_dead_stores: {} functions, {} guest instructions; {} functions have an address outside direct calls",
        parsed.len(),
        parsed.iter().map(|f| f.nodes.len()).sum::<usize>(),
        b.taken.len()
    );
    // (Python cuenta aquí conjuntos de cadenas: el orden de los empates cambia en cada ejecución)
    let mut reasons: BTreeMap<String, usize> = BTreeMap::new();
    for m in b.taken.values() {
        for (bit, name) in [(DATO, "data word"), (LIS, "lis pair"), (ENTRADA, "entry point"), (PROMOVIDA, "promoted target")] {
            if m.marcas & bit != 0 {
                *reasons.entry(name.into()).or_default() += 1;
            }
        }
        for f in &m.en {
            *reasons.entry(format!("named in {f}")).or_default() += 1;
        }
    }
    let mut reasons: Vec<(String, usize)> = reasons.into_iter().collect();
    reasons.sort_by_key(|x| std::cmp::Reverse(x.1));
    println!("  found as: {}", reasons.iter().map(|(k, v)| format!("{k} {v}")).collect::<Vec<_>>().join(", "));
    reloj.paso("analizar");
    let v = vivos(&parsed, &b, false)?;
    reloj.paso("vivos");

    let unknown: HashSet<u32> = parsed
        .iter()
        .flat_map(|f| f.nodes.iter().filter_map(|n| n.call.filter(|c| !c.1).map(|c| c.0)))
        .collect();
    let direct: HashSet<u32> = parsed.iter().flat_map(|f| f.nodes.iter().filter_map(|n| n.call.map(|c| c.0))).collect();
    let mut why = Cuenta::default();
    for (i, c) in b.cuerpos.iter().enumerate() {
        if !c.texto.contains("REX_LEAF_") {
            continue;
        }
        why.suma(if v.live_out[i] != ALL {
            "analysed"
        } else if b.taken.contains_key(&c.addr) {
            "address taken"
        } else if !direct.contains(&c.addr) {
            "no direct caller"
        } else if unknown.contains(&c.addr) {
            "called as a hooked sub_X"
        } else {
            "everything live after a call site"
        });
    }
    println!(
        "  leaf functions: {}",
        why.most_common().iter().map(|(k, v)| format!("{k} {v}")).collect::<Vec<_>>().join(", ")
    );

    if !a.check {
        let mut orden: Vec<usize> = (0..b.cuerpos.len()).collect();
        orden.sort_by_key(|&i| b.cuerpos[i].addr);
        let gen = std::path::absolute(&a.gen).map_err(|e| e.to_string())?;
        let out = J::O(vec![
            ("gen".into(), J::S(gen.to_string_lossy().into_owned())),
            (
                "live_out".into(),
                J::O(orden.iter().map(|&i| (format!("{:08X}", b.cuerpos[i].addr), J::U(v.live_out[i]))).collect()),
            ),
        ]);
        let mut t = String::new();
        out.escribir(&mut t, false);
        arbol::escribir(&a.root.join("out").join("leaf_live_out.json"), &t)?;
    }

    let store = Regex::new(r"REX_LEAF_(?:STORE|DEAD_R|DEAD_F)\((\w+), ([rf]\d+)\)").unwrap();
    let (mut stores, mut dead, mut funcs_with, mut r_, mut f_) = (0, 0, 0, 0, 0);
    let mut lista: Vec<(u32, Vec<String>, u64)> = Vec::new();
    let mut rewrite: HashMap<usize, HashMap<u32, HashSet<String>>> = HashMap::new();
    for (i, c) in b.cuerpos.iter().enumerate() {
        let keep = v.live_out[i] | ALWAYS | !VOLATILE;
        let found: Vec<&str> = store.captures_iter(c.texto).map(|m| m.get(2).unwrap().as_str()).collect();
        if found.is_empty() {
            continue;
        }
        stores += found.len();
        let gone: BTreeSet<&str> = found.iter().copied().filter(|x| regs(x) & keep == 0).collect();
        if gone.is_empty() {
            continue;
        }
        funcs_with += 1;
        dead += found.iter().filter(|x| gone.contains(**x)).count();
        for g in &gone {
            if g.starts_with('r') {
                r_ += 1;
            } else {
                f_ += 1;
            }
        }
        let gone: Vec<String> = gone.into_iter().map(str::to_string).collect();
        rewrite.entry(c.fichero).or_default().insert(c.addr, gone.iter().cloned().collect());
        lista.push((c.addr, gone, v.live_out[i]));
    }
    println!(
        "leaf_dead_stores: {stores} leaf write-backs in the tree; {dead} of them (in {funcs_with} functions) write a \
         register no caller can read: {r_} general, {f_} float register write-backs per function"
    );
    if let Some(list) = &a.list {
        lista.sort_by_key(|x| x.0);
        let t: String = lista
            .iter()
            .map(|(a, g, lo)| {
                let vivos: Vec<String> =
                    (0..64).filter(|&b| lo >> b & 1 != 0 && VOLATILE >> b & 1 != 0).map(reg_name).collect();
                format!("sub_{a:08X} {} live-out {}\n", g.join(" "), vivos.join(" "))
            })
            .collect();
        arbol::escribir(list, &t)?;
    }
    if a.check {
        return Ok(());
    }
    let undo = Regex::new(r"REX_LEAF_DEAD_[RF]\((\w+), ([rf]\d+)\)").unwrap();
    let marca = Regex::new(r"REX_LEAF_STORE\((\w+), ([rf]\d+)\)").unwrap();
    let changed = ficheros
        .par_iter()
        .enumerate()
        .map(|(fi, f)| {
            let text = &f.texto;
            let mut new = if text.contains("REX_LEAF_DEAD_") {
                undo.replace_all(text, "REX_LEAF_STORE(${1}, ${2})").into_owned()
            } else {
                text.clone()
            };
            if let Some(dead) = rewrite.get(&fi) {
                // como en Python: solo las cabeceras sub_X cambian de función (las con nombre heredan la anterior)
                let mut gone: Option<&HashSet<String>> = None;
                let out: Vec<std::borrow::Cow<str>> = new
                    .split('\n')
                    .map(|line| {
                        let head = line
                            .strip_prefix("DEFINE_REX_FUNC(")
                            .and_then(|s| s.strip_suffix(") {"))
                            .and_then(|s| s.strip_prefix("__imp__").unwrap_or(s).strip_prefix("sub_"))
                            .filter(|h| h.len() == 8 && h.bytes().all(|b| b.is_ascii_digit() || (b'A'..=b'F').contains(&b)));
                        if let Some(h) = head {
                            gone = dead.get(&u32::from_str_radix(h, 16).unwrap());
                        } else if let Some(g) = gone {
                            if line.contains("REX_LEAF_STORE(") {
                                return marca.replace_all(line, |m: &regex::Captures| {
                                    if g.contains(&m[2]) {
                                        format!("REX_LEAF_DEAD_{}({}, {})", m[2][..1].to_uppercase(), &m[1], &m[2])
                                    } else {
                                        m[0].to_string()
                                    }
                                });
                            }
                        }
                        line.into()
                    })
                    .collect();
                new = out.join("\n");
            }
            if new == *text {
                return Ok(0);
            }
            arbol::escribir(&f.ruta, &new)?;
            Ok(1)
        })
        .collect::<Res<Vec<usize>>>()?;
    escribir_macros(&a.gen, LEAF_MACROS, LEAF_MARKER, LEAF_END, "leaf_dead_stores")?;
    println!("leaf_dead_stores: {} files written", changed.iter().sum::<usize>());
    reloj.paso("escribir");
    Ok(())
}
