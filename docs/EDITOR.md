# The editor's keys

Simurvan's Neovim (ADR 0235) opens with `SUPER+N` or `nvim`. Space is the
leader: press it and wait, and which-key shows what comes next. `Space ?`
searches every key. A `~/.config/nvim` of your own replaces all of this.

With the Persian layout on, Normal mode's keys still work: each Persian
letter is read as the Latin letter on the same key, and Persian digits are
counts.

## Start screen

| Key | Does |
|---|---|
| `f` / `g` / `r` | find a file / find text / recent files |
| `p` / `e` | your projects (`simurvan project list`) / the files here |
| `n` / `l` | a new file / LazyGit |
| `1`–`9` | open the project or file with that number |

## Everyday

| Key | Does |
|---|---|
| `Ctrl+S` | save |
| `Ctrl+H` `J` `K` `L` | the window to the left, below, above, right |
| `Shift+H` / `Shift+L` | previous / next buffer |
| `Alt+J` / `Alt+K` | move the line (or the selection) down / up |
| `Esc` | clear the search |
| `-` | this file's folder (oil: edit it like text) |
| `Space e` / `Space E` | files in a float / the project's files |
| `Space q q` | quit |

## Find (`Space f`)

| Key | Does |
|---|---|
| `Space Space` / `Space /` / `Space ,` | a file / text / open buffers |
| `Space f r` | recent files |
| `Space f w` | this word in the project |
| `Space f d` / `Space f D` | problems in this file / in the project |
| `Space f p` | projects |
| `Space f h` / `Space f k` / `Space f c` | help / keys / commands |
| `Space f R` | the last search again |

## Code (`Space c`, with a language server)

| Key | Does |
|---|---|
| `g d` / `g D` / `g r` / `g I` / `g y` | definition / declaration / references / implementations / type |
| `K` | what this is |
| `Space c a` / `Space c r` | code action / rename |
| `Space c f` | format (also on save; `Space u f` turns that off) |
| `Space c d` | this line's problems |
| `Space c s` / `Space c S` | symbols in this file / in the project |
| `Space c i` | the language servers here |

Completion: `Enter` accepts, `Ctrl+N` / `Ctrl+P` choose, `Ctrl+Space`
opens it.

## Git (`Space g`)

| Key | Does |
|---|---|
| `Space g g` | LazyGit in a float |
| `Space g d` / `Space g q` | what changed / close it |
| `Space g h` / `Space g H` | this file's history / the project's |
| `]h` / `[h` | next / previous change |
| `Space g s` / `Space g r` | stage / undo this change |
| `Space g p` / `Space g b` | show this change / who wrote this line |

## Debug (`Space d`) and tests (`Space t`)

| Key | Does |
|---|---|
| `Space d b` / `Space d B` | breakpoint / with a condition |
| `Space d c` | start or continue |
| `Space d n` / `Space d i` / `Space d o` | step over / into / out |
| `Space d u` / `Space d e` | the debugger's panels / the value of this |
| `Space d t` | stop |
| `Space t t` / `Space t f` / `Space t a` | the test here / this file's / every test |
| `Space t d` | debug the test here |
| `Space t s` / `Space t o` | the tests' summary / output |

The debugger works for Rust, C, C++ and Zig (LLDB), Go (Delve) and Python
(debugpy, on every machine). A language's server and debugger come with it
from the Simurvan menu's Install section; `:checkhealth simurvan` says
what each language has here.

## Turn on or off (`Space u`)

| Key | Does |
|---|---|
| `Space u f` | format on save |
| `Space u w` / `Space u r` / `Space u s` | wrap / relative numbers / spelling |
| `Space u d` / `Space u h` | problems shown / inlay hints |
| `Space u t` | choose the desktop's theme (the whole desktop changes with it) |
