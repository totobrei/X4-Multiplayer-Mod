//! Anonymous read/write tables for Linux unit tests. Track the exact length for MEM_RELEASE,
//! even when the kernel merges two neighbouring mappings in /proc/self/maps.
extern crate std;

use core::ffi::{c_int, c_void};
use core::ptr;
use std::collections::BTreeMap;
use std::sync::Mutex;

const MEM_COMMIT_RESERVE: u32 = 0x3000;
const MEM_RELEASE: u32 = 0x8000;
const PAGE_READWRITE: u32 = 4;
const PROT_READ_WRITE: c_int = 3;
const MAP_PRIVATE_ANONYMOUS: c_int = 0x22;

static TABLES: Mutex<BTreeMap<usize, usize>> = Mutex::new(BTreeMap::new());

unsafe extern "C" {
    fn mmap(addr: *mut c_void, size: usize, prot: c_int, flags: c_int, fd: c_int, offset: i64)
    -> *mut c_void;
    fn munmap(addr: *mut c_void, size: usize) -> c_int;
}

/// Only the fresh, zeroed data pages requested by the table tests are supported.
#[unsafe(no_mangle)]
pub extern "C" fn x4c_virtual_alloc(at: *mut c_void, size: usize, kind: u32, protect: u32) -> *mut c_void {
    if !at.is_null() || size == 0 || kind != MEM_COMMIT_RESERVE || protect != PAGE_READWRITE {
        return ptr::null_mut();
    }
    // SAFETY: anonymous allocation, no fixed address or file. The kernel chooses unused pages.
    let base = unsafe { mmap(ptr::null_mut(), size, PROT_READ_WRITE, MAP_PRIVATE_ANONYMOUS, -1, 0) };
    if base.addr() == usize::MAX {
        return ptr::null_mut();
    }
    TABLES.lock().unwrap().insert(base.addr(), size);
    base
}

/// Release a whole test allocation. Unknown and interior pointers leave the mappings alone.
///
/// # Safety
/// The caller relinquishes the allocation and all references into it.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn x4c_virtual_free(base: *mut c_void, size: usize, kind: u32) -> c_int {
    if size != 0 || kind != MEM_RELEASE {
        return 0;
    }
    let mut tables = TABLES.lock().unwrap();
    let Some(&length) = tables.get(&base.addr()) else {
        return 0;
    };
    // SAFETY: the exact mapping belongs to this test, and the caller has stopped using it.
    if unsafe { munmap(base, length) } != 0 {
        return 0;
    }
    tables.remove(&base.addr());
    1
}
