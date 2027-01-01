//! El árbol generado: los ficheros cargados una vez, las funciones como rebanadas de ese texto.
use crate::Res;
use rayon::prelude::*;
use regex::Regex;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

/// open(path, encoding='utf-8').read(): UTF-8 estricto y saltos de línea universales.
pub fn leer(path: &Path) -> Res<String> {
    let bytes = fs::read(path).map_err(|e| format!("no se puede leer {}: {e}", path.display()))?;
    let text = String::from_utf8(bytes).map_err(|e| format!("{} no es UTF-8: {e}", path.display()))?;
    Ok(if memchr::memchr(b'\r', text.as_bytes()).is_some() {
        text.replace("\r\n", "\n").replace('\r', "\n")
    } else {
        text
    })
}

/// open(path, encoding='utf-8', errors='ignore').read()
pub fn leer_tolerante(path: &Path) -> Option<String> {
    let bytes = fs::read(path).ok()?;
    let text = match String::from_utf8(bytes) {
        Ok(t) => t,
        Err(e) => e.as_bytes().utf8_chunks().map(|c| c.valid()).collect(),
    };
    Some(if memchr::memchr(b'\r', text.as_bytes()).is_some() {
        text.replace("\r\n", "\n").replace('\r', "\n")
    } else {
        text
    })
}

/// Escritura entera o nada: a un temporal al lado y renombrar.
pub fn escribir(path: &Path, text: &str) -> Res<()> {
    let tmp = PathBuf::from(format!("{}.retoques-tmp", path.display()));
    fs::write(&tmp, text)
        .and_then(|_| fs::rename(&tmp, path))
        .map_err(|e| format!("no se puede escribir {}: {e}", path.display()))
}

pub fn nombres(dir: &Path) -> Res<Vec<String>> {
    let mut v = Vec::new();
    for e in fs::read_dir(dir).map_err(|e| format!("no se puede abrir {}: {e}", dir.display()))? {
        let e = e.map_err(|e| e.to_string())?;
        v.push(e.file_name().to_string_lossy().into_owned());
    }
    v.sort();
    Ok(v)
}

/// glob '*_recomp.*.cpp'
fn es_recomp(n: &str) -> bool {
    !n.starts_with('.') && n.ends_with(".cpp") && n[..n.len() - 4].contains("_recomp.")
}

pub struct Fichero {
    pub ruta: PathBuf,
    pub texto: String,
}

pub fn cargar(gen: &Path) -> Res<Vec<Fichero>> {
    let ns: Vec<String> = nombres(gen)?.into_iter().filter(|n| es_recomp(n)).collect();
    if ns.is_empty() {
        return Err(format!("no hay ficheros *_recomp.*.cpp en {}", gen.display()));
    }
    ns.par_iter()
        .map(|n| {
            let ruta = gen.join(n);
            Ok(Fichero { texto: leer(&ruta)?, ruta })
        })
        .collect()
}

/// lds.load_mid_asm_hooks
pub fn mid_asm_hooks(ficheros: &[Fichero]) -> HashSet<String> {
    let re = Regex::new(r"(?m)^extern (?:void|bool) (\w+)\(").unwrap();
    ficheros
        .par_iter()
        .flat_map_iter(|f| re.captures_iter(&f.texto).map(|c| c[1].to_string()).collect::<Vec<_>>())
        .collect()
}

/// dcd.named_functions: nombre -> dirección, en orden de primera aparición (el valor, el último).
pub fn named_functions(gen: &Path) -> Res<Vec<(String, u32)>> {
    let re = Regex::new(r"\{ 0x([0-9A-Fa-f]{8}), (\w+) \},").unwrap();
    let mut out: Vec<(String, u32)> = Vec::new();
    let mut at: HashMap<String, usize> = HashMap::new();
    for n in nombres(gen)? {
        if n.starts_with('.') || !n.ends_with("_init.cpp") {
            continue;
        }
        let text = leer(&gen.join(n))?;
        for c in re.captures_iter(&text) {
            if c[2].starts_with("sub_") {
                continue;
            }
            let a = u32::from_str_radix(&c[1], 16).unwrap();
            match at.get(&c[2]) {
                Some(&i) => out[i].1 = a,
                None => {
                    at.insert(c[2].to_string(), out.len());
                    out.push((c[2].to_string(), a));
                }
            }
        }
    }
    Ok(out)
}

/// os.walk: todos los ficheros bajo `dir` (sin seguir enlaces a carpetas).
pub fn recorrer(dir: &Path, out: &mut Vec<PathBuf>) {
    let Ok(rd) = fs::read_dir(dir) else { return };
    for e in rd.flatten() {
        match e.file_type() {
            Ok(t) if t.is_dir() => recorrer(&e.path(), out),
            Ok(t) if t.is_symlink() && e.path().is_dir() => {}
            Ok(_) => out.push(e.path()),
            Err(_) => {}
        }
    }
}

pub fn es_palabra(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

/// dcd.hooked_names: las funciones con nombre que mencionan las fuentes del port.
pub fn hooked_names(root: &Path, names: &HashSet<&str>) -> HashSet<String> {
    let mut paths = Vec::new();
    for r in ["app/src", "sdk/src", "sdk/include"] {
        recorrer(&root.join(r), &mut paths);
    }
    paths.retain(|p| {
        let n = p.file_name().unwrap_or_default().to_string_lossy();
        [".cpp", ".h", ".hpp", ".inc", ".c"].iter().any(|x| n.ends_with(x))
    });
    paths
        .par_iter()
        .flat_map_iter(|p| {
            let text = leer_tolerante(p).unwrap_or_default();
            text.split(|c| !es_palabra(c))
                .filter(|w| names.contains(w))
                .map(str::to_string)
                .collect::<Vec<_>>()
        })
        .collect()
}

/// Una función: su cuerpo (las líneas entre la cabecera y la llave de cierre) dentro del texto de su fichero.
pub struct Cuerpo<'a> {
    pub addr: u32,
    pub fichero: usize,
    pub texto: &'a str,
}

fn cabecera(line: &str) -> Option<&str> {
    let s = line.strip_prefix("DEFINE_REX_FUNC(")?.strip_suffix(") {")?;
    let s = match s.strip_prefix("__imp__") {
        Some(r) if !r.is_empty() => r,
        _ => s,
    };
    (!s.is_empty() && s.chars().all(es_palabra)).then_some(s)
}

/// dcd.all_functions, en el orden del diccionario de Python (primera aparición; el valor, el último).
pub fn all_functions<'a>(ficheros: &'a [Fichero], named: &[(String, u32)]) -> Vec<Cuerpo<'a>> {
    let named: HashMap<&str, u32> = named.iter().map(|(n, a)| (n.as_str(), *a)).collect();
    let por_fichero: Vec<Vec<Cuerpo<'a>>> = ficheros
        .par_iter()
        .enumerate()
        .map(|(fi, f)| {
            let t: &'a str = &f.texto;
            let mut out = Vec::new();
            let mut abierta: Option<(Option<u32>, usize)> = None;
            let mut pos = 0;
            while pos <= t.len() {
                let fin = memchr::memchr(b'\n', &t.as_bytes()[pos..]).map_or(t.len(), |k| pos + k);
                let line = &t[pos..fin];
                match abierta {
                    None => {
                        if line.starts_with('D') {
                            if let Some(name) = cabecera(line) {
                                let hex = name.strip_prefix("sub_").filter(|h| {
                                    h.len() == 8 && h.bytes().all(|b| b.is_ascii_digit() || (b'A'..=b'F').contains(&b))
                                });
                                let addr = match hex {
                                    Some(h) => u32::from_str_radix(h, 16).ok(),
                                    None => named.get(name).copied(),
                                };
                                abierta = Some((addr, (fin + 1).min(t.len())));
                            }
                        }
                    }
                    Some((addr, ini)) => {
                        if line == "}" {
                            if let Some(addr) = addr {
                                let texto = if pos > ini { &t[ini..pos - 1] } else { "" };
                                out.push(Cuerpo { addr, fichero: fi, texto });
                            }
                            abierta = None;
                        }
                    }
                }
                pos = fin + 1;
            }
            // sin llave de cierre: el cuerpo llega hasta el final (como el while de Python)
            if let Some((Some(addr), ini)) = abierta {
                out.push(Cuerpo { addr, fichero: fi, texto: &t[ini..] });
            }
            out
        })
        .collect();
    let mut out: Vec<Cuerpo<'a>> = Vec::new();
    let mut at: HashMap<u32, usize> = HashMap::new();
    for c in por_fichero.into_iter().flatten() {
        match at.get(&c.addr) {
            Some(&i) => out[i] = c,
            None => {
                at.insert(c.addr, out.len());
                out.push(c);
            }
        }
    }
    out
}

/// {dirección: nombre} (el último gana, como el diccionario invertido de Python).
pub struct Nombres(HashMap<u32, String>);

impl Nombres {
    pub fn new(named: &[(String, u32)]) -> Self {
        Nombres(named.iter().map(|(n, a)| (*a, n.clone())).collect())
    }
    pub fn de(&self, a: u32) -> String {
        self.0.get(&a).cloned().unwrap_or_else(|| format!("sub_{a:08X}"))
    }
}
