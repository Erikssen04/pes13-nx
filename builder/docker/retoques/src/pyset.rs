//! El `set` de CPython (Objects/setobject.c) para enteros: el orden en que `pop()` saca los elementos es el mismo.
//! r1_preserve.py recorre `work = set(...)` con `pop()` y el texto de los motivos (y "unstable") depende de ese orden:
//! con esta copia la salida es byte a byte la de Python. Comprobado contra CPython con `retoques pyset_test`.

const EMPTY: u64 = u64::MAX;
const DUMMY: u64 = u64::MAX - 1;
const LINEAR_PROBES: usize = 9;

pub struct PySet {
    table: Vec<u64>,
    fill: usize,
    used: usize,
    finger: usize,
}

impl Default for PySet {
    fn default() -> Self {
        PySet { table: vec![EMPTY; 8], fill: 0, used: 0, finger: 0 }
    }
}

fn insert_clean(table: &mut [u64], key: u64) {
    let mask = table.len() - 1;
    let mut i = key as usize & mask;
    let mut perturb = key as usize;
    loop {
        if table[i] == EMPTY {
            table[i] = key;
            return;
        }
        if i + LINEAR_PROBES <= mask {
            for j in i + 1..=i + LINEAR_PROBES {
                if table[j] == EMPTY {
                    table[j] = key;
                    return;
                }
            }
        }
        perturb >>= 5;
        i = (i.wrapping_mul(5).wrapping_add(1).wrapping_add(perturb)) & mask;
    }
}

impl PySet {
    fn mask(&self) -> usize {
        self.table.len() - 1
    }

    pub fn is_empty(&self) -> bool {
        self.used == 0
    }

    fn resize(&mut self, minused: usize) {
        let mut size = 8;
        while size <= minused {
            size <<= 1;
        }
        let mut table = vec![EMPTY; size];
        for &k in &self.table {
            if k < DUMMY {
                insert_clean(&mut table, k);
            }
        }
        self.table = table;
        self.fill = self.used;
    }

    pub fn add(&mut self, key: u32) {
        let key = key as u64;
        let mask = self.mask();
        let mut i = key as usize & mask;
        let mut perturb = key as usize;
        let mut freeslot = None;
        let slot = 'search: loop {
            let probes = if i + LINEAR_PROBES <= mask { LINEAR_PROBES } else { 0 };
            for j in i..=i + probes {
                match self.table[j] {
                    EMPTY => break 'search j,
                    k if k == key => return,
                    DUMMY => freeslot = Some(j),
                    _ => {}
                }
            }
            perturb >>= 5;
            i = (i.wrapping_mul(5).wrapping_add(1).wrapping_add(perturb)) & mask;
        };
        if let Some(f) = freeslot {
            self.table[f] = key;
            self.used += 1;
            return;
        }
        self.table[slot] = key;
        self.fill += 1;
        self.used += 1;
        if self.fill * 5 >= mask * 3 {
            self.resize(if self.used > 50000 { self.used * 2 } else { self.used * 4 });
        }
    }

    /// set(d) con d un dict: se presiona el tamaño y se añade en el orden del dict.
    pub fn from_dict_keys(keys: &[u32]) -> PySet {
        let mut s = PySet::default();
        if keys.len() * 5 >= s.mask() * 3 {
            s.resize(keys.len() * 2);
        }
        for &k in keys {
            s.add(k);
        }
        s
    }

    /// s |= other
    pub fn update(&mut self, other: &PySet) {
        if other.used == 0 {
            return;
        }
        if (self.fill + other.used) * 5 >= self.mask() * 3 {
            self.resize((self.used + other.used) * 2);
        }
        if self.fill == 0 && self.mask() == other.mask() && other.fill == other.used {
            self.table.copy_from_slice(&other.table);
            self.fill = other.fill;
            self.used = other.used;
            return;
        }
        if self.fill == 0 {
            self.fill = other.used;
            self.used = other.used;
            for &k in &other.table {
                if k < DUMMY {
                    insert_clean(&mut self.table, k);
                }
            }
            return;
        }
        for &k in &other.table {
            if k < DUMMY {
                self.add(k as u32);
            }
        }
    }

    pub fn pop(&mut self) -> Option<u32> {
        if self.used == 0 {
            return None;
        }
        let mask = self.mask();
        let mut i = self.finger & mask;
        while self.table[i] >= DUMMY {
            i += 1;
            if i > mask {
                i = 0;
            }
        }
        let k = self.table[i];
        self.table[i] = DUMMY;
        self.used -= 1;
        self.finger = i + 1;
        Some(k as u32)
    }
}
