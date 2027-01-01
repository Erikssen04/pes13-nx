//! Lo justo de json.dump de Python (ensure_ascii, separadores por defecto o indent=0).
pub enum J {
    S(String),
    I(i64),
    U(u64),
    Null,
    L(Vec<J>),
    O(Vec<(String, J)>),
}

fn cadena(s: &str, out: &mut String) {
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (' '..='~').contains(&c) => out.push(c),
            c => {
                let mut b = [0u16; 2];
                for u in c.encode_utf16(&mut b) {
                    out.push_str(&format!("\\u{u:04x}"));
                }
            }
        }
    }
    out.push('"');
}

impl J {
    pub fn escribir(&self, out: &mut String, lineas: bool) {
        let (abre, cierra, n) = match self {
            J::S(s) => return cadena(s, out),
            J::I(i) => return out.push_str(&i.to_string()),
            J::U(i) => return out.push_str(&i.to_string()),
            J::Null => return out.push_str("null"),
            J::L(v) => ('[', ']', v.len()),
            J::O(v) => ('{', '}', v.len()),
        };
        out.push(abre);
        for k in 0..n {
            if k > 0 {
                out.push_str(if lineas { "," } else { ", " });
            }
            if lineas {
                out.push('\n');
            }
            match self {
                J::L(v) => v[k].escribir(out, lineas),
                J::O(v) => {
                    cadena(&v[k].0, out);
                    out.push_str(": ");
                    v[k].1.escribir(out, lineas);
                }
                _ => unreachable!(),
            }
        }
        if lineas && n > 0 {
            out.push('\n');
        }
        out.push(cierra);
    }
}
