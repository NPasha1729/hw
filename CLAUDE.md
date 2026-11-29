# CLAUDE.md - hw inspection kit

A used-machine inspection kit: `go.cmd`/`go.ps1` (Windows, full), `go.sh` (Mac full, Linux basic).
What it does and why: README.md. Every probe, source and threshold: SPEC.md.

If a `private/` folder exists next to this file, read `private/CONTEXT.md` first.

## Rules for changing the code

- Windows PowerShell 5.1 only: no `&&`, `??`, `?.` or ternary. Variables are case-insensitive (`$f` and `$F` are the same). Iterate a hashtable with `.PSBase.Keys`.
- All kit files are ASCII.
- `go.sh` must run on bash 3.2 (macOS default): no associative arrays, no `${x,,}`.
- Before committing:
  - Run `python tools/lint.py`; it must report 0 problems.
  - Run the Windows scenarios with `powershell -ep bypass -f tests/scenarios.ps1`; all must pass.
  - Mac and Linux are covered by `.github/workflows/mac-linux.yml`.
  - In a Linux cloud session there is no PowerShell: lint skips the PowerShell parse check (and says so), and the Windows scenarios cannot run. Changes to `.ps1`/`.cmd` files must be checked on a Windows PC before they are published.
- Never commit reports, binaries or assets (`assets/`, `dist/`, `*.zip`, `*.gguf`, `*.exe`).
- Load tests stay opt-in, and the GPU test is always last. Phase A only reads, and it saves the report before any load test.
- When the kit runs from a USB stick it never downloads anything. Only the one-liner downloads, and only pinned files checked with SHA256.
