//! El analizador común de los retoques: lo que en Python son leaf_dead_stores.py y dead_ctx_defs.py.
pub mod arbol;
pub mod funcion;
pub mod pyset;
pub mod tomadas;

pub type Res<T> = Result<T, String>;
