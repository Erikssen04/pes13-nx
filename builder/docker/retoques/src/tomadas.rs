//! lds.address_taken y lds.calling_text: las funciones cuya dirección se usa (para --validate-indirect).
use crate::arbol::{self, Cuerpo};
use crate::Res;
use rayon::prelude::*;
use regex::Regex;
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

const ENTRY_POINT: u32 = 0x826F46F0;

fn env_uno(n: &str) -> bool {
    std::env::var(n).map(|v| v == "1").unwrap_or(false)
}

fn blanquear(s: &str) -> String {
    s.chars().map(|c| if c == '\n' { '\n' } else { ' ' }).collect()
}

/// lds.calling_text
fn calling_text(root: &Path, path: &Path, text: &str) -> String {
    let hot = root.join("app/src/cpu/hot");
    if path == hot.join("hand.txt") {
        let mut generated = HashSet::new();
        let re = Regex::new(r"^\s*([0-9A-Fa-f]{8})\b").unwrap();
        if let Ok(t) = arbol::leer(&hot.join("ssasr_natives.txt")) {
            for l in t.lines() {
                if let Some(c) = re.captures(l) {
                    generated.insert(c[1].to_uppercase());
                }
            }
        }
        let sin = Regex::new(r"#[^\n]*").unwrap().replace_all(text, " ").into_owned();
        let ent = Regex::new(r"^\s*(?:sub_)?([0-9A-Fa-f]{8})\b").unwrap();
        let calls = Regex::new(r"\bcalls=(\S+)").unwrap();
        let mut out: Vec<String> = Vec::new();
        for l in sin.split('\n') {
            if ent.captures(l).is_some_and(|c| generated.contains(&c[1].to_uppercase())) {
                continue;
            }
            out.extend(calls.captures_iter(l).map(|c| c[1].to_string()));
        }
        return out.join(" ");
    }
    let p = path.to_string_lossy();
    if p.ends_with(".toml") {
        let mut s = text.to_string();
        for key in ["non_volatile_as_local_exclude", "non_argument_as_local_keep", "non_volatile_as_local_keep"] {
            let re = Regex::new(&format!(r"(?m)^{key}\s*=\s*\[")).unwrap();
            let Some(m) = re.find(&s) else { continue };
            let (a, mut j) = (m.start(), m.end() - 1);
            let b = s.as_bytes();
            let mut depth = 0;
            while j < b.len() {
                if b[j] == b'[' {
                    depth += 1;
                } else if b[j] == b']' {
                    depth -= 1;
                    if depth == 0 {
                        break;
                    }
                }
                j += 1;
            }
            let fin = (j + 1).min(s.len());
            s = format!("{}{}{}", &s[..a], blanquear(&s[a..fin]), &s[fin..]);
        }
        return s;
    }
    if ![".cpp", ".h", ".hpp", ".inc", ".c"].iter().any(|x| p.ends_with(x)) {
        return text.to_string();
    }
    let c: Vec<char> = text.chars().collect();
    let n = c.len();
    let mut out = String::with_capacity(text.len());
    let mut i = 0;
    while i < n {
        let ch = c[i];
        let next = c.get(i + 1).copied();
        let j;
        if ch == '/' && next == Some('/') {
            j = (i..n).find(|&k| c[k] == '\n').unwrap_or(n);
        } else if ch == '/' && next == Some('*') {
            j = (i + 2..n.saturating_sub(1)).find(|&k| c[k] == '*' && c[k + 1] == '/').map_or(n, |k| k + 2);
        } else if (ch == '"' || ch == '\'') && !(ch == '\'' && i > 0 && c[i - 1].is_alphanumeric()) {
            let mut k = i + 1;
            while k < n && c[k] != ch && c[k] != '\n' {
                k += if c[k] == '\\' { 2 } else { 1 };
            }
            j = (k + 1).min(n);
        } else {
            out.push(ch);
            i += 1;
            continue;
        }
        out.extend(c[i..j].iter().map(|&x| if x == '\n' { '\n' } else { ' ' }));
        i = j;
    }
    Regex::new(r"\bkNative_[0-9A-Fa-f]{8}\b").unwrap().replace_all(&out, "               ").into_owned()
}

pub const DATO: u8 = 1;
pub const LIS: u8 = 2;
pub const ENTRADA: u8 = 4;
pub const PROMOVIDA: u8 = 8;

/// Por qué se considera usada una dirección: las marcas de arriba y los ficheros fuente que la nombran.
#[derive(Default)]
pub struct Motivo {
    pub marcas: u8,
    pub en: Vec<String>,
}

fn hex_en_texto(text: &str, starts: &HashSet<u32>, out: &mut HashSet<u32>) {
    for w in text.as_bytes().split(|b| !b.is_ascii_hexdigit()) {
        if w.len() == 8 && w[0] == b'8' && (w[1] == b'2' || w[1] == b'3') {
            let a = u32::from_str_radix(std::str::from_utf8(w).unwrap(), 16).unwrap();
            if starts.contains(&a) {
                out.insert(a);
            }
        }
    }
}

fn glob_dir(dir: &Path, f: impl Fn(&str) -> bool) -> Vec<PathBuf> {
    arbol::nombres(dir)
        .unwrap_or_default()
        .into_iter()
        .filter(|n| !n.starts_with('.') && f(n))
        .map(|n| dir.join(n))
        .collect()
}

fn fuentes(root: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for r in ["app/src", "sdk/src", "sdk/include"] {
        let mut v = Vec::new();
        arbol::recorrer(&root.join(r), &mut v);
        v.retain(|p| {
            let n = p.to_string_lossy();
            [".cpp", ".h", ".hpp", ".inc", ".c", ".toml", ".txt"].iter().any(|x| n.ends_with(x))
        });
        out.extend(v);
    }
    let app = root.join("app");
    out.extend(glob_dir(&app, |n| n.ends_with(".toml") && !n.ends_with("thunks.toml")));
    out.extend(glob_dir(&app.join("config"), |n| {
        n.ends_with(".toml") && !n.ends_with("thunks.toml") && !n.ends_with("renut_funcs.toml")
    }));
    out.extend(glob_dir(&app, |n| n.ends_with(".txt")));
    let listas = !env_uno("SASRT_LIVE_OUT_LISTS_NAMED");
    let no_hook = !env_uno("BLUR_LIVE_OUT_LISTS_NAMED");
    let nativas = !env_uno("SSASR_LIVE_OUT_NAMES_ALL");
    let hot = app.join("src/cpu/hot");
    out.retain(|p| {
        !(listas && (*p == hot.join("localized.txt") || *p == hot.join("localized_bulk.txt"))
            || no_hook
                && (*p == app.join("indirect_promotions.txt")
                    || *p == app.join("indirect_no_cache.txt")
                    || p.to_string_lossy().ends_with(".draft.txt"))
            || nativas && *p == hot.join("ssasr_natives.txt"))
    });
    out
}

fn sections(img: &[u8]) -> Res<Vec<(Vec<u8>, usize, usize)>> {
    let bad = || "imagen: cabecera PE ilegible".to_string();
    let u32le = |a: usize| img.get(a..a + 4).map(|s| u32::from_le_bytes(s.try_into().unwrap()) as usize).ok_or_else(bad);
    let u16le = |a: usize| img.get(a..a + 2).map(|s| u16::from_le_bytes(s.try_into().unwrap()) as usize).ok_or_else(bad);
    let pe = u32le(0x3C)?;
    let count = u16le(pe + 6)?;
    let mut at = pe + 24 + u16le(pe + 20)?;
    let mut out = Vec::new();
    for _ in 0..count {
        let (size, va) = (u32le(at + 8)?, u32le(at + 12)?);
        let name = img.get(at..at + 8).ok_or_else(bad)?;
        let k = name.iter().rposition(|&b| b != 0).map_or(0, |k| k + 1);
        out.push((name[..k].to_vec(), va, size));
        at += 40;
    }
    Ok(out)
}

/// Las parejas lis / addi|ori de una función y los destinos promovidos.
fn en_cuerpo(texto: &str, starts: &HashSet<u32>, promo: &Regex, out: &mut Vec<(u32, u8)>) {
    let lines: Vec<&str> = texto.split('\n').collect();
    let mut resolved = HashSet::new();
    let mut his: std::collections::HashMap<&str, HashSet<u32>> = Default::default();
    let mut pares = Vec::new();
    let reg = |s: &str| s.len() > 1 && s.starts_with('r') && s[1..].bytes().all(|b| b.is_ascii_digit());
    let num = |s: &str| {
        let d = s.strip_prefix('-').unwrap_or(s);
        (!d.is_empty() && d.bytes().all(|b| b.is_ascii_digit())).then(|| s.parse::<i64>().ok()).flatten()
    };
    for (i, line) in lines.iter().enumerate() {
        if *line == "\t// bctr " && lines.get(i + 2).is_some_and(|l| l.starts_with("\treturn;")) {
            if let Some(s) = lines[i + 1].strip_prefix('\t').and_then(|s| s.strip_suffix("(ctx, base);")) {
                let s = s.strip_prefix("__imp__").unwrap_or(s);
                if let Some(h) = s.strip_prefix("sub_").filter(|h| h.len() == 8) {
                    if h.bytes().all(|b| b.is_ascii_digit() || (b'A'..=b'F').contains(&b)) {
                        resolved.insert(u32::from_str_radix(h, 16).unwrap());
                    }
                }
            }
        }
        if let Some(s) = line.strip_prefix("\t// ") {
            if let Some(r) = s.strip_prefix("lis ") {
                if let Some((a, b)) = r.split_once(',') {
                    if let (true, Some(v)) = (reg(a), num(b)) {
                        his.entry(a).or_default().insert((v & 0xFFFF) as u32);
                    }
                }
            } else if let Some((mn, r)) = s.split_once(' ') {
                if matches!(mn, "addi" | "ori" | "addic") {
                    let mut it = r.split(',');
                    if let (Some(a), Some(b), Some(c), None) = (it.next(), it.next(), it.next(), it.next()) {
                        if let (true, true, Some(lo)) = (reg(a), reg(b), num(c)) {
                            if let Some(hs) = his.get(b) {
                                for &hi in hs {
                                    let v = if mn == "ori" {
                                        ((hi as u64) << 16) as i64 | (lo & 0xFFFF)
                                    } else {
                                        (((hi as i64) << 16) + lo) & 0xFFFF_FFFF
                                    };
                                    if let Ok(v) = u32::try_from(v) {
                                        pares.push(v);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if line.contains("REX_PROMOTED_IS") {
            for c in promo.captures_iter(line) {
                let t = u32::from_str_radix(&c[1], 16).unwrap();
                if starts.contains(&t) {
                    out.push((t, PROMOVIDA));
                }
            }
        }
    }
    // los destinos de salto resueltos se conocen con la función entera (aquí da igual: se filtran al final)
    out.extend(pares.into_iter().filter(|a| starts.contains(a) && !resolved.contains(a)).map(|a| (a, LIS)));
}

pub fn address_taken(
    root: &Path,
    gen: &Path,
    image: &Path,
    starts: &HashSet<u32>,
    cuerpos: &[Cuerpo],
) -> Res<HashMap<u32, Motivo>> {
    let pch = arbol::nombres(gen)?
        .into_iter()
        .find(|n| n.ends_with("_pch.h"))
        .ok_or("no hay *_pch.h en el árbol")?;
    let pch = arbol::leer(&gen.join(pch))?;
    let value = |name: &str| -> Res<usize> {
        let re = Regex::new(&format!(r"#define {name} (0x[0-9A-Fa-f]+)")).unwrap();
        let c = re.captures(&pch).ok_or(format!("el pch no define {name}"))?;
        usize::from_str_radix(&c[1][2..], 16).map_err(|e| e.to_string())
    };
    let (image_base, code_base, code_size) = (value("REX_IMAGE_BASE")?, value("REX_CODE_BASE")?, value("REX_CODE_SIZE")?);
    let img = fs::read(image).map_err(|e| format!("no se puede leer la imagen {}: {e}", image.display()))?;
    let code_lo = code_base - image_base;
    let code_hi = code_lo + code_size;
    let mut taken: HashMap<u32, Motivo> = HashMap::new();
    for (name, va, size) in sections(&img)? {
        let (lo, hi) = (va, (va + size).min(img.len()));
        if name == b".pdata" || (lo >= code_lo && hi <= code_hi) || hi <= lo {
            continue;
        }
        for w in img[lo..hi].chunks_exact(4) {
            let w = u32::from_be_bytes(w.try_into().unwrap());
            if starts.contains(&w) {
                taken.entry(w).or_default().marcas |= DATO;
            }
        }
    }
    let promo = Regex::new(r"REX_PROMOTED_IS\(ctr\.u32, 0x([0-9A-F]{8})u\)").unwrap();
    let en: Vec<Vec<(u32, u8)>> = cuerpos
        .par_iter()
        .map(|c| {
            let mut s = Vec::new();
            en_cuerpo(c.texto, starts, &promo, &mut s);
            s
        })
        .collect();
    for (a, m) in en.into_iter().flatten() {
        taken.entry(a).or_default().marcas |= m;
    }
    taken.entry(ENTRY_POINT).or_default().marcas |= ENTRADA;
    let nativas_todas = env_uno("SSASR_LIVE_OUT_NAMES_ALL");
    let paths = fuentes(root);
    let de_fuentes: Vec<HashSet<u32>> = paths
        .par_iter()
        .map(|p| {
            let mut s = HashSet::new();
            if let Some(mut text) = arbol::leer_tolerante(p) {
                if !nativas_todas {
                    text = calling_text(root, p, &text);
                }
                hex_en_texto(&text, starts, &mut s);
            }
            s
        })
        .collect();
    for (p, s) in paths.iter().zip(de_fuentes) {
        if s.is_empty() {
            continue;
        }
        let rel = p.strip_prefix(root).unwrap_or(p).to_string_lossy().replace('\\', "/");
        for a in s {
            taken.entry(a).or_default().en.push(rel.clone());
        }
    }
    Ok(taken)
}
