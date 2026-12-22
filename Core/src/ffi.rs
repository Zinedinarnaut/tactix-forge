//! All pointers and ownership rules are documented in include/IdeCore.h.
//! Option<&T> is ABI-compatible with a nullable pointer to a sized T.
#[cfg(test)]
use crate::PANIC_AFTER_EDIT;
use crate::{Document, syntax::Span, workspace};
use std::cell::Cell;
use std::ffi::{CStr, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::{ptr, slice, str};

#[cfg(panic = "abort")]
compile_error!("The IDE C API requires panic=unwind to contain Rust panics.");

#[derive(Clone, Copy)]
#[repr(u32)]
pub(super) enum Error {
    Ok = 0,
    InvalidArgument = 1,
    InvalidUtf8 = 2,
    InvalidRange = 3,
    Io = 4,
    Allocation = 5,
    Internal = 6,
}

pub(super) type ApiResult<T> = Result<T, Error>;

thread_local! {
    static LAST_ERROR: Cell<Error> = const { Cell::new(Error::Ok) };
}

#[unsafe(no_mangle)]
extern "C" fn ide_abi_version() -> u32 {
    1
}

#[unsafe(no_mangle)]
extern "C" fn ide_last_error() -> u32 {
    LAST_ERROR.try_with(Cell::get).unwrap_or(Error::Internal) as u32
}

// Only primitive return types cross the boundary. A null pointer, false, or
// zero is the failure value. All mutable operations must stage changes before
// committing them because AssertUnwindSafe alone cannot roll back mutations.
pub(super) fn boundary<T: Default>(call: impl FnOnce() -> ApiResult<T>) -> T {
    let result = match catch_unwind(AssertUnwindSafe(call)) {
        Ok(result) => result,
        Err(payload) => {
            // panic_any allows arbitrary payloads, even a panicking destructor.
            if let Err(second) = catch_unwind(AssertUnwindSafe(|| drop(payload))) {
                std::mem::forget(second);
            }
            Err(Error::Internal)
        }
    };
    let error = result.as_ref().err().copied().unwrap_or(Error::Ok);
    let _ = LAST_ERROR.try_with(|cell| cell.set(error));
    result.unwrap_or_default()
}

unsafe fn path_str<'a>(input: *const c_char) -> ApiResult<&'a str> {
    if input.is_null() {
        return Err(Error::InvalidArgument);
    }
    unsafe { CStr::from_ptr(input) }
        .to_str()
        .map_err(|_| Error::InvalidUtf8)
}

unsafe fn utf8<'a>(input: *const c_char, bytes: usize) -> ApiResult<&'a str> {
    if bytes == 0 {
        return Ok("");
    }
    if input.is_null() || bytes > isize::MAX as usize {
        return Err(Error::InvalidArgument);
    }
    str::from_utf8(unsafe { slice::from_raw_parts(input.cast(), bytes) })
        .map_err(|_| Error::InvalidUtf8)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_new(
    path: *const c_char,
    input: *const c_char,
    bytes: usize,
) -> *mut Document {
    boundary(|| {
        let source = unsafe { utf8(input, bytes)? };
        let path = if path.is_null() {
            ""
        } else {
            unsafe { path_str(path)? }
        };
        Ok(Box::into_raw(Box::new(Document::new(path, source))))
    })
}

fn read<T: Default>(doc: Option<&Document>, call: impl FnOnce(&Document) -> T) -> T {
    boundary(|| Ok(call(doc.ok_or(Error::InvalidArgument)?)))
}

#[unsafe(no_mangle)]
extern "C" fn ide_snapshot(doc: Option<&Document>) -> *mut Document {
    read(doc, |doc| Box::into_raw(Box::new(doc.snapshot())))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_free(doc: *mut Document) {
    boundary(|| {
        if !doc.is_null() {
            drop(unsafe { Box::from_raw(doc) });
        }
        Ok(())
    })
}

#[unsafe(no_mangle)]
extern "C" fn ide_length(doc: Option<&Document>) -> usize {
    read(doc, Document::length)
}

#[unsafe(no_mangle)]
extern "C" fn ide_line_count(doc: Option<&Document>) -> usize {
    read(doc, Document::line_count)
}

#[unsafe(no_mangle)]
extern "C" fn ide_line_start(doc: Option<&Document>, line: usize) -> usize {
    read(doc, |doc| doc.line_start(line))
}

#[unsafe(no_mangle)]
extern "C" fn ide_line_end(doc: Option<&Document>, line: usize) -> usize {
    read(doc, |doc| doc.line_end(line))
}

#[unsafe(no_mangle)]
extern "C" fn ide_line_offset(doc: Option<&Document>, line: usize, column: usize) -> usize {
    read(doc, |doc| doc.line_offset(line, column))
}

#[unsafe(no_mangle)]
extern "C" fn ide_line_for_offset(doc: Option<&Document>, offset: usize) -> usize {
    read(doc, |doc| doc.line_for_offset(offset))
}

#[unsafe(no_mangle)]
extern "C" fn ide_revision(doc: Option<&Document>) -> u64 {
    read(doc, |doc| doc.revision)
}

#[unsafe(no_mangle)]
extern "C" fn ide_parsed_revision(doc: Option<&Document>) -> u64 {
    read(doc, |doc| {
        doc.syntax.as_ref().map_or(doc.revision, |s| s.revision())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_replace(
    doc: Option<&mut Document>,
    start: usize,
    end: usize,
    input: *const c_char,
    bytes: usize,
) -> bool {
    boundary(|| {
        let doc = doc.ok_or(Error::InvalidArgument)?;
        let replacement = unsafe { utf8(input, bytes)? };
        // Edit a cheap copy-on-write rope. An unwind drops only the tentative
        // edit and its possibly inconsistent parser. The original text and
        // revision remain available for editing, recovery, and saving.
        let mut next = doc.snapshot();
        next.syntax = doc.syntax.take();
        if !next.replace(start..end, replacement) {
            doc.syntax = next.syntax;
            return Err(Error::InvalidRange);
        }
        #[cfg(test)]
        if PANIC_AFTER_EDIT.replace(false) {
            panic!("injected error before document commit");
        }
        *doc = next;
        Ok(true)
    })
}

#[repr(C)]
struct IdeEdit {
    start: usize,
    end: usize,
    offset: usize,
    bytes: usize,
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_replace_many(
    doc: Option<&mut Document>,
    edits: *const IdeEdit,
    count: usize,
    input: *const u8,
    bytes: usize,
) -> bool {
    boundary(|| {
        let doc = doc.ok_or(Error::InvalidArgument)?;
        let payload = unsafe { utf8(input.cast(), bytes)? };
        if count == 0 {
            return Ok(true);
        }
        if edits.is_null() || count > (isize::MAX as usize) / size_of::<IdeEdit>() {
            return Err(Error::InvalidArgument);
        }
        let mut changes = Vec::with_capacity(count);
        for edit in unsafe { slice::from_raw_parts(edits, count) } {
            let end = edit
                .offset
                .checked_add(edit.bytes)
                .ok_or(Error::InvalidArgument)?;
            let replacement = payload
                .get(edit.offset..end)
                .ok_or(Error::InvalidArgument)?;
            changes.push((edit.start..edit.end, replacement));
        }
        doc.replace_many(&changes)
            .then_some(true)
            .ok_or(Error::InvalidRange)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_occurrences(
    doc: Option<&Document>,
    needle: *const c_char,
    bytes: usize,
    limit: usize,
    cancelled: Option<extern "C" fn() -> bool>,
    count: Option<&mut usize>,
) -> *mut usize {
    boundary(|| {
        let count = count.ok_or(Error::InvalidArgument)?;
        *count = 0;
        let doc = doc.ok_or(Error::InvalidArgument)?;
        let needle = unsafe { utf8(needle, bytes)? };
        let matches = doc.occurrences(needle, limit, || cancelled.is_some_and(|check| check()));
        if matches.is_empty() {
            return Ok(ptr::null_mut());
        }
        let matches = matches.into_boxed_slice();
        *count = matches.len();
        Ok(Box::into_raw(matches).cast())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_offsets_free(offsets: *mut usize, count: usize) {
    boundary(|| {
        if !offsets.is_null() {
            if count == 0 || count > (isize::MAX as usize) / size_of::<usize>() {
                return Err(Error::InvalidArgument);
            }
            drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(offsets, count)) });
        }
        Ok(())
    })
}

// Keep ownership until the last byte has been written so unwinding during
// chunk iteration cannot leak a partially initialized C buffer.
struct Output(*mut u8);
impl Drop for Output {
    fn drop(&mut self) {
        unsafe { libc::free(self.0.cast()) };
    }
}

fn export<'a>(size: usize, parts: impl IntoIterator<Item = &'a [u8]>) -> ApiResult<*mut c_char> {
    let capacity = size.checked_add(1).ok_or(Error::Allocation)?;
    let buffer = Output(unsafe { libc::malloc(capacity).cast() });
    if buffer.0.is_null() {
        return Err(Error::Allocation);
    }
    let mut written = 0;
    for bytes in parts {
        if bytes.len() > size - written {
            return Err(Error::Internal);
        }
        unsafe { ptr::copy_nonoverlapping(bytes.as_ptr(), buffer.0.add(written), bytes.len()) };
        written += bytes.len();
    }
    if written != size {
        return Err(Error::Internal);
    }
    unsafe { buffer.0.add(size).write(0) };
    let output = buffer.0.cast();
    std::mem::forget(buffer);
    Ok(output)
}

#[unsafe(no_mangle)]
extern "C" fn ide_text(
    doc: Option<&Document>,
    start: usize,
    end: usize,
    mut out_bytes: Option<&mut usize>,
) -> *mut c_char {
    boundary(|| {
        if let Some(size) = out_bytes.as_deref_mut() {
            *size = 0;
        }
        let doc = doc.ok_or(Error::InvalidArgument)?;
        let text = doc.slice(start..end).ok_or(Error::InvalidRange)?;
        let output = export(text.len_bytes(), text.chunks().map(str::as_bytes))?;
        if let Some(size) = out_bytes {
            *size = text.len_bytes();
        }
        Ok(output)
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_string_free(string: *mut c_char) {
    boundary(|| {
        unsafe { libc::free(string.cast()) };
        Ok(())
    })
}

#[unsafe(no_mangle)]
extern "C" fn ide_highlights(
    doc: Option<&Document>,
    start: usize,
    end: usize,
    count: Option<&mut usize>,
) -> *mut Span {
    boundary(|| {
        let count = count.ok_or(Error::InvalidArgument)?;
        *count = 0;
        let doc = doc.ok_or(Error::InvalidArgument)?;
        if start > end {
            return Err(Error::InvalidRange);
        }
        let Some(syntax) = &doc.syntax else {
            return Ok(ptr::null_mut());
        };
        let spans = syntax.spans(start..end.min(doc.length()), doc.length());
        if spans.is_empty() {
            return Ok(ptr::null_mut());
        }
        let spans = spans.into_boxed_slice();
        *count = spans.len();
        Ok(Box::into_raw(spans).cast())
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_spans_free(spans: *mut Span, count: usize) {
    boundary(|| {
        if !spans.is_null() {
            if count == 0 || count > (isize::MAX as usize) / size_of::<Span>() {
                return Err(Error::InvalidArgument);
            }
            drop(unsafe { Box::from_raw(ptr::slice_from_raw_parts_mut(spans, count)) });
        }
        Ok(())
    })
}

fn json<T: serde::Serialize>(result: Option<T>) -> ApiResult<*mut c_char> {
    let value = result.ok_or(Error::Io)?;
    let bytes = serde_json::to_vec(&value).map_err(|_| Error::Internal)?;
    export(bytes.len(), [bytes.as_slice()])
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_index(root: *const c_char) -> *mut c_char {
    boundary(|| json(workspace::index(unsafe { path_str(root)? })))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_search(
    root: *const c_char,
    query: *const c_char,
    limit: usize,
    cancelled: Option<extern "C" fn() -> bool>,
) -> *mut c_char {
    boundary(|| {
        let root = unsafe { path_str(root)? };
        let query = unsafe { path_str(query)? };
        json(workspace::search(root, query, limit, || {
            cancelled.is_some_and(|check| check())
        }))
    })
}

unsafe fn exclusions(input: *const c_char) -> ApiResult<Vec<String>> {
    serde_json::from_str(unsafe { path_str(input)? }).map_err(|_| Error::InvalidArgument)
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_index_filtered(
    root: *const c_char,
    excluded_json: *const c_char,
    cancelled: Option<extern "C" fn() -> bool>,
) -> *mut c_char {
    boundary(|| {
        let root = unsafe { path_str(root)? };
        let excluded = unsafe { exclusions(excluded_json)? };
        json(workspace::index_filtered(root, excluded, || {
            cancelled.is_some_and(|check| check())
        }))
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_tree(
    root: *const c_char,
    excluded_json: *const c_char,
    cancelled: Option<extern "C" fn() -> bool>,
) -> *mut c_char {
    boundary(|| {
        let root = unsafe { path_str(root)? };
        let excluded = unsafe { exclusions(excluded_json)? };
        json(workspace::tree(root, excluded, || {
            cancelled.is_some_and(|check| check())
        }))
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_search_filtered(
    root: *const c_char,
    query: *const c_char,
    limit: usize,
    excluded_json: *const c_char,
    cancelled: Option<extern "C" fn() -> bool>,
) -> *mut c_char {
    boundary(|| {
        let root = unsafe { path_str(root)? };
        let query = unsafe { path_str(query)? };
        let excluded = unsafe { exclusions(excluded_json)? };
        json(workspace::search_filtered(
            root,
            query,
            limit,
            excluded,
            || cancelled.is_some_and(|check| check()),
        ))
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_symbols(
    root: *const c_char,
    query: *const c_char,
    excluded_json: *const c_char,
    cancelled: Option<extern "C" fn() -> bool>,
) -> *mut c_char {
    boundary(|| {
        let root = unsafe { path_str(root)? };
        let query = unsafe { path_str(query)? };
        let excluded = unsafe { exclusions(excluded_json)? };
        json(crate::symbols::search(root, query, excluded, || {
            cancelled.is_some_and(|check| check())
        }))
    })
}

#[cfg(test)]
#[path = "tests.rs"]
mod tests;
