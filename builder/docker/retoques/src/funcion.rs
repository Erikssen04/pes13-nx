//! lds.parse_function + lds.defuse + lds.resolve_stubs + dcd.chunks_of + dcd.fix_named_calls, en una sola pasada.
use crate::arbol::es_palabra;
use std::collections::{HashMap, HashSet};

pub const ALL: u64 = u64::MAX;
pub const fn r(n: u32) -> u64 {
    1 << n
}
const fn f(n: u32) -> u64 {
    1 << (32 + n)
}

/// lds.regs
pub fn regs(text: &str) -> u64 {
    let b = text.as_bytes();
    let mut m = 0;
    let mut i = 0;
    while i < b.len() {
        let c = b[i];
        if (c == b'r' || c == b'f') && !text[..i].chars().next_back().is_some_and(es_palabra) {
            let mut j = i + 1;
            let mut n: u32 = 0;
            while j < b.len() && b[j].is_ascii_digit() {
                n = n.saturating_mul(10).saturating_add((b[j] - b'0') as u32);
                j += 1;
            }
            if j > i + 1 && !text[j..].chars().next().is_some_and(es_palabra) {
                if n < 32 {
                    m |= if c == b'r' { r(n) } else { f(n) };
                }
                i = j;
                continue;
            }
        }
        i += 1;
    }
    m
}

/// `(rN)` en la posición: devuelve "rN".
fn reg_entre_parentesis(s: &str) -> Option<&str> {
    let b = s.as_bytes();
    if b.len() < 4 || b[0] != b'(' || b[1] != b'r' {
        return None;
    }
    let mut j = 2;
    while j < b.len() && b[j].is_ascii_digit() {
        j += 1;
    }
    (j > 2 && j < b.len() && b[j] == b')').then(|| &s[1..j])
}

fn address_operand(op: &str) -> u64 {
    let s = op.strip_prefix('-').unwrap_or(op);
    let k = s.find(|c| !es_palabra(c)).unwrap_or(s.len());
    let reg = match reg_entre_parentesis(&s[k..]) {
        Some(x) if s[k..].len() == x.len() + 2 => x,
        _ => op,
    };
    if reg == "r0" || reg == "0" {
        0
    } else {
        regs(reg)
    }
}

fn buscar_parentesis(op: &str) -> Option<&str> {
    memchr::memchr_iter(b'(', op.as_bytes()).find_map(|i| reg_entre_parentesis(&op[i..]))
}

const WRITE_FIRST: &str = "add addc adde addic addme addze and andc andi andis clrldi clrlwi cntlzd cntlzw divd divdu divw \
divwu eqv extsb extsh extsw fabs fadd fadds fcfid fctid fctidz fctiw fctiwz fdiv fdivs fmadd fmadds fmr fmsub fmsubs \
fmul fmuls fnabs fneg fnmadd fnmadds fnmsub fnmsubs frsp fsel fsqrt fsqrts fsub fsubs mflr mfmsr mfocrf mfcr mftb mffs \
mfctr mfxer mulhw mulhwu mulhd mulhdu mulld mulli mullw neg nor not or orc ori oris rldicl rldicr rldic rldcl rotldi \
rotlw rotlwi rlwinm rlwnm sld slw srad sradi sraw srawi srd srw subf subfc subfe subfic subfme subfze xor xori xoris \
mr li lis extlwi extrwi slwi srwi sldi srdi clrrwi clrrdi";
const LOADS: &str = "lbz lbzu lbzux lbzx ld ldarx ldbrx ldu ldux ldx lfd lfdu lfdux lfdx lfs lfsu lfsux lfsx lha lhau lhaux \
lhax lhz lhzu lhzux lhzx lwa lwarx lwax lwaux lwbrx lhbrx lwz lwzu lwzux lwzx";
const VLOADS: &str = "lvebx lvehx lvewx lvewx128 lvlx lvlx128 lvlxl lvlxl128 lvrx lvrx128 lvrxl lvrxl128 lvsl lvsl128 lvsr \
lvsr128 lvx lvx128 lvxl lvxl128";
const STORES: &str = "stb stbu stbux stbx std stdbrx stdcx stdu stdux stdx stfd stfdu stfdux stfdx stfiwx stfs stfsu stfsux \
stfsx sth sthbrx sthu sthux sthx stw stwbrx stwcx stwu stwux stwx stvebx stvehx stvewx stvewx128 stvlx stvlx128 stvlxl \
stvlxl128 stvrx stvrx128 stvrxl stvrxl128 stvx stvx128 stvxl stvxl128";
const READS: &str = "cmpd cmpdi cmpld cmpldi cmplw cmplwi cmpw cmpwi fcmpu fcmpo mtctr mtlr mtcr mtcrf mtxer mtmsr mtmsrd \
mtfsf mtspr dcbf dcbst dcbt dcbtst dcbz dcbzl dcbi icbi";
const NONE: &str = "nop sync lwsync eieio isync db16cyc cctpl cctpm cctph mtfsfi mtfsb0 mtfsb1 crand crandc creqv crnand crnor \
cror crorc crxor crset crclr crnot crmove mcrf";

#[derive(Clone, Copy)]
enum Clase {
    WriteFirst,
    Loads,
    VLoads,
    Stores,
    Reads,
    Nada,
}

pub struct Tablas(HashMap<&'static str, Clase>);

impl Tablas {
    pub fn new() -> Self {
        let mut m = HashMap::new();
        for (lista, c) in [
            (WRITE_FIRST, Clase::WriteFirst),
            (LOADS, Clase::Loads),
            (VLOADS, Clase::VLoads),
            (STORES, Clase::Stores),
            (READS, Clase::Reads),
            (NONE, Clase::Nada),
        ] {
            for w in lista.split_whitespace() {
                m.insert(w, c);
            }
        }
        Tablas(m)
    }

    /// lds.defuse: (escritos, leídos)
    pub fn defuse(&self, mn: &str, operands: &str) -> (u64, u64) {
        let base = mn.trim_end_matches('.').trim_end_matches(['+', '-']);
        let ops: Vec<&str> =
            if operands.trim().is_empty() { vec![] } else { operands.split(',').map(str::trim).collect() };
        let clase = self.0.get(base).copied();
        if base.starts_with('v') || matches!(clase, Some(Clase::Nada)) || base.starts_with('b') {
            return (0, 0);
        }
        if base.starts_with("td") || base.starts_with("tw") || base == "trap" || base == ".long" || base == "sc" {
            return (0, ALL);
        }
        let n = ops.len();
        let resto = |k: usize| if n > k { regs(&ops[k..].join(",")) } else { 0 };
        if matches!(clase, Some(Clase::WriteFirst)) && n > 0 {
            return (regs(ops[0]), resto(1));
        }
        if matches!(base, "addi" | "addis" | "la") && n == 3 {
            return (regs(ops[0]), if ops[1] == "r0" { 0 } else { regs(ops[1]) });
        }
        if matches!(base, "rlwimi" | "rldimi" | "insrwi" | "inslwi" | "insrdi") && n > 0 {
            return (regs(ops[0]), resto(0));
        }
        let u = base.ends_with('u') || base.ends_with("ux");
        match clase {
            Some(Clase::Loads) if n >= 2 => {
                let mut usa = address_operand(ops[1]) | resto(2);
                let mut escribe = regs(ops[0]);
                if u && !matches!(base, "lwbrx" | "ldbrx" | "lhbrx") {
                    let m = regs(buscar_parentesis(ops[1]).unwrap_or(ops[1]));
                    escribe |= m;
                    usa |= m;
                }
                (escribe, usa)
            }
            Some(Clase::VLoads) if n >= 2 => (0, address_operand(ops[1]) | resto(2)),
            Some(Clase::Stores) if n >= 2 => {
                let mut usa = regs(ops[0]) | address_operand(ops[1]) | resto(2);
                let mut escribe = 0;
                if u {
                    escribe = regs(buscar_parentesis(ops[1]).unwrap_or(ops[1]));
                    usa |= escribe;
                }
                (escribe, usa)
            }
            Some(Clase::Reads) => {
                if base.starts_with("dcb") || base == "icbi" {
                    (0, if n > 0 { address_operand(ops[0]) | resto(1) } else { 0 })
                } else {
                    (0, resto(0))
                }
            }
            _ => (0, ALL),
        }
    }
}

impl Default for Tablas {
    fn default() -> Self {
        Self::new()
    }
}

/// lds.COMMENT: `\t// mnemónico operandos` (operandos sin recortar por la derecha).
pub fn comentario(line: &str) -> Option<(&str, &str)> {
    let s = line.strip_prefix("\t// ")?;
    let k = s.find(char::is_whitespace).unwrap_or(s.len());
    if k == 0 {
        return None;
    }
    Some((&s[..k], s[k..].trim_start_matches([' ', '\t'])))
}

fn hex8(s: &str) -> Option<u32> {
    let b = s.as_bytes();
    if b.len() < 8 || !b[..8].iter().all(|c| c.is_ascii_digit() || (b'A'..=b'F').contains(c)) {
        return None;
    }
    u32::from_str_radix(&s[..8], 16).ok()
}

/// `loc_XXXXXXXX:` al principio de la línea.
fn etiqueta(line: &str) -> Option<u32> {
    let s = line.strip_prefix("loc_")?;
    let v = hex8(s)?;
    (s.as_bytes().get(8) == Some(&b':')).then_some(v)
}

/// Todos los destinos de `\bgoto loc_X;` de una línea.
fn gotos(line: &str) -> impl Iterator<Item = u32> + '_ {
    let mut from = 0;
    std::iter::from_fn(move || loop {
        let i = from + line[from..].find("goto loc_")?;
        from = i + 9;
        if line[..i].chars().next_back().is_some_and(es_palabra) {
            continue;
        }
        let s = &line[i + 9..];
        if let Some(v) = hex8(s) {
            if s.as_bytes().get(8) == Some(&b';') {
                return Some(v);
            }
        }
    })
}

/// lds.resolve_stubs como tabla destino -> destino final (solo cambian los destinos de los goto).
fn stubs(lines: &[&str]) -> HashMap<u32, u32> {
    let mut target = HashMap::new();
    for (i, line) in lines.iter().enumerate() {
        let Some(lab) = etiqueta(line) else { continue };
        for text in &lines[i + 1..] {
            if comentario(text).is_some() || etiqueta(text).is_some() {
                break;
            }
            let t = text.trim();
            if let Some(s) = t.strip_prefix("goto loc_") {
                if let Some(v) = hex8(s) {
                    if &s[8..] == ";" {
                        target.insert(lab, v);
                        break;
                    }
                }
            }
            if !t.is_empty() && !t.starts_with("REX_LOOP_IN(") && !t.starts_with("REX_LOOP_OUT(") {
                break;
            }
        }
    }
    target
}

fn destino(target: &HashMap<u32, u32>, mut l: u32) -> u32 {
    let mut seen = HashSet::new();
    while let Some(&n) = target.get(&l) {
        if !seen.insert(l) {
            break;
        }
        l = n;
    }
    l
}

/// El principio de la palabra que acaba en `p`.
fn palabra_antes(line: &str, p: usize) -> usize {
    let mut i = p;
    for c in line[..p].chars().rev() {
        if !es_palabra(c) {
            break;
        }
        i -= c.len_utf8();
    }
    i
}

/// Las posiciones de "(ctx, base)".
fn llamadas(line: &str) -> impl Iterator<Item = usize> + '_ {
    line.match_indices("(ctx, base)").map(|m| m.0)
}

fn es_sub(s: &str) -> Option<u32> {
    let h = s.strip_prefix("sub_")?;
    if h.len() != 8 {
        return None;
    }
    hex8(h)
}

/// lds.CALL.search: (dirección, known, fin)
fn call(line: &str) -> Option<(u32, bool, usize)> {
    for p in llamadas(line) {
        let w = &line[palabra_antes(line, p)..p];
        let (name, imp) = match w.strip_prefix("__imp__") {
            Some(x) => (x, true),
            None => (w, false),
        };
        if let Some(a) = es_sub(name) {
            return Some((a, imp, p + 11));
        }
        // REX_INL(sub_X)(ctx, base)
        if let Some(s) = line[..p].strip_suffix(')') {
            if s.len() >= 12 && s.is_char_boundary(s.len() - 12) {
                if let Some(a) = es_sub(&s[s.len() - 12..]) {
                    if s[..s.len() - 12].ends_with("REX_INL(") {
                        return Some((a, true, p + 11));
                    }
                }
            }
        }
    }
    None
}

fn otras(line: &str) -> impl Iterator<Item = &str> + '_ {
    llamadas(line).filter_map(move |p| {
        let w = &line[palabra_antes(line, p)..p];
        (!w.is_empty()).then_some(w)
    })
}

fn es_save_helper(name: &str) -> bool {
    let Some(s) = name.strip_prefix("__save").or_else(|| name.strip_prefix("__rest")) else { return false };
    let Some(s) = ["vmx", "gprlr", "fpr"].iter().find_map(|x| s.strip_prefix(x)) else { return false };
    s.strip_prefix('_').is_some_and(|d| !d.is_empty() && d.bytes().all(|b| b.is_ascii_digit()))
}

pub struct Node<'a> {
    pub mn: &'a str,
    pub ops: &'a str,
    pub uso: u64,
    pub defn: u64,
    pub exit: bool,
    /// la llamada es de cola (la función vuelve justo después)
    pub tail: bool,
    pub call: Option<(u32, bool)>,
    /// para tools/reg_liveness.py: llamada indirecta o promovida / llamada a algo con nombre que no se analiza
    pub indirecta: bool,
    pub gancho: bool,
    succ: (u32, u32),
    lineas: (u32, u32),
}

/// Una función analizada: nodos, sucesores y las sentencias (línea, texto) de cada instrucción, sin copiar texto.
pub struct Funcion<'a> {
    pub nodes: Vec<Node<'a>>,
    succ: Vec<u32>,
    lineas: Vec<(u32, &'a str)>,
}

impl<'a> Funcion<'a> {
    pub fn succ(&self, i: usize) -> &[u32] {
        let (a, b) = self.nodes[i].succ;
        &self.succ[a as usize..b as usize]
    }
    pub fn sentencias(&self, i: usize) -> &[(u32, &'a str)] {
        let (a, b) = self.nodes[i].lineas;
        &self.lineas[a as usize..b as usize]
    }
    pub fn contiene(&self, i: usize, s: &str) -> bool {
        self.sentencias(i).iter().any(|(_, t)| t.contains(s))
    }
}

/// lds.forward_undefined: por nodo, los registros que quizá no se han escrito en algún camino desde la entrada.
pub fn forward_undefined(f: &Funcion) -> Vec<u64> {
    let n = f.nodes.len();
    let mut state = vec![0u64; n];
    if n == 0 {
        return state;
    }
    state[0] = ALL;
    let mut work = vec![0usize];
    let mut queued = vec![false; n];
    queued[0] = true;
    while let Some(i) = work.pop() {
        queued[i] = false;
        let out = state[i] & !f.nodes[i].defn;
        for &s in f.succ(i) {
            let s = s as usize;
            let new = state[s] | out;
            if new != state[s] {
                state[s] = new;
                if !queued[s] {
                    queued[s] = true;
                    work.push(s);
                }
            }
        }
    }
    state
}

/// Los predecesores de cada nodo, para repetir `backward` sin rehacerlos.
pub struct Preds(Vec<u32>, Vec<u32>);

pub fn preds(f: &Funcion) -> Preds {
    let n = f.nodes.len();
    let mut at = vec![0u32; n + 1];
    for i in 0..n {
        for &s in f.succ(i) {
            at[s as usize + 1] += 1;
        }
    }
    for i in 0..n {
        at[i + 1] += at[i];
    }
    let mut next = at.clone();
    let mut v = vec![0u32; at[n] as usize];
    for i in 0..n {
        for &s in f.succ(i) {
            v[next[s as usize] as usize] = i as u32;
            next[s as usize] += 1;
        }
    }
    Preds(at, v)
}

/// lds.backward: live-in por nodo con `boundary` vivo en las salidas.
pub fn backward(f: &Funcion, p: &Preds, use_of: impl Fn(usize) -> u64, boundary: u64) -> Vec<u64> {
    let n = f.nodes.len();
    let mut live = vec![0u64; n];
    let mut work: Vec<usize> = (0..n).collect();
    let mut queued = vec![true; n];
    while let Some(i) = work.pop() {
        queued[i] = false;
        let node = &f.nodes[i];
        let mut out = if node.exit { boundary } else { 0 };
        for &s in f.succ(i) {
            out |= live[s as usize];
        }
        let new = use_of(i) | (out & !node.defn);
        if new != live[i] {
            live[i] = new;
            for &q in &p.1[p.0[i] as usize..p.0[i + 1] as usize] {
                let q = q as usize;
                if !queued[q] {
                    queued[q] = true;
                    work.push(q);
                }
            }
        }
    }
    live
}

/// Los predecesores de cada nodo, en listas.
pub fn preds_de(f: &Funcion) -> Vec<Vec<u32>> {
    let mut v = vec![Vec::new(); f.nodes.len()];
    for i in 0..f.nodes.len() {
        for &s in f.succ(i) {
            v[s as usize].push(i as u32);
        }
    }
    v
}

pub struct Contexto<'c> {
    pub tablas: Tablas,
    pub hooks: HashSet<String>,
    pub named: HashMap<&'c str, u32>,
    pub hooked: HashSet<String>,
}

fn hook_block(chunk: &[(u32, &str)], mut k: usize, node: &mut Node, targets: &mut Vec<u32>, st: &HashMap<u32, u32>) -> usize {
    let llaves = |s: &str| s.matches('{').count() as i64 - s.matches('}').count() as i64;
    let mut depth = llaves(chunk[k].1);
    k += 1;
    while k < chunk.len() {
        if depth <= 0 {
            if !chunk[k].1.starts_with("else") {
                break;
            }
            depth = 0;
        }
        let line = chunk[k].1;
        if let Some(g) = gotos(line).next() {
            targets.push(destino(st, g));
        } else if tiene_palabra(line, "return;") {
            node.exit = true;
        }
        if call(line).is_some() || otras(line).next().is_some() {
            node.uso = ALL;
        }
        depth += llaves(line);
        k += 1;
    }
    k
}

/// re.search(r'\breturn;', line)
fn tiene_palabra(line: &str, w: &str) -> bool {
    line.match_indices(w).any(|(i, _)| !line[..i].chars().next_back().is_some_and(es_palabra))
}

/// `^(\{.*)?return;( \})?$`
fn es_return(line: &str) -> bool {
    [line.strip_suffix("return;"), line.strip_suffix("return; }")]
        .into_iter()
        .flatten()
        .any(|p| p.is_empty() || p.starts_with('{'))
}

/// (imp, nombre) de dcd.NAMED_CALL en una posición.
fn named_call(line: &str, p: usize) -> Option<(bool, &str)> {
    let w = &line[palabra_antes(line, p)..p];
    let ini = |s: &str| s.bytes().next().is_some_and(|c| c.is_ascii_alphabetic() || c == b'_') && s.is_ascii();
    if let Some(x) = w.strip_prefix("__imp__") {
        if ini(x) {
            return Some((true, x));
        }
    }
    ini(w).then_some((false, w))
}

impl Contexto<'_> {
    pub fn parse<'a>(&self, texto: &'a str) -> Funcion<'a> {
        let lines: Vec<&'a str> = texto.split('\n').collect();
        let st = stubs(&lines);
        let mut fun = Funcion { nodes: Vec::new(), succ: Vec::new(), lineas: Vec::new() };
        let mut labels: HashMap<u32, usize> = HashMap::new();
        let mut pending: Vec<u32> = Vec::new();
        for (k, line) in lines.iter().enumerate() {
            if let Some(l) = etiqueta(line) {
                pending.push(l);
                continue;
            }
            if let Some((mn, ops)) = comentario(line) {
                let (d, u) = self.tablas.defuse(mn, ops);
                let cur = fun.nodes.len();
                let at = fun.lineas.len() as u32;
                fun.nodes.push(Node {
                    mn,
                    ops: ops.trim(),
                    uso: u,
                    defn: d,
                    exit: false,
                    tail: false,
                    call: None,
                    indirecta: false,
                    gancho: false,
                    succ: (0, 0),
                    lineas: (at, at),
                });
                for l in pending.drain(..) {
                    labels.insert(l, cur);
                }
                continue;
            }
            if let Some(n) = fun.nodes.last_mut() {
                let t = line.trim();
                if !t.is_empty() {
                    fun.lineas.push((k as u32, t));
                    n.lineas.1 += 1;
                }
            }
        }
        let end = fun.nodes.len();
        for l in pending {
            labels.insert(l, end);
        }
        let mut targets = Vec::new();
        for i in 0..end {
            let (a, b) = fun.nodes[i].lineas;
            let chunk = &fun.lineas[a as usize..b as usize];
            let node = &mut fun.nodes[i];
            let mut falls = true;
            targets.clear();
            if chunk.iter().any(|(_, t)| t.contains("switch (")) {
                for (_, t) in chunk {
                    targets.extend(gotos(t).map(|g| destino(&st, g)));
                }
                falls = false;
            } else {
                let mut skip_to = 0;
                for (k, &(_, line)) in chunk.iter().enumerate() {
                    if k < skip_to {
                        continue;
                    }
                    if line.contains("ppc_longjmp(") {
                        node.uso = ALL;
                        node.exit = true;
                        falls = false;
                        break;
                    }
                    if line.contains("ppc_setjmp(") {
                        node.uso = ALL;
                    }
                    // HOOK_CALL: ^(?:if \()?!?(\w+)\(
                    let h = line.strip_prefix("if (").unwrap_or(line);
                    let h = h.strip_prefix('!').unwrap_or(h);
                    let n = h.find(|c| !es_palabra(c)).unwrap_or(h.len());
                    if n > 0 && h[n..].starts_with('(') && self.hooks.contains(&h[..n]) {
                        node.uso |= regs(&h[n + 1..]);
                        if line.starts_with("if") {
                            skip_to = hook_block(chunk, k, node, &mut targets, &st);
                        }
                        continue;
                    }
                    if line.contains("REX_CALL_INDIRECT") || line.contains("REX_PROMOTED") || line.contains("ppc_trap") {
                        node.uso = ALL;
                    }
                    if !line.contains("ppc_trap") && (line.contains("REX_CALL_INDIRECT") || line.contains("REX_PROMOTED")) {
                        node.indirecta = true;
                    }
                    for name in otras(line) {
                        if es_sub(name.strip_prefix("__imp__").unwrap_or(name)).is_some() {
                            continue;
                        }
                        if es_save_helper(name) {
                            node.uso |= r(0) | r(11) | r(12);
                        } else {
                            node.uso = ALL;
                            node.gancho = true;
                        }
                    }
                    if let Some((addr, known, fin)) = call(line) {
                        node.call = Some((addr, known));
                        let next = chunk.get(k + 1).map_or("", |x| x.1);
                        let rest = format!("{} {}", line[fin..].trim_start_matches(';'), next);
                        if rest.trim_start().starts_with("return;") || (line.starts_with("if") && line.contains("return;")) {
                            node.tail = true;
                            node.exit = true;
                            if !line.starts_with("if") {
                                falls = false;
                                break;
                            }
                        }
                        continue;
                    }
                    let g = gotos(line).next().map(|g| destino(&st, g));
                    if line.starts_with("if") || line.starts_with("--") {
                        if let Some(g) = g {
                            targets.push(g);
                        } else if line.contains("return;") {
                            node.exit = true;
                        }
                        continue;
                    }
                    if let Some(g) = g {
                        targets.push(g);
                        falls = false;
                        break;
                    }
                    if es_return(line) {
                        node.exit = true;
                        falls = false;
                        break;
                    }
                }
            }
            let mut raw: Vec<usize> = targets.iter().map(|t| labels.get(t).copied().unwrap_or(end)).collect();
            if falls {
                raw.push(i + 1);
            }
            if raw.iter().any(|&s| s >= end) {
                node.exit = true;
            }
            raw.sort_unstable();
            raw.dedup();
            let at = fun.succ.len() as u32;
            fun.succ.extend(raw.into_iter().filter(|&s| s < end).map(|s| s as u32));
            fun.nodes[i].succ = (at, fun.succ.len() as u32);
        }
        self.fix_named_calls(&mut fun);
        fun
    }

    /// dcd.fix_named_calls
    fn fix_named_calls(&self, fun: &mut Funcion) {
        if self.named.is_empty() {
            return;
        }
        for i in 0..fun.nodes.len() {
            if !fun.nodes[i].mn.starts_with('b') || fun.nodes[i].call.is_some() {
                continue;
            }
            let mut calls = 0;
            let mut una = (false, 0u32, "");
            let mut fuera = false;
            for &(_, t) in fun.sentencias(i) {
                for p in llamadas(t) {
                    let Some((imp, name)) = named_call(t, p) else { continue };
                    match self.named.get(name) {
                        Some(&a) => {
                            calls += 1;
                            una = (imp, a, name);
                        }
                        None => fuera |= !name.starts_with("sub_"),
                    }
                }
            }
            if calls != 1 || fuera {
                continue;
            }
            if ["REX_CALL_INDIRECT", "REX_PROMOTED", "ppc_trap"].iter().any(|s| fun.contiene(i, s)) {
                continue;
            }
            let (imp, a, name) = una;
            fun.nodes[i].uso = 0;
            fun.nodes[i].call = Some((a, imp || !self.hooked.contains(name)));
        }
    }
}
