# <img src="Docs/Forge.png" width="56" height="56" align="middle" alt=""> TACTIX Forge

A native macOS IDE for Swift and Rust, built by TACTIX Engineering. Runs on Apple Silicon with macOS 27 or later.

[![Meridian’s SwiftUI view open in TACTIX Forge, with the file navigator and four editor tabs](Docs/Screenshots/editor.png)](https://raw.githubusercontent.com/Zinedinarnaut/tactix-forge/main/Docs/Screenshots/editor.png)

[Full size (2000 × 1496)](https://raw.githubusercontent.com/Zinedinarnaut/tactix-forge/main/Docs/Screenshots/editor.png) · [10-bit HDR](https://raw.githubusercontent.com/Zinedinarnaut/tactix-forge/main/Docs/Screenshots/editor.heic) · [More screenshots](Docs/Screenshots/README.md)

## Build and run

Install Xcode 27 and Rust with Cargo, then run these commands in Terminal.

```sh
git clone https://github.com/Zinedinarnaut/tactix-forge.git
cd tactix-forge
./script/build_and_run.sh
```

The script builds the Rust library, links the Swift app and opens `dist/TACTIX Forge.app`. The app is signed for local use.

Xcode supplies SourceKit-LSP. For Rust completions and diagnostics, install `rust-analyzer` with `rustup component add rust-analyzer`.

## Try it with Meridian

[Meridian](Examples/Meridian) is a SwiftUI app that compares working hours across six cities. Open `Examples/Meridian` as a folder in Forge and run `swift run` in the integrated terminal.

Press **⌘P** to find `City.swift`. Add `City("Berlin", "Europe/Berlin"),` after London, save, then quit Meridian and run it again. Use **⌘T** to jump to the `workingHours` declaration or **⇧⌘F** to find where it’s called.

## Development

SwiftUI and AppKit handle the workspace. Core Text shapes each line, Metal draws it, and Rust owns the text buffer, Tree-sitter parsing and project index.

```sh
./script/build_and_run.sh --test
```

[Editor guide](Docs/Guide.md) · [Build and test options](Docs/Building.md) · [Architecture](Docs/Architecture.md) · [Benchmarks](Docs/Performance.md) · [Roadmap](Docs/Roadmap.md)

---

<p align="center">
  <a href="Support/TACTIXEngineering.png">
    <img src="Docs/Screenshots/company-credit.png" width="208" height="54" alt="TACTIX Engineering">
  </a>
</p>
