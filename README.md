# cph-ng.nvim

A Neovim sidebar for judging C++ competitive-programming solutions. It shares native `.cph-ng/` case files with [CPH-NG v0.7.13](https://github.com/langningchen/cph-ng/tree/v0.7.13); neither VS Code nor the CPH-NG executable is required.

## Install

Linux with `/proc` mounted, Neovim 0.11+, `gzip`, and a C++ compiler (default `g++`). Wrapper mode also needs GNU-compatible `objcopy`. ZIP import needs Python 3 and Linux `renameat2` support.

With Neovim's native package manager (0.12+):

```lua
vim.pack.add({ "https://github.com/MihneaTeodorStoica/cph-ng.nvim.git" })
require("cph_ng").setup({
  roots = { "~/Projects/competitive-programming" }, -- optional
  -- user_settings = "~/.config/VSCodium/User/settings.json", -- optional
  -- companion = { root = "~/Projects/competitive-programming", port = 27121 }, -- optional
})
```

On 0.11, place the checkout in a `pack/*/start/` directory on `packpath` or install it with your package manager, then call `setup` with the plugin on `runtimepath`.

Without `roots`, the nearest ancestor with a `.cph-ng/` directory is the workspace. The panel appears on C++ source buffers (not headers), updates when switching files, and does not compile or write cases on open.

## Use

| Command | Action |
| --- | --- |
| `:CphFocus` / `<leader>cc` | Focus the panel |
| `:CphRun [n]` / `<leader>cr` | Run all enabled cases, or case `n` |
| `:CphStop` | Stop the active run for this source |
| `:CphReload` | Reload settings and cases from disk |
| `:CphImport {path}` | Import a sample file, directory, ZIP, or one Competitive Companion JSON payload |
| `:CphNew {cpp-path} [companion-json]` | Create a solution from the configured template; optionally import samples |

Panel keys: `a` add, `i` edit input, `e` edit expected output, `d` delete, `x` enable/disable, `Enter` expand, `v` view a full section, `r` run selected, `R` run all, `s` stop, `q` return to source. Save a case editor with `:write` and close it with `:close`. `:setlocal endofline` / `:setlocal noendofline` controls the final newline.

### Competitive Companion

Set `companion.root` to an existing directory inside a CPH-NG workspace. Neovim then keeps a loopback listener on `127.0.0.1:27121` open until exit, even with no C++ file open. Click the [Competitive Companion](https://github.com/jmerle/competitive-companion) toolbar button on a supported problem page to create a template-backed `.cpp` and a native sidecar with the samples. Imports never run code or overwrite existing files.

Single problems open when the current editor is in Normal mode and unmodified. Contest batches are imported one problem per request without switching buffers. Use a different `companion.port` and add it to the browser extension's custom ports if another editor is already listening on 27121. Enable the listener only if you trust local clients to create files in the chosen workspace.

Set `companion.cursor_pattern` to a Vim regex to move the cursor to its first match from the top of an automatically opened solution. For example, `cursor_pattern = [[^\s*\zs// TODO]]` places the cursor on `// TODO` after any indentation. Use `\zs` to choose where within a match the cursor lands. If the pattern is omitted or has no match, Neovim keeps its usual opening position.

### Execution modes and resource limits

Set these in your VS Code user settings or the workspace's `.vscode/settings.json`:

| Setting | Default | Effect |
| --- | --- | --- |
| `cph-ng.run.useWrapper` | `false` | Measure wall time inside C++ `main` when available. Cannot be combined with `useRunner`. |
| `cph-ng.run.useRunner` | `false` | Report child CPU time instead of wall time. The wall-time limit still applies. |
| `cph-ng.run.useHook` | `false` | In wrapper mode, redirect C/C++ file opens to testcase stdin/stdout. |
| `cph-ng.run.unlimitedStack` | `false` | In wrapper or runner mode, raise the solution's stack soft limit to the process's hard limit. |
| `cph-ng.run.compilationTimeout` | `10000` | Timeout in milliseconds per compile step; `0` disables it. |
| `cph-ng.run.timeAddition` | `1000` | Milliseconds added to the hard wall-clock cutoff. |
| `cph-ng.run.memoryAddition` | `64` | MiB added to the hard resident-memory cutoff. |

All modes enforce the task limits or fall back to `cph-ng.problem.defaultTimeLimit` and `cph-ng.problem.defaultMemoryLimit`. Exceeding the configured limit yields `TLE` or `MLE` even if the program finishes within the grace allowance. The supervisor samples the solution process's peak RSS and reads its final peak on exit; it does not enforce an aggregate limit across child processes.

## Compatibility and limits

- Reads native gzip sidecars from CPH-NG 0.7.8–0.7.13; saves 0.7.13. Linked testcase files are not changed when editing or removing a case. Directory imports link `.in` and `.ans`/`.out` files by relative basename by default.
- Reads supported `cph-ng.*` settings from one VSCodium/VS Code user settings file and the workspace's `.vscode/settings.json`, including JSONC. Workspace values override user values, and supported problem overrides take precedence. Malformed settings or data block runs and writes.
- All execution modes run local code with your account's permissions. **Run only trusted source and workspace/compiler settings.** This is not a sandbox. Checkers and interactors are not supported.
- Do not actively modify the same problem in both editors. Writes check for external changes, but editors do not share a lock. A stale case edit keeps its text; reload the cases and reopen the editor before retrying.

The native data format and matching conventions are attributed to [langningchen/cph-ng](https://github.com/langningchen/cph-ng/tree/v0.7.13). This is an independent implementation, licensed under AGPL-3.0-only.

## Tests

```sh
nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' -l tests/integration.lua
nvim --headless -u NONE -i NONE -n --cmd 'set runtimepath^=.' -l tests/companion.lua
```
