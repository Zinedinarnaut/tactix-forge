//! Read-only, revision-checked queries on the editor's parsed trees.
use crate::{
    Document,
    ffi::{Error, boundary},
};
use std::ffi::c_void;
use tree_sitter::{Node, Tree};

#[repr(C)]
#[derive(Default)]
struct Pair {
    opening: usize,
    closing: usize,
}

#[unsafe(no_mangle)]
extern "C" fn ide_ascii_line(doc: Option<&Document>, line: usize) -> bool {
    boundary(|| {
        let doc = doc.ok_or(Error::InvalidArgument)?;
        let row = doc.text.get_line(line).ok_or(Error::InvalidRange)?;
        Ok(row
            .chunks()
            .all(|c| c.is_ascii() && !c.as_bytes().contains(&b'\t')))
    })
}

fn current(doc: &Document) -> Option<Tree> {
    doc.syntax.as_ref()?.current_tree(doc.revision)
}

// Adjacent tokens on the same syntax level pair up. Never match bracket
// characters in strings or comments. Bound the worst case for incomplete code.
fn partner(node: Node<'_>) -> Option<Node<'_>> {
    let (opposite, forward) = match node.kind() {
        "(" => (")", true),
        "[" => ("]", true),
        "{" => ("}", true),
        ")" => ("(", false),
        "]" => ("[", false),
        "}" => ("{", false),
        _ => return None,
    };
    let parent = node.parent()?;
    let edge = parent.child(if forward {
        parent.child_count().checked_sub(1)?
    } else {
        0
    })?;
    let far = parent.child(if forward {
        0
    } else {
        parent.child_count().checked_sub(1)?
    })?;
    if node == far && edge.kind() == opposite && !edge.is_missing() {
        return Some(edge);
    }
    let mut cursor = parent.walk();
    cursor.goto_first_child_for_byte(node.start_byte())?;
    let mut depth = 0;
    for _ in 0..2048 {
        let moved = if forward {
            cursor.goto_next_sibling()
        } else {
            cursor.goto_previous_sibling()
        };
        if !moved {
            break;
        }
        let next = cursor.node();
        if next.kind() == node.kind() {
            depth += 1;
        } else if next.kind() == opposite {
            if depth == 0 {
                return (!next.is_missing()).then_some(next);
            }
            depth -= 1;
        }
    }
    None
}

fn match_at(doc: &Document, offset: usize) -> Option<Pair> {
    let text = &doc.text;
    let mut tree = None;
    for pos in [Some(offset), offset.checked_sub(1)].into_iter().flatten() {
        let char_idx = text.utf16_cu_to_char(pos);
        if !matches!(
            text.get_char(char_idx),
            Some('(' | ')' | '[' | ']' | '{' | '}')
        ) {
            continue;
        }
        if tree.is_none() {
            tree = Some(current(doc)?);
        }
        let byte = text.char_to_byte(char_idx);
        let node = tree
            .as_ref()?
            .root_node()
            .descendant_for_byte_range(byte, byte + 1)?;
        if let Some(other) = partner(node) {
            let second = text.char_to_utf16_cu(text.byte_to_char(other.start_byte()));
            return Some(Pair {
                opening: pos.min(second),
                closing: pos.max(second),
            });
        }
    }
    None
}

#[unsafe(no_mangle)]
extern "C" fn ide_brackets(doc: Option<&Document>, offset: usize, pair: Option<&mut Pair>) -> bool {
    boundary(|| {
        let doc = doc.ok_or(Error::InvalidArgument)?;
        let pair = pair.ok_or(Error::InvalidArgument)?;
        *pair = Pair::default();
        if doc.chars(offset..offset).is_none() {
            return Err(Error::InvalidRange);
        }
        let Some(result) = match_at(doc, offset) else {
            return Ok(false);
        };
        *pair = result;
        Ok(true)
    })
}

#[unsafe(no_mangle)]
extern "C" fn ide_outline_snapshot(doc: Option<&Document>) -> *mut Tree {
    boundary(|| {
        Ok(current(doc.ok_or(Error::InvalidArgument)?)
            .map_or(std::ptr::null_mut(), |tree| Box::into_raw(Box::new(tree))))
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn ide_outline_free(tree: *mut Tree) {
    boundary(|| {
        if !tree.is_null() {
            drop(unsafe { Box::from_raw(tree) });
        }
        Ok(())
    })
}

type Visit = extern "C" fn(*mut c_void, usize, usize, u32) -> bool;

fn kind(node: Node<'_>) -> Option<u32> {
    match node.kind() {
        "class_declaration"
        | "protocol_declaration"
        | "struct_item"
        | "enum_item"
        | "mod_item"
        | "impl_item"
        | "trait_item"
        | "union_item" => Some(1),
        "function_declaration"
        | "function_item"
        | "init_declaration"
        | "deinit_declaration"
        | "function_signature_item"
        | "protocol_function_declaration"
        | "subscript_declaration" => Some(2),
        "typealias_declaration"
        | "type_item"
        | "macro_definition"
        | "macro_declaration"
        | "const_item"
        | "static_item" => Some(3),
        "multiline_comment" | "block_comment" => Some(0),
        _ => {
            let first = node.child(0)?.kind();
            if !matches!(first, "{" | "[" | "(") {
                return None;
            }
            let last = node.child(node.child_count() - 1)?;
            (!last.is_missing()
                && matches!((first, last.kind()), ("{", "}") | ("[", "]") | ("(", ")")))
            .then_some(0)
        }
    }
}

// Iterative traversal avoids recursion on deeply nested, incomplete code.
// Skip single-line subtrees after recording any declaration at their root.
fn visit_outline(tree: &Tree, mut visit: impl FnMut(usize, usize, u32) -> bool) {
    let mut cursor = tree.walk();
    loop {
        let node = cursor.node();
        let first = node.start_position().row;
        let last = node.end_position().row;
        if node.is_named()
            && let Some(kind) = kind(node)
            && (kind != 0 || last > first + 1)
            && !visit(first, last, kind)
        {
            return;
        }
        if (first < last || node == tree.root_node()) && cursor.goto_first_child() {
            continue;
        }
        while !cursor.goto_next_sibling() {
            if !cursor.goto_parent() {
                return;
            }
        }
    }
}

#[unsafe(no_mangle)]
extern "C" fn ide_outline_visit(
    tree: Option<&Tree>,
    context: *mut c_void,
    callback: Option<Visit>,
) -> bool {
    boundary(|| {
        let tree = tree.ok_or(Error::InvalidArgument)?;
        let callback = callback.ok_or(Error::InvalidArgument)?;
        visit_outline(tree, |a, b, k| callback(context, a, b, k));
        Ok(true)
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    #[test]
    fn delimiters_ignore_strings_and_outline_is_a_snapshot() {
        for (name, code) in [
            ("demo.rs", "fn example()"),
            ("demo.swift", "func example()"),
        ] {
            let source = format!("// 🧰\n{code} {{\n    let x = \"}}\";\n    // (\n}}\n");
            let mut doc = Document::new(name, &source);
            let deadline = Instant::now() + Duration::from_secs(15);
            let tree = loop {
                if let Some(tree) = current(&doc) {
                    break tree;
                }
                assert!(Instant::now() < deadline);
                std::thread::sleep(Duration::from_millis(2));
            };
            let start = doc.line_start(1) + code.len() + 1;
            for point in [start, start + 1, doc.line_start(4), doc.line_start(4) + 1] {
                let pair = match_at(&doc, point).unwrap();
                assert_eq!((pair.opening, pair.closing), (start, doc.line_start(4)));
            }
            assert!(match_at(&doc, doc.line_start(2) + 13).is_none());
            assert!(doc.replace(0..doc.length(), ""));
            let mut outline = Vec::new();
            visit_outline(&tree, |a, b, k| {
                outline.push((a, b, k));
                true
            });
            assert!(outline.contains(&(1, 4, 2)), "{name}: {outline:?}");
            assert!(outline.contains(&(1, 4, 0)), "{name}: {outline:?}");
        }
    }
}
