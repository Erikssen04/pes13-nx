//! r1_preserve.py
use crate::json::J;
use crate::{Args, Reloj};
use rayon::prelude::*;
use retoques::arbol::{self, Nombres};
use retoques::funcion::{Contexto, Funcion, ALL};
use retoques::pyset::PySet;
use retoques::Res;
use std::collections::{HashMap, HashSet};
use std::fs;

const NORETURN: [&str; 17] = [
    "82BB59B0", "822B27A0", "822B8648", "82BAEAB8", "82BB1130", "82BB4AE0", "82BB4D00", "82BB9B78", "82BCDC10",
    "rex_longjmp", "rex_exit", "rex_j_std___Throw", "rex_std___Throw", "rex_abort", "rex_amsg_exit", "rex_exit_1",
    "rex_ExitThread",
];

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Delta {
    NoSeSabe,
    NoVuelve,
    N(i64),
}

/// Lo que una instrucción hace con d (r1 menos r1 a la entrada).
#[derive(Clone, Copy)]
enum Op {
    Nada,
    Stwu(Option<i64>),
    Stwux,
    AddiPropio(i64),
    AddiDe(Option<u8>, i64),
    Carga(bool),
    MrDe(Option<u8>),
    Desconocido,
}

struct Nodo<'a> {
    mn: &'a str,
    ops: &'a str,
    pisa_cadena: bool,
    op: Op,
    nuevo: Option<(u8, i64)>,
    defn: u64,
    llama: bool,
    call: Option<(u32, bool)>,
    exit: bool,
    succ: (u32, u32),
}

struct Fun<'a> {
    nodos: Vec<Nodo<'a>>,
    succ: Vec<u32>,
    setjmp: bool,
}

/// `^(-?\d+)\((r\d+)\)$`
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

fn compilar<'a>(f: &Funcion<'a>, setjmp: bool) -> Fun<'a> {
    let mut fun = Fun { nodos: Vec::with_capacity(f.nodes.len()), succ: Vec::new(), setjmp };
    for (i, node) in f.nodes.iter().enumerate() {
        let (mn, ops) = (node.mn, node.ops);
        let b = mn.trim_end_matches('.');
        let o: Vec<&str> = if ops.is_empty() { vec![] } else { ops.split(',').map(str::trim).collect() };
        let o0 = o.first().copied().unwrap_or("");
        let u = matches!(b, "stwu" | "stdu");
        let pisa_cadena = b.starts_with("st")
            && o.len() > 1
            && !u
            && dform(o[1]).is_some_and(|(off, r)| r == "r1" && off == 0);
        let tres = matches!(b, "addi" | "la") && o.len() == 3;
        let mr = b == "mr" && o.len() == 2;
        let op = if u && o0 == "r1" {
            Op::Stwu(o.get(1).and_then(|x| dform(x)).filter(|(_, r)| *r == "r1").map(|(off, _)| off))
        } else if matches!(b, "stwux" | "stdux") && o0 == "r1" {
            Op::Stwux
        } else if tres && o0 == "r1" {
            if o[1] == "r1" {
                Op::AddiPropio(imm(o[2]))
            } else {
                Op::AddiDe(reg(o[1]), imm(o[2]))
            }
        } else if matches!(b, "lwz" | "ld") && o0 == "r1" {
            Op::Carga(o.get(1).and_then(|x| dform(x)).is_some_and(|(off, r)| r == "r1" && off == 0))
        } else if mr && o0 == "r1" {
            Op::MrDe(reg(o[1]))
        } else if node.defn & 2 != 0 {
            Op::Desconocido
        } else {
            Op::Nada
        };
        let nuevo = if tres && o0 != "r1" && o[1] == "r1" {
            reg(o0).map(|r| (r, imm(o[2])))
        } else if mr && o0 != "r1" && o[1] == "r1" {
            reg(o0).map(|r| (r, 0))
        } else {
            None
        };
        let llama = node.call.is_some()
            || f.sentencias(i).iter().any(|(_, t)| t.contains("REX_CALL_INDIRECT") || t.contains("REX_PROMOTED"))
            || node.uso == ALL && b.starts_with('b');
        let at = fun.succ.len() as u32;
        fun.succ.extend_from_slice(f.succ(i));
        fun.nodos.push(Nodo {
            mn,
            ops,
            pisa_cadena,
            op,
            nuevo,
            defn: node.defn,
            llama,
            call: node.call,
            exit: node.exit,
            succ: (at, fun.succ.len() as u32),
        });
    }
    fun
}

#[derive(Clone, PartialEq)]
struct Estado {
    d: Option<i64>,
    cadena: Option<i64>,
    /// registros (menos r1, que es `d`) con r1-a-la-entrada + c, ordenados
    regs: Vec<(u8, i64)>,
}

/// (delta, motivo)
fn flujo(f: &Fun, delta_de: &dyn Fn(u32) -> Delta, indirectas_ok: bool) -> (Delta, String) {
    let n = f.nodos.len();
    if n == 0 {
        return (Delta::N(0), String::new());
    }
    let mut salida: Option<i64> = None;
    let mut estado: Vec<Option<Estado>> = vec![None; n];
    estado[0] = Some(Estado { d: Some(0), cadena: None, regs: Vec::new() });
    let mut work = vec![0usize];
    while let Some(i) = work.pop() {
        let mut st = estado[i].clone().unwrap();
        let node = &f.nodos[i];
        if node.pisa_cadena {
            st.cadena = None;
        }
        let d_antes = st.d;
        let buscar = |regs: &[(u8, i64)], r: Option<u8>| match r {
            Some(1) => d_antes,
            Some(r) => regs.iter().find(|x| x.0 == r).map(|x| x.1),
            None => None,
        };
        match node.op {
            Op::Nada => {}
            Op::Stwu(k) => match (k, st.d) {
                (Some(k), Some(d)) => {
                    st.cadena = Some(d);
                    st.d = Some(d + k);
                }
                _ => {
                    st.cadena = None;
                    st.d = None;
                }
            },
            Op::Stwux => {
                st.cadena = st.d;
                st.d = None;
            }
            Op::AddiPropio(k) => st.d = st.d.map(|d| d + k),
            Op::AddiDe(r, k) => st.d = buscar(&st.regs, r).map(|v| v + k),
            Op::Carga(de_cadena) => {
                st.d = if de_cadena { st.cadena } else { None };
                st.cadena = None;
            }
            Op::MrDe(r) => st.d = buscar(&st.regs, r),
            Op::Desconocido => st.d = None,
        }
        st.regs.retain(|&(r, _)| node.defn & (1u64 << r) == 0);
        if let (Some((r, k)), Some(d)) = (node.nuevo, st.d) {
            match st.regs.binary_search_by_key(&r, |x| x.0) {
                Ok(p) => st.regs[p].1 = d + k,
                Err(p) => st.regs.insert(p, (r, d + k)),
            }
        }
        let mut sin_salida = false;
        if node.llama {
            let delta = match node.call {
                Some((t, true)) => delta_de(t),
                _ if indirectas_ok => Delta::N(0),
                _ => Delta::NoSeSabe,
            };
            match delta {
                Delta::NoVuelve => sin_salida = true,
                Delta::N(k) => st.d = st.d.map(|d| d + k),
                Delta::NoSeSabe => st.d = None,
            }
            st.regs.retain(|&(r, _)| !(r == 0 || (3..=12).contains(&r)));
        }
        if sin_salida {
            continue;
        }
        if node.exit {
            let Some(d) = st.d else {
                return (Delta::NoSeSabe, format!("d unknown at #{i} ({} {})", node.mn, node.ops));
            };
            match salida {
                None => salida = Some(d),
                Some(p) if p != d => {
                    let (a, b) = (p.min(d), p.max(d));
                    return (Delta::NoSeSabe, format!("exits disagree [{a}, {b}] at #{i} ({} {})", node.mn, node.ops));
                }
                _ => {}
            }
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
                    let nc = if old.cadena == st.cadena { old.cadena } else { None };
                    let antes = old.regs.len();
                    old.regs.retain(|x| st.regs.contains(x));
                    if nd != old.d || nc != old.cadena || antes != old.regs.len() {
                        old.d = nd;
                        old.cadena = nc;
                        work.push(s);
                    }
                }
            }
        }
    }
    match salida {
        Some(d) => (Delta::N(d), String::new()),
        None => (Delta::NoVuelve, String::new()),
    }
}

pub fn correr(a: &Args) -> Res<()> {
    let out_dir = a.out.as_ref().ok_or("falta --out")?;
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
    let parsed: Vec<Fun> = cuerpos
        .par_iter()
        .map(|c| {
            let setjmp = c.texto.contains("ppc_setjmp") || c.texto.contains("longjmp");
            compilar(&cx.parse(c.texto), setjmp)
        })
        .collect();
    reloj.paso("analizar");
    let addrs: Vec<u32> = cuerpos.iter().map(|c| c.addr).collect();
    let idx: HashMap<u32, usize> = addrs.iter().enumerate().map(|(i, &a)| (a, i)).collect();
    let mut noret: HashSet<u32> = NORETURN
        .iter()
        .filter(|x| x.len() == 8 && x.bytes().all(|b| b.is_ascii_digit() || (b'A'..=b'F').contains(&b)))
        .map(|x| u32::from_str_radix(x, 16).unwrap())
        .collect();
    noret.extend(named.iter().filter(|(n, _)| NORETURN.contains(&n.as_str())).map(|x| x.1));
    let mut delta: Vec<Delta> =
        addrs.iter().map(|a| if noret.contains(a) { Delta::NoVuelve } else { Delta::N(0) }).collect();
    let mut callers: HashMap<u32, PySet> = HashMap::new();
    for (i, f) in parsed.iter().enumerate() {
        for n in &f.nodos {
            if let Some((t, _)) = n.call {
                callers.entry(t).or_default().add(addrs[i]);
            }
        }
    }
    // --near-exact: las funciones cuyo propio cuerpo falla con todo lo llamado conservando r1
    let intrinsic: HashSet<u32> = if a.near_exact {
        parsed
            .par_iter()
            .enumerate()
            .filter(|(i, f)| {
                !noret.contains(&addrs[*i]) && {
                    let de = |x: u32| if noret.contains(&x) { Delta::NoVuelve } else { Delta::N(0) };
                    let (dl, _) = flujo(f, &de, a.indirect_preserve);
                    f.setjmp || !matches!(dl, Delta::N(0))
                }
            })
            .map(|(i, _)| addrs[i])
            .collect()
    } else {
        HashSet::new()
    };
    // Punto fijo en fila, en el mismo orden que el set de Python (pyset.rs).
    let mut work = PySet::from_dict_keys(&addrs);
    let mut flips: Vec<u32> = vec![0; addrs.len()];
    let mut reason: Vec<Option<String>> = vec![None; addrs.len()];
    // orden de inserción del diccionario `reason` (solo para el resumen que se imprime)
    let mut orden: Vec<u64> = vec![0; addrs.len()];
    let mut rounds: u64 = 0;
    while !work.is_empty() {
        rounds += 1;
        let addr = work.pop().unwrap();
        if noret.contains(&addr) {
            continue;
        }
        let i = idx[&addr];
        let f = &parsed[i];
        let de = |x: u32| {
            let v = idx.get(&x).map(|&j| delta[j]);
            if a.near_exact && !(intrinsic.contains(&x) || noret.contains(&x) || v.is_none()) {
                Delta::N(0)
            } else {
                v.unwrap_or(Delta::NoSeSabe)
            }
        };
        let (mut dl, mut why) = flujo(f, &de, a.indirect_preserve);
        if f.setjmp {
            (dl, why) = (Delta::NoSeSabe, "setjmp / longjmp".into());
        }
        if flips[i] > 6 {
            (dl, why) = (Delta::NoSeSabe, "unstable".into());
        }
        if dl != delta[i] {
            flips[i] += 1;
            delta[i] = dl;
            if why.is_empty() {
                reason[i] = None;
            } else {
                if reason[i].is_none() {
                    orden[i] = rounds;
                }
                reason[i] = Some(why);
            }
            if let Some(c) = callers.get(&addr) {
                work.update(c);
            }
        }
    }
    reloj.paso("punto fijo");
    let mut por_dir: Vec<usize> = (0..addrs.len()).collect();
    por_dir.sort_by_key(|&i| addrs[i]);
    let mut preserving: Vec<String> = (0..addrs.len())
        .filter(|&i| matches!(delta[i], Delta::N(0) | Delta::NoVuelve))
        .map(|i| nombres.de(addrs[i]))
        .collect();
    preserving.sort();
    let np = preserving.len();
    let out = J::O(vec![
        ("preserving".into(), J::L(preserving.into_iter().map(J::S).collect())),
        (
            "delta".into(),
            J::O(por_dir
                .iter()
                .filter(|&&i| delta[i] != Delta::N(0))
                .map(|&i| {
                    let v = match delta[i] {
                        Delta::N(k) => J::I(k),
                        Delta::NoVuelve => J::S("noreturn".into()),
                        Delta::NoSeSabe => J::Null,
                    };
                    (nombres.de(addrs[i]), v)
                })
                .collect()),
        ),
        (
            "not".into(),
            J::O(por_dir
                .iter()
                .filter(|&&i| delta[i] == Delta::NoSeSabe)
                .filter_map(|&i| reason[i].as_ref().map(|r| (nombres.de(addrs[i]), J::S(r.clone()))))
                .collect()),
        ),
    ]);
    let mut texto = String::new();
    out.escribir(&mut texto, true);
    arbol::escribir(&out_dir.join("r1_preserve.json"), &texto)?;
    // resumen: Counter(motivo hasta ' at ') en el orden de los diccionarios de Python
    let mut con_motivo: Vec<usize> = (0..addrs.len()).filter(|&i| delta[i] == Delta::NoSeSabe && reason[i].is_some()).collect();
    con_motivo.sort_by_key(|&i| orden[i]);
    let mut motivos: Vec<String> =
        con_motivo.iter().map(|&i| reason[i].as_ref().unwrap().split(" at ").next().unwrap().to_string()).collect();
    motivos.extend(delta.iter().filter_map(|d| match d {
        Delta::N(k) if *k != 0 => Some(format!("delta {k}")),
        _ => None,
    }));
    let mut kinds: Vec<(String, usize)> = Vec::new();
    for m in &motivos {
        match kinds.iter_mut().find(|k| &k.0 == m) {
            Some(k) => k.1 += 1,
            None => kinds.push((m.clone(), 1)),
        }
    }
    let kinds: Vec<String> = kinds.iter().map(|(k, v)| format!("'{k}': {v}")).collect();
    let cerca = if a.near_exact {
        format!("; near-exact: {} unproven in their own body", intrinsic.len())
    } else {
        String::new()
    };
    println!(
        "r1_preserve: {} functions, {} preserve r1 ({} rounds); not: {} {{{}}}{}",
        parsed.len(),
        np,
        rounds,
        motivos.len(),
        kinds.join(", "),
        cerca
    );
    reloj.paso("escribir");
    Ok(())
}
