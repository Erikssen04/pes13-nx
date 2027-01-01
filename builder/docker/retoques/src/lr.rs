//! lr_preserve.py
use crate::json::J;
use crate::{Args, Reloj};
use rayon::prelude::*;
use regex::Regex;
use retoques::arbol::{self, Nombres};
use retoques::funcion::{Contexto, Funcion, ALL};
use retoques::pyset::PySet;
use retoques::{tomadas, Res};
use std::collections::{BTreeSet, HashMap, HashSet};
use std::fs;

const NORETURN: [u32; 9] =
    [0x82BB59B0, 0x822B27A0, 0x822B8648, 0x82BAEAB8, 0x82BB1130, 0x82BB4AE0, 0x82BB4D00, 0x82BB9B78, 0x82BCDC10];

/// Registro "rN" (bit N) o "ctx.rN" (bit 64 + N).
type Reg = u128;

#[derive(Clone, Copy)]
enum Sent {
    LrRead(Reg),
    Guarda(Reg),
    Escribe(Reg, u32),
    Recarga(Reg),
    CopiaLr(Reg),
    PoneLr(Reg),
    /// toca ctx.lr de otra forma y/o asigna un registro
    Otra { lr: bool, asigna: Reg },
}

#[derive(Clone, Copy)]
enum R1 {
    Nada,
    Stwu(Option<i64>),
    Addi(i64),
    DeFp(u8, i64),
    Mr(u8),
    Desconocido,
}

struct Nodo {
    sent: (u32, u32),
    pisa_hueco: Option<(i64, i64)>,
    salva: bool,
    r1: R1,
    nuevo: Option<(u8, i64)>,
    defn: u64,
    llama: bool,
    indirecta: bool,
    call: Option<(u32, bool)>,
    exit: bool,
    succ: (u32, u32),
}

struct Fun {
    nodos: Vec<Nodo>,
    sent: Vec<Sent>,
    succ: Vec<u32>,
    descuadrada: bool,
}

struct Res_ {
    exit_ok: bool,
    probados: Vec<u32>,
    no_probados: Vec<u32>,
    tope: bool,
}

/// `((?:ctx\.)?r\d+)` al principio: (bit, resto)
fn reg_ini(s: &str) -> Option<(Reg, &str)> {
    let (ctx, t) = match s.strip_prefix("ctx.") {
        Some(t) => (64, t),
        None => (0, s),
    };
    let t = t.strip_prefix('r')?;
    let k = t.find(|c: char| !c.is_ascii_digit()).unwrap_or(t.len());
    let n: u32 = t[..k].parse().ok()?;
    (n < 64 && (k == 1 || !t.starts_with('0'))).then(|| (1u128 << (n + ctx), &t[k..]))
}

fn sentencia(t: &str, linea: u32, asigna: &Regex) -> Option<Sent> {
    if let Some(s) = t.strip_prefix("REX_LR_READ(") {
        if let Some((r, rest)) = reg_ini(s) {
            if rest.starts_with(");") {
                return Some(Sent::LrRead(r));
            }
        }
    }
    if let Some(s) = t.strip_prefix("REX_DEAD_LR_SAVE(REX_STORE_D_U32(ctx.r1.u32, -8, ") {
        if let Some((r, rest)) = reg_ini(s) {
            if rest.starts_with(".u32));") {
                return Some(Sent::Guarda(r));
            }
        }
    }
    if let Some(s) = t.strip_prefix("REX_LR_WRITE(") {
        if let Some((r, rest)) = reg_ini(s) {
            if rest.starts_with(");") {
                return Some(Sent::Escribe(r, linea));
            }
        }
    }
    if let Some((r, rest)) = reg_ini(t) {
        if rest.starts_with(".u64 = REX_LOAD_D_U32(ctx.r1.u32, -8);") {
            return Some(Sent::Recarga(r));
        }
        if rest.starts_with(".u64 = ctx.lr;") {
            return Some(Sent::CopiaLr(r));
        }
    }
    if let Some(s) = t.strip_prefix("ctx.lr = ") {
        let r = reg_ini(s).filter(|x| x.1.starts_with(".u64;")).map_or(0, |x| x.0);
        return Some(Sent::PoneLr(r));
    }
    let lr = t.contains("ctx.lr");
    // ASSIGN: solo importan los enteros (los f no están nunca en `regs`)
    let mut reg = 0;
    if t.contains('=') {
        if let Some(c) = asigna.captures(t) {
            reg = reg_ini(c.get(1).unwrap().as_str()).map_or(0, |x| x.0);
        }
    }
    (lr || reg != 0).then_some(Sent::Otra { lr, asigna: reg })
}

fn dform(s: &str) -> Option<(i64, &str)> {
    let (num, reg) = s.strip_suffix(')')?.split_once('(')?;
    let d = num.strip_prefix('-').unwrap_or(num);
    let digitos = |x: &str| !x.is_empty() && x.bytes().all(|b| b.is_ascii_digit());
    (digitos(d) && reg.strip_prefix('r').is_some_and(digitos)).then(|| Some((num.parse().ok()?, reg))).flatten()
}

fn reg(s: &str) -> Option<u8> {
    let n: u8 = s.strip_prefix('r')?.parse().ok()?;
    (n < 32 && s.len() == if n < 10 { 2 } else { 3 }).then_some(n)
}

fn imm(s: &str) -> i64 {
    s.parse().unwrap_or_else(|_| panic!("inmediato no numérico: {s}"))
}

fn compilar(f: &Funcion, asigna: &Regex) -> Fun {
    let mut fun = Fun { nodos: Vec::with_capacity(f.nodes.len()), sent: Vec::new(), succ: Vec::new(), descuadrada: false };
    for (i, node) in f.nodes.iter().enumerate() {
        let (mn, ops) = (node.mn, node.ops);
        let b = mn.trim_end_matches('.');
        let o: Vec<&str> = if ops.is_empty() { vec![] } else { ops.split(',').map(str::trim).collect() };
        let o0 = o.first().copied().unwrap_or("");
        let at = fun.sent.len() as u32;
        fun.sent.extend(f.sentencias(i).iter().filter_map(|&(k, t)| sentencia(t, k, asigna)));
        let u = matches!(b, "stwu" | "stdu");
        let pisa_hueco = (b.starts_with("st") && o.len() > 1 && !u)
            .then(|| dform(o[1]))
            .flatten()
            .filter(|(_, r)| *r == "r1")
            .map(|(off, _)| (off, if b.starts_with("std") || b.starts_with("stfd") { 8 } else { 4 }));
        let salva = f.contiene(i, "REX_DEAD_LR_SAVE");
        let r1 = if u && o0 == "r1" {
            R1::Stwu(o.get(1).and_then(|x| dform(x)).filter(|(_, r)| *r == "r1").map(|(off, _)| off))
        } else if b == "addi" && o.len() == 3 && o0 == "r1" && o[1] == "r1" {
            R1::Addi(imm(o[2]))
        } else {
            let defecto = if node.defn & 2 != 0 { R1::Desconocido } else { R1::Nada };
            // `o[1] in fps` se decide al vuelo: DeFp / Mr caen al caso por defecto si no está
            if b == "addi" && o.len() == 3 && o0 == "r1" {
                reg(o[1]).map_or(defecto, |r| R1::DeFp(r, imm(o[2])))
            } else if b == "mr" && o.len() == 2 && o0 == "r1" {
                reg(o[1]).map_or(defecto, R1::Mr)
            } else {
                defecto
            }
        };
        let nuevo = if b == "addi" && o.len() == 3 && o0 != "r1" && o[1] == "r1" {
            reg(o0).map(|r| (r, imm(o[2])))
        } else if b == "mr" && o.len() == 2 && o0 != "r1" && o[1] == "r1" {
            reg(o0).map(|r| (r, 0))
        } else {
            None
        };
        let indirecta = f.contiene(i, "REX_CALL_INDIRECT") || f.contiene(i, "REX_PROMOTED");
        let llama = node.call.is_some() || indirecta || node.uso == ALL && b.starts_with('b');
        let sa = fun.succ.len() as u32;
        fun.succ.extend_from_slice(f.succ(i));
        fun.nodos.push(Nodo {
            sent: (at, fun.sent.len() as u32),
            pisa_hueco,
            salva,
            r1,
            nuevo,
            defn: node.defn,
            llama,
            indirecta,
            call: node.call,
            exit: node.exit,
            succ: (sa, fun.succ.len() as u32),
        });
    }
    fun
}

#[derive(Clone)]
struct Estado {
    d: Option<i64>,
    lr: bool,
    hueco: bool,
    regs: Reg,
    fps: Vec<(u8, i64)>,
}

fn flujo(f: &Fun, pres: &dyn Fn(u32) -> bool, assume: bool) -> Res_ {
    let n = f.nodos.len();
    let fallo = |exit_ok, tope| Res_ { exit_ok, probados: vec![], no_probados: vec![], tope };
    if n == 0 || f.descuadrada {
        return fallo(n == 0, false);
    }
    let mut estado: Vec<Option<Estado>> = vec![None; n];
    estado[0] = Some(Estado { d: Some(0), lr: true, hueco: false, regs: 0, fps: vec![] });
    let mut work = vec![0usize];
    let mut probados = BTreeSet::new();
    let mut no_probados = BTreeSet::new();
    let mut exit_ok = true;
    let mut seen = 0u32;
    while let Some(i) = work.pop() {
        seen += 1;
        if seen > 400000 {
            return fallo(false, true);
        }
        let mut st = estado[i].clone().unwrap();
        let node = &f.nodos[i];
        for s in &f.sent[node.sent.0 as usize..node.sent.1 as usize] {
            let poner = |regs: &mut Reg, r: Reg, si: bool| {
                if si {
                    *regs |= r
                } else {
                    *regs &= !r
                }
            };
            match *s {
                Sent::LrRead(r) | Sent::CopiaLr(r) => poner(&mut st.regs, r, st.lr),
                Sent::Guarda(r) => st.hueco = st.regs & r != 0 && st.d == Some(0),
                Sent::Escribe(r, linea) => {
                    if st.regs & r != 0 && st.lr {
                        probados.insert(linea);
                    } else {
                        no_probados.insert(linea);
                    }
                    st.lr = st.regs & r != 0;
                }
                Sent::Recarga(r) => poner(&mut st.regs, r, st.hueco && st.d == Some(0)),
                Sent::PoneLr(r) => st.lr = st.regs & r != 0,
                Sent::Otra { lr, asigna } => {
                    if lr {
                        st.lr = false;
                    }
                    st.regs &= !asigna;
                }
            }
        }
        if let (Some((off, size)), Some(d)) = (node.pisa_hueco, st.d) {
            let e = d + off;
            if e < -4 && e + size > -8 && !node.salva {
                st.hueco = false;
            }
        }
        let defecto = |d: Option<i64>| if node.defn & 2 != 0 { None } else { d };
        let fp = |fps: &[(u8, i64)], r: u8| fps.iter().find(|x| x.0 == r).map(|x| x.1);
        st.d = match node.r1 {
            R1::Nada => st.d,
            R1::Stwu(k) => k.zip(st.d).map(|(k, d)| d + k),
            R1::Addi(k) => st.d.map(|d| d + k),
            R1::DeFp(r, k) => match fp(&st.fps, r) {
                Some(v) => Some(v + k),
                None => defecto(st.d),
            },
            R1::Mr(r) => match fp(&st.fps, r) {
                Some(v) => Some(v),
                None => defecto(st.d),
            },
            R1::Desconocido => None,
        };
        st.fps.retain(|&(r, _)| node.defn & (1u64 << r) == 0);
        if let (Some((r, k)), Some(d)) = (node.nuevo, st.d) {
            match st.fps.binary_search_by_key(&r, |x| x.0) {
                Ok(p) => st.fps[p].1 = d + k,
                Err(p) => st.fps.insert(p, (r, d + k)),
            }
        }
        if node.llama {
            match node.call {
                Some((t, true)) => {
                    if NORETURN.contains(&t) {
                        continue;
                    }
                    if !pres(t) {
                        st.lr = false;
                    }
                }
                _ => {
                    if !assume {
                        st.lr = false;
                    }
                }
            }
            if !assume && node.indirecta {
                st.lr = false;
            }
        }
        if node.exit && !st.lr {
            exit_ok = false;
        }
        for &s in &f.succ[node.succ.0 as usize..node.succ.1 as usize] {
            let s = s as usize;
            match &mut estado[s] {
                None => {
                    estado[s] = Some(st.clone());
                    work.push(s);
                }
                Some(old) => {
                    let nd = if old.d == st.d { old.d } else { None };
                    let nl = old.lr && st.lr;
                    let nh = old.hueco && st.hueco;
                    let nr = old.regs & st.regs;
                    let antes = old.fps.len();
                    old.fps.retain(|x| st.fps.contains(x));
                    if nd != old.d || nl != old.lr || nh != old.hueco || nr != old.regs || antes != old.fps.len() {
                        (old.d, old.lr, old.hueco, old.regs) = (nd, nl, nh, nr);
                        work.push(s);
                    }
                }
            }
        }
    }
    Res_ {
        exit_ok,
        probados: probados.difference(&no_probados).copied().collect(),
        no_probados: no_probados.into_iter().collect(),
        tope: false,
    }
}

const MARK: &str = "// cpu_aggressive: link-register write-backs proven to store the value ctx.lr holds (lr_preserve.py)";
const MACROS: &str = include_str!("lr_macros.h");
const ANCLA: &str = "// rexglue ports: registers as locals for the length of a call-free loop (tools/loop_locals.py)";

fn restaurar(a: &Args) -> Res<()> {
    let re = Regex::new(r"^\w+_recomp\.\d+\.cpp$").unwrap();
    let ns: Vec<String> = arbol::nombres(&a.gen)?.into_iter().filter(|n| re.is_match(n)).collect();
    let n = ns
        .par_iter()
        .map(|f| {
            let p = a.gen.join(f);
            let t = arbol::leer(&p)?;
            if !t.contains("REX_LR_WRITE_SAME(") {
                return Ok(0);
            }
            arbol::escribir(&p, &t.replace("REX_LR_WRITE_SAME(", "REX_LR_WRITE("))?;
            Ok(1)
        })
        .collect::<Res<Vec<usize>>>()?;
    println!("lr_preserve: restored {} files", n.iter().sum::<usize>());
    Ok(())
}

pub fn correr(a: &Args) -> Res<()> {
    let out_dir = a.out.as_ref().ok_or("falta --out")?;
    if a.restore {
        return restaurar(a);
    }
    let mut reloj = Reloj::new();
    fs::create_dir_all(out_dir).map_err(|e| e.to_string())?;
    let ficheros = arbol::cargar(&a.gen)?;
    reloj.paso("cargar");
    let hooks = arbol::mid_asm_hooks(&ficheros);
    let named = arbol::named_functions(&a.gen)?;
    let set: HashSet<&str> = named.iter().map(|(n, _)| n.as_str()).collect();
    let hooked = arbol::hooked_names(&a.root, &set);
    let cuerpos = arbol::all_functions(&ficheros, &named);
    let nombres = Nombres::new(&named);
    let cx = Contexto {
        tablas: Default::default(),
        hooks,
        named: named.iter().map(|(n, a)| (n.as_str(), *a)).collect(),
        hooked,
    };
    reloj.paso("funciones");
    let asigna =
        Regex::new(r"^(?:REX_DEAD_DEF\()?((?:ctx\.)?[rf]\d+)\.(?:u64|s64|u32|s32|u8|u16|s8|s16|f64)\s*=").unwrap();
    let parsed: Vec<(Fun, bool)> = cuerpos
        .par_iter()
        .map_with(asigna, |asigna, c| {
            // ^\tctx\.lr = (?:ctx\.)?r\d+\.u64;
            let plain = c.texto.contains("\tctx.lr = ")
                && c.texto.split('\n').any(|l| {
                    l.strip_prefix("\tctx.lr = ").and_then(reg_ini).is_some_and(|x| x.1.starts_with(".u64;"))
                });
            (compilar(&cx.parse(c.texto), asigna), plain)
        })
        .collect();
    reloj.paso("analizar");
    let addrs: Vec<u32> = cuerpos.iter().map(|c| c.addr).collect();
    let idx: HashMap<u32, usize> = addrs.iter().enumerate().map(|(i, &a)| (a, i)).collect();
    let plain: Vec<String> =
        parsed.iter().enumerate().filter(|(_, p)| p.1).map(|(i, _)| nombres.de(addrs[i])).collect();
    let mut callers: HashMap<u32, Vec<u32>> = HashMap::new();
    for (i, (f, _)) in parsed.iter().enumerate() {
        for n in &f.nodos {
            if let Some((t, _)) = n.call {
                callers.entry(t).or_default().push(addrs[i]);
            }
        }
    }

    // El punto fijo es monótono (pres solo encoge), así que el resultado no depende del orden: por rondas en
    // paralelo. Si alguna función llegase al tope de 400000 visitas, se repite en fila en el orden de Python.
    let punto_fijo = |assume: bool| -> Vec<bool> {
        let mut pres = vec![true; addrs.len()];
        let mut work: Vec<usize> = (0..addrs.len()).collect();
        let mut tope = false;
        while !work.is_empty() {
            let res: Vec<(usize, bool, bool)> = work
                .par_iter()
                .map(|&i| {
                    let r = flujo(&parsed[i].0, &|x| idx.get(&x).is_some_and(|&j| pres[j]), assume);
                    (i, r.exit_ok, r.tope)
                })
                .collect();
            let mut sig = BTreeSet::new();
            for &(i, ok, t) in &res {
                tope |= t;
                if !ok {
                    pres[i] = false;
                }
            }
            for &(i, ok, _) in &res {
                if !ok {
                    for c in callers.get(&addrs[i]).into_iter().flatten() {
                        let j = idx[c];
                        if pres[j] {
                            sig.insert(j);
                        }
                    }
                }
            }
            work = sig.into_iter().collect();
        }
        if tope {
            println!("lr_preserve: una función llegó al tope de visitas: punto fijo en fila, en el orden de Python");
            pres = vec![true; addrs.len()];
            let mut sets: HashMap<u32, PySet> = HashMap::new();
            for (t, v) in &callers {
                let s = sets.entry(*t).or_default();
                v.iter().for_each(|&c| s.add(c));
            }
            let mut work = PySet::from_dict_keys(&addrs);
            while let Some(addr) = work.pop() {
                let i = idx[&addr];
                if !pres[i] {
                    continue;
                }
                if !flujo(&parsed[i].0, &|x| idx.get(&x).is_some_and(|&j| pres[j]), assume).exit_ok {
                    pres[i] = false;
                    if let Some(c) = sets.get(&addr) {
                        work.update(c);
                    }
                }
            }
        }
        pres
    };

    let mut assume = a.assume_indirect;
    let mut pres = punto_fijo(assume);
    reloj.paso("punto fijo");
    if let (true, Some(image)) = (assume, &a.validate_indirect) {
        let starts: HashSet<u32> = addrs.iter().copied().collect();
        let taken = tomadas::address_taken(&a.root, &a.gen, image, &starts, &cuerpos)?;
        let mut need: BTreeSet<u32> = taken.into_keys().filter(|a| starts.contains(a)).collect();
        for (f, _) in &parsed {
            for n in &f.nodos {
                if let Some((t, false)) = n.call {
                    if starts.contains(&t) {
                        need.insert(t);
                    }
                }
            }
        }
        let bad: Vec<u32> = need.iter().copied().filter(|x| !pres[idx[x]]).collect();
        reloj.paso("direcciones usadas");
        if !bad.is_empty() {
            println!(
                "lr_preserve: {} functions reached through a pointer or a hook do not preserve ctx.lr ({}{}): the proof \
                 without the assumption (game-code idea 93)",
                bad.len(),
                bad.iter().take(6).map(|&x| nombres.de(x)).collect::<Vec<_>>().join(", "),
                if bad.len() > 6 { " ..." } else { "" }
            );
            assume = false;
            pres = punto_fijo(false);
            reloj.paso("punto fijo sin la suposición");
        } else {
            println!(
                "lr_preserve: all {} functions reached through a pointer or a hook preserve ctx.lr: the assumption holds \
                 (game-code idea 93)",
                need.len()
            );
        }
    }
    let finales: Vec<Res_> = parsed
        .par_iter()
        .map(|(f, _)| flujo(f, &|x| idx.get(&x).is_some_and(|&j| pres[j]), assume))
        .collect();
    let mut proven: Vec<(String, Vec<u32>)> = Vec::new();
    let mut unproven = Vec::new();
    let (mut np, mut nu) = (0, 0);
    for (i, r) in finales.iter().enumerate() {
        let lista = |v: &[u32]| J::L(v.iter().map(|&x| J::I(x as i64)).collect());
        if !r.probados.is_empty() {
            np += r.probados.len();
            proven.push((nombres.de(addrs[i]), r.probados.clone()));
        }
        if !r.no_probados.is_empty() {
            nu += r.no_probados.len();
            unproven.push((nombres.de(addrs[i]), lista(&r.no_probados)));
        }
    }
    let mut preserving: Vec<String> =
        (0..addrs.len()).filter(|&i| pres[i]).map(|i| nombres.de(addrs[i])).collect();
    preserving.sort();
    let npres = preserving.len();
    let nplain = plain.len();
    let out = J::O(vec![
        ("preserving".into(), J::L(preserving.into_iter().map(J::S).collect())),
        (
            "proven_sites".into(),
            J::O(proven.iter().map(|(n, v)| (n.clone(), J::L(v.iter().map(|&x| J::I(x as i64)).collect()))).collect()),
        ),
        ("unproven_sites".into(), J::O(unproven)),
        ("plain_writers".into(), J::L(plain.into_iter().map(J::S).collect())),
    ]);
    let mut texto = String::new();
    out.escribir(&mut texto, false);
    arbol::escribir(&out_dir.join("lr_preserve.json"), &texto)?;
    println!(
        "lr_preserve: {} functions, {} preserve ctx.lr; REX_LR_WRITE sites proven {}, not {}; {} functions with a plain \
         ctx.lr = register write",
        parsed.len(),
        npres,
        np,
        nu,
        nplain
    );
    if a.rewrite {
        let mut sitios: HashMap<String, HashSet<u32>> =
            proven.into_iter().map(|(n, v)| (n, v.into_iter().collect())).collect();
        if let Some(only) = &a.only_file {
            let keep = lista_json(&arbol::leer(only)?)?;
            sitios.retain(|k, _| keep.contains(k));
        }
        reescribir(a, &ficheros, &cuerpos, &nombres, &addrs, &sitios)?;
    }
    reloj.paso("escribir");
    Ok(())
}

/// Una lista JSON de cadenas sin escapes (la de --only-file).
fn lista_json(t: &str) -> Res<HashSet<String>> {
    let mal = || "--only-file: se esperaba una lista JSON de nombres".to_string();
    let s = t.trim().strip_prefix('[').and_then(|s| s.strip_suffix(']')).ok_or_else(mal)?;
    s.split(',')
        .map(str::trim)
        .filter(|x| !x.is_empty())
        .map(|x| {
            x.strip_prefix('"')
                .and_then(|x| x.strip_suffix('"'))
                .filter(|x| !x.contains(['\\', '"']))
                .map(str::to_string)
                .ok_or_else(mal)
        })
        .collect()
}

fn reescribir(
    a: &Args,
    ficheros: &[arbol::Fichero],
    cuerpos: &[arbol::Cuerpo],
    nombres: &Nombres,
    addrs: &[u32],
    sitios: &HashMap<String, HashSet<u32>>,
) -> Res<()> {
    let mut por_fichero: HashMap<usize, HashMap<String, &HashSet<u32>>> = HashMap::new();
    for (i, c) in cuerpos.iter().enumerate() {
        if let Some((n, v)) = sitios.get_key_value(&nombres.de(addrs[i])) {
            por_fichero.entry(c.fichero).or_default().insert(n.clone(), v);
        }
    }
    let linea = Regex::new(r"^\tREX_LR_WRITE\(((?:ctx\.)?r\d+)\);$").unwrap();
    let hechos = por_fichero
        .par_iter()
        .map(|(&fi, want)| {
            let f = &ficheros[fi];
            let mut text: Vec<std::borrow::Cow<str>> = f.texto.split('\n').map(Into::into).collect();
            let mut done = 0;
            for i in 0..text.len() {
                let Some(name) = text[i].strip_prefix("DEFINE_REX_FUNC(").and_then(|s| s.strip_suffix(") {")) else {
                    continue;
                };
                let name = name.strip_prefix("__imp__").filter(|r| !r.is_empty()).unwrap_or(name);
                let Some(sites) = want.get(name) else { continue };
                for &k in sites.iter() {
                    let j = i + 1 + k as usize;
                    if linea.is_match(&text[j]) {
                        text[j] = text[j].replace("REX_LR_WRITE(", "REX_LR_WRITE_SAME(").into();
                        done += 1;
                    }
                }
            }
            if done > 0 {
                arbol::escribir(&f.ruta, &text.join("\n"))?;
            }
            Ok(done)
        })
        .collect::<Res<Vec<usize>>>()?;
    let pch = arbol::nombres(&a.gen)?
        .into_iter()
        .find(|n| n.ends_with("_pch.h"))
        .ok_or("no hay *_pch.h en el árbol")?;
    let p = a.gen.join(pch);
    let t = arbol::leer(&p)?;
    if !t.contains(MARK) {
        let k = t.find(ANCLA).ok_or("el pch no tiene el ancla de loop_locals.py")?;
        arbol::escribir(&p, &format!("{}{}{}", &t[..k], MACROS, &t[k..]))?;
    }
    println!("lr_preserve: {} REX_LR_WRITE sites rewritten as REX_LR_WRITE_SAME", hechos.iter().sum::<usize>());
    Ok(())
}
