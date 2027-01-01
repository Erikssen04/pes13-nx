//! retoques: los retoques lentos de tools/post_codegen.py, en Rust y en paralelo.
mod json;
mod lr;
mod r1;
mod pila;
mod vivo;

use retoques::pyset::PySet;
use retoques::Res;
use std::io::BufRead;
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Instant;

#[derive(Default)]
pub struct Args {
    pub gen: PathBuf,
    pub out: Option<PathBuf>,
    pub root: PathBuf,
    pub indirect_preserve: bool,
    pub near_exact: bool,
    pub assume_indirect: bool,
    pub rewrite: bool,
    pub restore: bool,
    pub only_file: Option<PathBuf>,
    pub validate_indirect: Option<PathBuf>,
    pub image: Option<PathBuf>,
    pub check: bool,
    pub list: Option<PathBuf>,
    pub abi_indirect: bool,
    pub restore_only: bool,
    /// la carpeta tools (para preguntar las importaciones a Python)
    pub tools: Option<PathBuf>,
}

/// RETOQUES_TIEMPOS=1: lo que tarda cada fase, por stderr.
pub struct Reloj(Instant, bool);

impl Reloj {
    pub fn new() -> Self {
        Reloj(Instant::now(), std::env::var_os("RETOQUES_TIEMPOS").is_some())
    }
    pub fn paso(&mut self, n: &str) {
        if self.1 {
            eprintln!("  {n}: {:.2} s", self.0.elapsed().as_secs_f64());
        }
        self.0 = Instant::now();
    }
}

impl Default for Reloj {
    fn default() -> Self {
        Self::new()
    }
}

/// Las pruebas del set: `a k`, `u k1 k2 ...` (s |= {..}), `p`, `d k1 k2 ...` (s = set(dict)); imprime cada pop.
fn pyset_test() -> Res<()> {
    let mut s = PySet::default();
    for line in std::io::stdin().lock().lines() {
        let line = line.map_err(|e| e.to_string())?;
        let mut it = line.split_whitespace();
        let op = it.next().unwrap_or("");
        let v: Vec<u32> = it.map(|x| x.parse().unwrap()).collect();
        match op {
            "a" => s.add(v[0]),
            "u" => {
                let mut o = PySet::default();
                v.iter().for_each(|&k| o.add(k));
                s.update(&o);
            }
            "d" => s = PySet::from_dict_keys(&v),
            "p" => println!("{}", s.pop().map_or(-1, |k| k as i64)),
            _ => {}
        }
    }
    Ok(())
}

fn correr() -> Res<()> {
    let mut args = std::env::args().skip(1);
    let cmd = args.next().ok_or("uso: retoques r1_preserve|lr_preserve --gen <árbol> --out <carpeta> [opciones]")?;
    if cmd == "pyset_test" {
        return pyset_test();
    }
    let mut a = Args::default();
    let mut root = std::env::var_os("RETOQUES_ROOT").map(PathBuf::from);
    let paso: fn(&Args) -> Res<()> = match cmd.as_str() {
        "lr_preserve" => lr::correr,
        "r1_preserve" => r1::correr,
        "dead_ctx_defs" => vivo::dead_ctx,
        "leaf_dead_stores" => vivo::leaf,
        "stack_stores" => pila::correr,
        _ => return Err(format!("subcomando desconocido: {cmd}")),
    };
    let vivo = matches!(cmd.as_str(), "dead_ctx_defs" | "leaf_dead_stores");
    while let Some(x) = args.next() {
        let mut valor = || args.next().map(PathBuf::from).ok_or(format!("{x} pide un valor"));
        match (x.as_str(), cmd.as_str()) {
            ("--gen", _) => a.gen = valor()?,
            ("--root", _) => root = Some(valor()?),
            ("--tools", _) => a.tools = Some(valor()?),
            ("--out", "lr_preserve" | "r1_preserve") => a.out = Some(valor()?),
            ("--indirect-preserve", "r1_preserve") => a.indirect_preserve = true,
            ("--near-exact", "r1_preserve") => a.near_exact = true,
            ("--assume-indirect", "lr_preserve") => a.assume_indirect = true,
            ("--rewrite", "lr_preserve") => a.rewrite = true,
            ("--restore", "lr_preserve") => a.restore = true,
            ("--only-file", "lr_preserve") => a.only_file = Some(valor()?),
            ("--validate-indirect", "lr_preserve") => a.validate_indirect = Some(valor()?),
            ("--image", _) if vivo => a.image = Some(valor()?),
            ("--check", _) if vivo => a.check = true,
            ("--list", _) if vivo => a.list = Some(valor()?),
            ("--abi-indirect", "dead_ctx_defs") => a.abi_indirect = true,
            ("--image", "stack_stores") => a.image = Some(valor()?),
            ("--restore", "stack_stores") => a.restore = true,
            ("--check", "stack_stores") => a.check = true,
            ("--restore-only", "dead_ctx_defs") => a.restore_only = true,
            _ => return Err(format!("{cmd}: opción desconocida: {x}")),
        }
    }
    if a.gen.as_os_str().is_empty() {
        return Err("falta --gen".into());
    }
    a.root = match root {
        Some(r) => r,
        None => std::env::current_dir().map_err(|e| e.to_string())?,
    };
    if !a.restore && !a.restore_only && !a.root.join("app").join("src").is_dir() {
        return Err(format!("no hay app/src en {} (--root o RETOQUES_ROOT)", a.root.display()));
    }
    // --root absoluto, como ROOT en Python (calling_text compara rutas)
    a.root = std::path::absolute(&a.root).map_err(|e| e.to_string())?;
    paso(&a)
}

fn main() -> ExitCode {
    match correr() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("retoques: ERROR: {e}");
            ExitCode::FAILURE
        }
    }
}
