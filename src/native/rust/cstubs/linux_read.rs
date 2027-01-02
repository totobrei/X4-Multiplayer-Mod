//! Linux unit tests follow gate_read_slow in engine/linux/gate_platform.h.
use core::ffi::{c_int, c_void};

#[repr(C)]
struct IoVec {
    base: *mut c_void,
    length: usize,
}

unsafe extern "C" {
    fn getpid() -> c_int;
    fn process_vm_readv(
        pid: c_int,
        local: *const IoVec,
        local_count: usize,
        remote: *const IoVec,
        remote_count: usize,
        flags: usize,
    ) -> isize;
}

/// Read from the test process. A missing page or a short copy fails the read.
///
/// # Safety
/// The caller provides a writable destination of `bytes` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn x4c_read(source: *const c_void, dest: *mut c_void, bytes: usize) -> c_int {
    if source.is_null() || bytes > isize::MAX as usize {
        return 0;
    }
    let local = IoVec { base: dest, length: bytes };
    let remote = IoVec { base: source.cast_mut(), length: bytes };
    // SAFETY: Both descriptors live through the call. The kernel checks the source, and the
    // caller owns the destination. Only read memory belonging to this test process.
    let copied = unsafe { process_vm_readv(getpid(), &local, 1, &remote, 1, 0) };
    c_int::from(copied == bytes as isize)
}
