//! Check the Linux test bridge independently of engine's global state.
#![cfg(target_os = "linux")]

use core::ptr;

#[test]
fn reads_only_the_requested_bytes_from_this_process() {
    let source = [0x12u8, 0x34, 0x56, 0x78];
    let mut dest = [0xa5u8; 4];
    // SAFETY: The destination has three writable bytes after its first element.
    let ok = unsafe { cstubs::x4c_read(source[1..].as_ptr().cast(), dest[1..].as_mut_ptr().cast(), 2) };
    assert_eq!(ok, 1);
    assert_eq!(dest, [0xa5, 0x34, 0x56, 0xa5]);
}

#[test]
fn null_and_unmapped_sources_fail_without_aborting() {
    let mut dest = [0xa5u8; 4];
    for source in [ptr::null(), ptr::without_provenance(usize::MAX)] {
        // SAFETY: dest holds the requested four bytes. The kernel checks the source address.
        let ok = unsafe { cstubs::x4c_read(source, dest.as_mut_ptr().cast(), dest.len()) };
        assert_eq!(ok, 0);
        assert_eq!(dest, [0xa5; 4]);
    }
}

#[test]
fn c_block_preserves_the_prefix_on_growth() {
    // SAFETY: The pointers come from the same C allocator and the successful result is freed once.
    unsafe {
        let block = cstubs::x4c_malloc(16);
        assert!(!block.is_null());
        block.cast::<u8>().write(42);
        let grown = cstubs::x4c_realloc(block, 256);
        assert!(!grown.is_null());
        assert_eq!(grown.cast::<u8>().read(), 42);
        cstubs::x4c_free(grown);
    }
}

#[test]
fn tables_are_zeroed_and_released_independently() {
    let first = cstubs::x4c_virtual_alloc(ptr::null_mut(), 8193, 0x3000, 4);
    let second = cstubs::x4c_virtual_alloc(ptr::null_mut(), 4096, 0x3000, 4);
    assert!(!first.is_null() && !second.is_null());
    // SAFETY: The two fresh allocations are disjoint. Only the exact base can release a table.
    unsafe {
        assert_eq!(first.cast::<u8>().add(8192).read(), 0);
        second.cast::<u8>().write(17);
        assert_eq!(cstubs::x4c_virtual_free(first.add(4096), 0, 0x8000), 0);
        assert_eq!(cstubs::x4c_virtual_free(first, 0, 0x8000), 1);
        assert_eq!(second.cast::<u8>().read(), 17);
        assert_eq!(cstubs::x4c_virtual_free(second, 0, 0x8000), 1);
    }
}

#[test]
fn a_read_across_an_inaccessible_page_is_not_a_complete_copy() {
    unsafe extern "C" {
        fn getpagesize() -> i32;
        fn mprotect(base: *mut core::ffi::c_void, bytes: usize, protection: i32) -> i32;
    }
    // SAFETY: The test owns both pages, protects the second, and only the kernel reads the range.
    unsafe {
        let page = getpagesize() as usize;
        let base = cstubs::x4c_virtual_alloc(ptr::null_mut(), 2 * page, 0x3000, 4);
        assert!(!base.is_null());
        assert_eq!(mprotect(base.add(page), page, 0), 0);
        let mut dest = [0u8; 8];
        assert_eq!(cstubs::x4c_read(base.add(page - 4), dest.as_mut_ptr().cast(), dest.len()), 0);
        assert_eq!(cstubs::x4c_virtual_free(base, 0, 0x8000), 1);
    }
}
