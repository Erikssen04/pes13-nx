//! stack_stores.py: los store en la pila por un puntero que no es r1 se marcan REX_SD(...).
use crate::{Args, Reloj};
use rayon::prelude::*;
use regex::Regex;
use retoques::arbol::{self, es_palabra};
use retoques::funcion::{preds_de, Contexto, Funcion};
use retoques::{tomadas, Res};
use std::collections::{HashMap, HashSet};

const VOLATILE: u64 = 1 | ((1 << 13) - (1 << 3));
const ARGS: u64 = (1 << 11) - (1 << 3);
const MARKER: &str =
    "// renut-ultimate: stores into the stack through a pointer other than r1 (tools/stack_stores.py, game-code idea 92)";

fn reg(op: &str) -> Option<u32> {
    op.trim().strip_prefix('r')?.parse().ok()
}

/// `^(-?\w*)\((r\d+)\)$` -> el número del registro base
fn base_de(op: &str) -> Option<u32> {
    let (d, r) = op.strip_suffix(')')?.split_once('(')?;
    let d = d.strip_prefix('-').unwrap_or(d);
    let n = r.strip_prefix('r')?;
    (d.chars().all(es_palabra) && !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())).then(|| n.parse().ok())?
}

#[derive(Clone, Copy)]
enum Efecto {
    Nada,
    /// addi rD,rA,x / mr rD,rS: rD vale lo que el origen
    Copia(u32, u32),
    /// store o load con actualización: (base, registro cargado)
    Actualiza(Option<u32>, Option<u32>),
}

struct Nodo {
    mata: u64,
    efecto: Efecto,
    llama: bool,
    /// (base) si es un store D-form marcable
    marca: Option<u32>,
}

struct Fun {
    nodos: Vec<Nodo>,
    preds: Vec<Vec<u32>>,
}

fn es_store(b: &str) -> bool {
    let b = b.strip_suffix('u').unwrap_or(b);
    matches!(b, "stb" | "sth" | "stw" | "std" | "stfs" | "stfd" | "sthbrx" | "stwbrx" | "stdbrx")
}

fn es_load_update(b: &str) -> bool {
    matches!(b, "lbzu" | "lhzu" | "lhau" | "lwzu" | "lwau" | "ldu" | "lfsu" | "lfdu")
}

fn compilar(f: &Funcion) -> Fun {
    let nodos = f
        .nodes
        .iter()
        .map(|node| {
            let mn = node.mn.trim_end_matches('.').trim_end_matches(['+', '-']);
            let ops: Vec<&str> = if node.ops.is_empty() { vec![] } else { node.ops.split(',').map(str::trim).collect() };
            let rd = ops.first().and_then(|x| reg(x));
            // reg_liveness.defuse: como lds, más `nand`
            let mut mata = node.defn & 0xFFFF_FFFF;
            if mn == "nand" && ops.len() == 3 {
                mata = retoques::funcion::regs(ops[0]) & 0xFFFF_FFFF;
            }
            let efecto = if mn == "addi" && ops.len() == 3 && rd.is_some() {
                reg(ops[1]).filter(|&ra| ra != 0).map_or(Efecto::Nada, |ra| Efecto::Copia(rd.unwrap(), ra))
            } else if mn == "mr" && ops.len() == 2 && rd.is_some() {
                reg(ops[1]).map_or(Efecto::Nada, |rs| Efecto::Copia(rd.unwrap(), rs))
            } else if (es_store(mn) && mn.ends_with('u')) || es_load_update(mn) {
                let m = if ops.len() == 2 { base_de(ops[1]) } else { None };
                Efecto::Actualiza(m, if es_load_update(mn) { rd } else { None })
            } else {
                Efecto::Nada
            };
            Nodo {
                mata,
                efecto,
                llama: node.call.is_some() || node.indirecta || node.gancho,
                marca: (es_store(mn) && ops.len() == 2).then(|| base_de(ops[1])).flatten(),
            }
        })
        .collect();
    Fun { nodos, preds: preds_de(f) }
}

fn bit(m: u64, r: u32) -> bool {
    r < 64 && m >> r & 1 != 0
}

fn uno(r: u32) -> u64 {
    if r < 64 {
        1 << r
    } else {
        0
    }
}

/// La máscara de registros derivados de la pila antes de cada instrucción (None: no se llega).
fn flujo(f: &Fun, sdarg: u64) -> Vec<Option<u64>> {
    let n = f.nodos.len();
    let mut state: Vec<Option<u64>> = vec![None; n];
    let mut out: Vec<Option<u64>> = vec![None; n];
    let entry = 2 | sdarg;
    let mut changed = true;
    while changed {
        changed = false;
        for i in 0..n {
            let mut sd: Option<u64> = if i == 0 { Some(entry) } else { None };
            for &p in &f.preds[i] {
                if let Some(x) = out[p as usize] {
                    sd = Some(sd.map_or(x, |v| v & x));
                }
            }
            let Some(sd) = sd else { continue };
            if state[i] != Some(sd) {
                state[i] = Some(sd);
                changed = true;
            }
            let node = &f.nodos[i];
            let mut new = sd & !node.mata;
            match node.efecto {
                Efecto::Nada => {}
                Efecto::Copia(rd, rs) => {
                    if bit(sd, rs) {
                        new |= uno(rd);
                    }
                }
                Efecto::Actualiza(base, cargado) => {
                    if let Some(b) = base {
                        if bit(sd, b) {
                            new |= uno(b);
                        }
                    }
                    if let Some(rd) = cargado {
                        new &= !uno(rd);
                    }
                }
            }
            if node.llama {
                new &= !VOLATILE;
            }
            if out[i] != Some(new) {
                out[i] = Some(new);
                changed = true;
            }
        }
    }
    state
}

/// Marca las sentencias de un cuerpo cuyo índice de instrucción está en `sd`.
fn marcar(lines: &mut [String], sd: &HashSet<usize>, sentencia: &Regex) -> usize {
    let mut n = 0;
    let mut k: usize = 0;
    let mut visto = false;
    let mut want: Option<u32> = None;
    for line in lines.iter_mut() {
        if let Some((_, ops)) = retoques::funcion::comentario(line) {
            if visto {
                k += 1;
            }
            visto = true;
            want = None;
            if sd.contains(&k) {
                let ops: Vec<&str> = ops.split(',').map(str::trim).collect();
                if ops.len() == 2 {
                    want = base_de(ops[1]);
                }
            }
            continue;
        }
        let Some(w) = want else { continue };
        if let Some(s) = sentencia.captures(line) {
            if s[3].parse() == Ok(w) {
                let g = s.get(2).unwrap();
                *line = format!("{}REX_SD({}){}", &line[..g.start()], g.as_str(), &line[g.end()..]);
                n += 1;
                want = None;
            }
        }
    }
    n
}

pub fn correr(a: &Args) -> Res<()> {
    let on = std::env::var("RENUT_STACK_STORES").map_or(true, |v| v != "0");
    let mut reloj = Reloj::new();
    let ns = arbol::nombres(&a.gen)?;
    let mut files: Vec<std::path::PathBuf> = ns
        .iter()
        .filter(|n| !n.starts_with('.') && n.ends_with(".cpp") && n[..n.len() - 4].contains("_recomp."))
        .map(|n| a.gen.join(n))
        .collect();
    let hot = a.gen.join("hot");
    if let Ok(h) = arbol::nombres(&hot) {
        files.extend(h.iter().filter(|n| !n.starts_with('.') && n.ends_with(".h")).map(|n| hot.join(n)));
    }
    files.sort();
    let pchs: Vec<&String> = ns.iter().filter(|n| !n.starts_with('.') && n.ends_with("_pch.h")).collect();
    if files.is_empty() || pchs.len() != 1 {
        return Err(format!(
            "stack_stores: no generated files or no single *_pch.h in {}",
            a.gen.display()
        ));
    }
    let quitar = Regex::new(r"\bREX_SD\(((?:ctx\.)?r\d+\.u32)\)").unwrap();
    let restored: usize = files
        .par_iter()
        .map(|p| {
            let t = arbol::leer(p)?;
            if !t.contains("REX_SD(") {
                return Ok(0);
            }
            let new = quitar.replace_all(&t, "${1}");
            if new == t {
                return Ok(0);
            }
            if !a.check {
                arbol::escribir(p, &new)?;
            }
            Ok(1)
        })
        .collect::<Res<Vec<usize>>>()?
        .iter()
        .sum();
    if a.restore || !on {
        println!(
            "stack_stores: marks taken out of {restored} files{}",
            if on { "" } else { " (game-code idea 92: OFF)" }
        );
        return Ok(());
    }
    let ficheros = arbol::cargar(&a.gen)?;
    reloj.paso("cargar");
    let hooks = arbol::mid_asm_hooks(&ficheros);
    let named = arbol::named_functions(&a.gen)?;
    let set: HashSet<&str> = named.iter().map(|(n, _)| n.as_str()).collect();
    let hooked = arbol::hooked_names(&a.root, &set);
    let cuerpos = arbol::all_functions(&ficheros, &named);
    let addrs: Vec<u32> = cuerpos.iter().map(|c| c.addr).collect();
    let idx: HashMap<u32, usize> = addrs.iter().enumerate().map(|(i, &x)| (x, i)).collect();
    let starts: HashSet<u32> = addrs.iter().copied().collect();
    let image = a.image.clone().unwrap_or_else(|| a.root.join("out").join("renut_image.bin"));
    let taken = tomadas::address_taken(&a.root, &a.gen, &image, &starts, &cuerpos)?;
    reloj.paso("funciones y direcciones");
    let cx = Contexto {
        tablas: Default::default(),
        hooks,
        named: named.iter().map(|(n, x)| (n.as_str(), *x)).collect(),
        hooked,
    };
    let analizadas: Vec<(Fun, Vec<(u32, u32, bool)>)> = cuerpos
        .par_iter()
        .map(|c| {
            let f = cx.parse(c.texto);
            let calls =
                f.nodes.iter().enumerate().filter_map(|(k, n)| n.call.map(|(t, kn)| (t, k as u32, kn))).collect();
            (compilar(&f), calls)
        })
        .collect();
    reloj.paso("analizar");
    let n = addrs.len();
    // llamado -> [(llamante, nodo, conocido)]
    let mut sites: Vec<Vec<(u32, u32, bool)>> = vec![Vec::new(); n];
    for (i, (_, calls)) in analizadas.iter().enumerate() {
        for &(t, k, kn) in calls {
            if let Some(&j) = idx.get(&t) {
                sites[j].push((i as u32, k, kn));
            }
        }
    }
    let eligible: Vec<usize> = (0..n)
        .filter(|&i| !taken.contains_key(&addrs[i]) && !sites[i].is_empty() && sites[i].iter().all(|s| s.2))
        .collect();
    let mut sdarg = vec![0u64; n];
    for &g in &eligible {
        sdarg[g] = ARGS;
    }
    let mut states: Vec<Vec<Option<u64>>> =
        (0..n).into_par_iter().map(|i| flujo(&analizadas[i].0, sdarg[i])).collect();
    loop {
        let changed: Vec<(usize, u64)> = eligible
            .par_iter()
            .filter_map(|&g| {
                let mut m = ARGS;
                for &(caller, k, _) in &sites[g] {
                    m &= states[caller as usize].get(k as usize).copied().flatten().unwrap_or(0);
                }
                (m & ARGS != sdarg[g]).then_some((g, m & ARGS))
            })
            .collect();
        if changed.is_empty() {
            break;
        }
        for &(g, m) in &changed {
            sdarg[g] = m;
        }
        let nuevos: Vec<(usize, Vec<Option<u64>>)> =
            changed.par_iter().map(|&(g, _)| (g, flujo(&analizadas[g].0, sdarg[g]))).collect();
        for (g, s) in nuevos {
            states[g] = s;
        }
    }
    reloj.paso("punto fijo");
    let n_args = sdarg.iter().filter(|&&x| x != 0).count();
    let mut by_file: HashMap<usize, Vec<(u32, HashSet<usize>)>> = HashMap::new();
    for (i, (f, _)) in analizadas.iter().enumerate() {
        let marks: HashSet<usize> = f
            .nodos
            .iter()
            .enumerate()
            .filter(|(k, node)| {
                node.marca.is_some_and(|b| b != 0 && b != 1 && states[i][*k].is_some_and(|s| bit(s, b)))
            })
            .map(|(k, _)| k)
            .collect();
        if !marks.is_empty() {
            by_file.entry(cuerpos[i].fichero).or_default().push((addrs[i], marks));
        }
    }
    let sentencia = Regex::new(
        r"\b(REX_STORE_D_(?:U8|U16|U32|U64|F32ANY|F64ANY|F32|F64|F32BE|F64BE))\(((?:ctx\.)?r(\d+)\.u32), ",
    )
    .unwrap();
    // {dirección: nombre} (el último gana)
    let inverso: HashMap<u32, &str> = named.iter().map(|(n, x)| (*x, n.as_str())).collect();
    let total: usize = by_file
        .par_iter()
        .map(|(&fi, items)| {
            // el fichero como está ahora (sin las marcas que se acaban de quitar)
            let mut lines: Vec<String> = ficheros[fi].texto.split('\n').map(str::to_string).collect();
            let mut heads: HashMap<String, usize> = HashMap::new();
            for (j, line) in lines.iter().enumerate() {
                if let Some(s) = line.strip_prefix("DEFINE_REX_FUNC(").and_then(|s| s.strip_suffix(") {")) {
                    let s = s.strip_prefix("__imp__").filter(|r| !r.is_empty()).unwrap_or(s);
                    if !s.is_empty() && s.chars().all(es_palabra) {
                        heads.insert(s.to_string(), j);
                    }
                }
            }
            let mut total = 0;
            for (addr, marks) in items {
                let sub = format!("sub_{addr:08X}");
                let j = heads.get(&sub).or_else(|| inverso.get(addr).and_then(|n| heads.get(*n)));
                let Some(&j) = j else { continue };
                let mut end = j + 1;
                while end < lines.len() && lines[end] != "}" {
                    end += 1;
                }
                total += marcar(&mut lines[j + 1..end], marks, &sentencia);
            }
            if !a.check {
                arbol::escribir(&ficheros[fi].ruta, &lines.join("\n"))?;
            }
            Ok(total)
        })
        .collect::<Res<Vec<usize>>>()?
        .iter()
        .sum();
    let pch = a.gen.join(pchs[0]);
    let text = arbol::leer(&pch)?;
    if !text.contains(MARKER) && !a.check {
        let anchor = "#define REX_MEMORY_SIZE";
        if !text.contains(anchor) {
            return Err(format!("stack_stores: no {anchor} in {}", pch.display()));
        }
        let macros = format!("{MARKER}\n#ifndef REX_SD\n#define REX_SD(base) base\n#endif\n");
        arbol::escribir(&pch, &text.replacen(anchor, &format!("{macros}{anchor}"), 1))?;
    }
    println!(
        "stack_stores{}: {total} stores into the stack through a pointer other than r1 marked ({n_args} functions with \
         an argument every caller points into its stack; game-code idea 92)",
        if a.check { " (check only)" } else { "" }
    );
    reloj.paso("escribir");
    Ok(())
}
