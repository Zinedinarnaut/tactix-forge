//! cargo bench --locked --manifest-path Core/Cargo.toml --bench document
//! Time the public Rust API with parsing disabled. File I/O exercises the
//! local OS cache and a same-directory rename, with no fsync or Swift code.
use ide_core::Document;
use std::fmt::Write;
use std::fs;
use std::hint::black_box;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const WARMUPS: usize = 4;
const BULK: usize = 41;
const INTERACTIVE: usize = 1001;
const ROW_BYTES: usize = 64;
const VISIBLE_ROWS: usize = 60;
const SNAPSHOTS_PER_BATCH: usize = 128;

fn source(bytes: usize) -> String {
    let mut text = String::with_capacity(bytes);
    for row in 0..bytes / ROW_BYTES {
        let id = (row as u32).wrapping_mul(0x9e37_79b9);
        write!(
            text,
            "let value_{row:08x} = \"Cafe\u{301} 🌍\" // 東京 {id:08x}"
        )
        .unwrap();
        let end = (row + 1) * ROW_BYTES;
        assert!(text.len() < end);
        text.extend(std::iter::repeat_n(' ', end - text.len() - 1));
        text.push('\n');
    }
    assert_eq!(text.len(), bytes);
    text
}

// Exclude the returned value's destruction, e.g. dropping a newly built rope.
fn timed<T>(operation: impl FnOnce() -> T) -> Duration {
    let start = Instant::now();
    let result = black_box(operation());
    let elapsed = start.elapsed();
    drop(result);
    elapsed
}

fn measure(name: &str, n: usize, batch: usize, mut run: impl FnMut(usize) -> Duration) {
    for i in 0..WARMUPS {
        run(i);
    }
    let mut times: Vec<_> = (0..n).map(run).collect();
    times.sort_unstable();
    let micros = |i: usize| times[i].as_secs_f64() * 1e6 / batch as f64;
    let median = micros(n / 2);
    let p95 = micros((95 * n).div_ceil(100) - 1);
    println!("{name:<30} {n:>6} {batch:>6} {median:>14.3} {p95:>14.3}");
}

fn benchmark(dir: &Path, mib: usize) {
    let file = dir.join("source.txt");
    let staging = dir.join("staging.txt");
    let input = source(mib * 1024 * 1024);
    fs::write(&file, &input).unwrap();
    let mut doc = Document::new("source.txt", &input);
    let rows = doc.line_count() - 1;
    assert_eq!(rows, input.len() / ROW_BYTES);
    println!("\n{mib} MiB, {rows} LF-terminated UTF-8 rows");
    println!(
        "{:<30} {:>6} {:>6} {:>14} {:>14}",
        "operation", "n", "batch", "median µs", "p95 µs"
    );

    measure("rope from resident UTF-8", BULK, 1, |_| {
        timed(|| Document::new("source.txt", black_box(&input)))
    });
    measure("read file + build rope", BULK, 1, |_| {
        timed(|| Document::new("source.txt", &fs::read_to_string(&file).unwrap()))
    });

    let middle = doc.line_start(rows / 2);
    for (region, pos) in [("start", 0), ("middle", middle), ("end", doc.length())] {
        for (kind, text) in [("ASCII", "x"), ("Unicode", "👩🏽‍💻")] {
            let end = pos + text.encode_utf16().count();
            measure(
                &format!("insert {kind} at {region}"),
                INTERACTIVE,
                1,
                |_| {
                    let elapsed = timed(|| assert!(doc.replace(pos..pos, black_box(text))));
                    assert!(doc.replace(pos..end, ""));
                    elapsed
                },
            );
        }
    }
    assert_eq!(doc.slice(0..doc.length()).unwrap(), input.as_str());

    measure("viewport, 60 rows", INTERACTIVE, 1, |i| {
        let start = (i * 104_729) % (rows - VISIBLE_ROWS + 1);
        timed(|| {
            for row in start..start + VISIBLE_ROWS {
                let range = doc.line_start(row)..doc.line_start(row + 1);
                black_box(doc.slice(range).unwrap().to_string());
            }
        })
    });
    // A single snapshot can cost less than one clock tick.
    measure("snapshot + drop", INTERACTIVE, SNAPSHOTS_PER_BATCH, |_| {
        timed(|| {
            for _ in 0..SNAPSHOTS_PER_BATCH {
                black_box(doc.snapshot());
            }
        })
    });
    measure("first edit after snapshot", INTERACTIVE, 1, |_| {
        let snapshot = doc.snapshot();
        let elapsed = timed(|| assert!(doc.replace(middle..middle, "x")));
        drop(snapshot);
        assert!(doc.replace(middle..middle + 1, ""));
        elapsed
    });

    let snapshot = doc.snapshot();
    let flatten = || snapshot.slice(0..snapshot.length()).unwrap().to_string();
    measure("export UTF-8 from snapshot", BULK, 1, |_| timed(flatten));
    measure("export + write + rename", BULK, 1, |_| {
        timed(|| {
            fs::write(&staging, flatten()).unwrap();
            fs::rename(&staging, &file).unwrap();
        })
    });
    assert_eq!(fs::read(&file).unwrap(), input.as_bytes());
}

struct Scratch(PathBuf);

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_file(self.0.join("staging.txt"));
        let _ = fs::remove_file(self.0.join("source.txt"));
        let _ = fs::remove_dir(&self.0);
    }
}

fn main() {
    if cfg!(debug_assertions) {
        eprintln!("Run the document benchmark with cargo bench.");
        return;
    }
    let dir = std::env::temp_dir().join(format!(
        "tactix-forge-document-bench-{}",
        std::process::id()
    ));
    fs::create_dir(&dir).unwrap();
    let scratch = Scratch(dir);
    println!("Rust Document, no parser, {WARMUPS} warm-ups per row. Nearest-rank p95.");
    println!("Times are per operation, including batch averages for snapshot + drop.");
    println!("Insertion excludes inverse deletion. File reads are warm. Writes exclude fsync.");
    for mib in [1, 16] {
        benchmark(&scratch.0, mib);
    }
}
