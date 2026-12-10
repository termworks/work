# Introduction

`desk` is a language-neutral development workflow CLI. It tracks projects,
machines, reusable templates, and the local metadata needed to move
between them quickly.

The tool is implemented in Nim, but the product is not Nim-specific: projects
can be Go, Rust, Nim, Python, Node, Zig, or anything else with a filesystem
path.

Core commands:

- `desk project ...`
- `desk machine ...`
- `desk template ...`
- `desk data ...`
- `desk tui`

Running `desk` with no arguments opens the TUI.
