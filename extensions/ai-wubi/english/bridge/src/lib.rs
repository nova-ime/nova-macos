use std::{cell::RefCell, ffi::{c_char, c_int, c_void}, path::Path, slice, str};
use glimmer_core::{english::{self, NgramHistory, Sources, SuccessorCache}, sentence::Context};
use glimmer_dictionary::{Misspellings, WordList, english_code};
use glimmer_lm::NgramModel;

type Lua = *mut c_void;
unsafe extern "C" {
    fn lua_tolstring(l: Lua, i: c_int, len: *mut usize) -> *const c_char;
    fn lua_pushlstring(l: Lua, s: *const c_char, len: usize) -> *const c_char;
}
struct English {
    words: WordList, errors: Misspellings, model: NgramModel, cache: SuccessorCache,
}
impl English {
    fn load(dir: &Path) -> Option<Self> {
        Some(Self {
            words: WordList::from_path(dir.join("english.tsv")).ok()?,
            errors: Misspellings::from_path(dir.join("english-misspellings.tsv")).ok()?,
            model: NgramModel::from_path(&dir.join("lm-en.qj")).ok()?,
            cache: SuccessorCache::default(),
        })
    }
    fn query(&mut self, word: &str, earlier: &str, last: &str) -> String {
        let history=match (earlier,last) {
            (_, "") => NgramHistory::Unknown,
            ("", prev) => NgramHistory::Previous(prev),
            (a,b) => NgramHistory::Context(Context::after_two(a,b)),
        };
        if word.is_empty() {
            return english::predict(&self.model,&self.words,history,&Default::default())
                .into_iter().map(|v| v.text).collect::<Vec<_>>().join("\n");
        }
        self.cache.prepare(&self.model,history,&english_code(word));
        let sources=Sources {main:Some(&self.words),personal:None,domain:None,
            misspellings:Some(&self.errors), model:Some(&self.model),history,
            successors:Some(&self.cache),dead_ends:None};
        english::suggest(&sources,word,&Default::default(),9).join("\n")
    }
}
thread_local! { static ENGINE: RefCell<Option<English>> = RefCell::new(None); }
fn argument(l:Lua, i:c_int)->String {
    let mut len=0;
    let ptr=unsafe {lua_tolstring(l,i,&mut len)};
    if ptr.is_null(){return String::new()}
    str::from_utf8(unsafe {slice::from_raw_parts(ptr.cast(),len)}).unwrap_or("").to_owned()
}
#[unsafe(no_mangle)]
pub extern "C" fn nova_glimmer_query(l:Lua)->c_int {
    let result=std::panic::catch_unwind(|| ENGINE.with(|cell|{
        let mut cell=cell.borrow_mut();
        if cell.is_none() { *cell=English::load(Path::new(&argument(l,4))); }
        let engine=cell.as_mut()?;
        Some(engine.query(&argument(l,1),&argument(l,2),&argument(l,3)))
    })).ok().flatten();
    if let Some(s)=result {
        unsafe {lua_pushlstring(l,s.as_ptr().cast(),s.len())};return 1
    }
    0
}
