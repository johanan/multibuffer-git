# multibuffer-git

Review, edit and stage all your uncommitted git changes in one Neovim buffer, like Zed's project diff.

```
 5 changed since HEAD, 1 staged         │    ▾ [~] a.lua  +2  -2
 [~] M a.lua                       +2 -2│    local one = 1
 [ ] M b.txt                          -1│  1┆local uno = 1
 [x] A c.txt                          +1│  2 local two = 2
 [ ] ? d.txt  sub/                    +2│    ──────────────────────
 [ ] D gone.txt                         │  8 -- line 9
                                        │    -- line 10
                                        │  9 -- line 11
                                        │ 10┃-- added
```

The text is live. Edit it with normal Vim commands, and `:w` saves every changed file.

[quilt.nvim](https://github.com/rashedInt32/quilt.nvim) does the editing: it keeps the excerpts and the real files
in sync, and handles undo and LSP. This plugin adds the git view on top.

## Features

- Added lines in green, deleted lines inline in red, changed words brighter, all updated as you type
- One collapsible line per file, with its line counts and how much of it is staged
- Stage or unstage a chunk or a whole file
- A sidebar that lists every changed file
- Untracked files included

## Install

Needs git and Neovim 0.12 or newer. Only tested on 0.13.

This plugin wraps some of quilt's internal functions, so pin quilt to the version it was tested with.

```lua
-- vim.pack
vim.pack.add {
  { src = 'https://github.com/rashedInt32/quilt.nvim', version = '3911e48fa485d36451e75105fabc832c09d1e936' },
  'https://github.com/johanan/multibuffer-git',
}
vim.keymap.set('n', '<leader>gm', '<cmd>MultibufferGit<cr>', { desc = 'Git [M]ultibuffer' })
```

```lua
-- lazy.nvim
{
  'johanan/multibuffer-git',
  dependencies = { { 'rashedInt32/quilt.nvim', commit = '3911e48fa485d36451e75105fabc832c09d1e936' } },
  cmd = 'MultibufferGit',
  keys = { { '<leader>gm', '<cmd>MultibufferGit<cr>', desc = 'Git [M]ultibuffer' } },
}
```

## Use

`:MultibufferGit` shows every change since your last commit. `:MultibufferGit main` compares with another ref.
`:Quilt refresh` rereads everything.

### In the multibuffer

| Key | Action |
| --- | --- |
| `]c` / `[c` | next / previous chunk |
| `]]` / `[[` | next file / this file's name, then the previous file |
| `gs` | stage or unstage this chunk, or the whole file on its name |
| `<CR>` | open the real file here |
| `za` `zc` `zo` | toggle, collapse or open this file |
| `zM` / `zR` | collapse / open every file |
| `zd` | hide this excerpt, or the whole file on its name |
| `+` / `-` | more / less context |
| `gl` | toggle the sidebar |

quilt adds LSP keys such as `K`, `gd`, `grn` and `gra`.

### In the sidebar

| Key | Action |
| --- | --- |
| `<CR>` | go to this file |
| `s` or `gs` | stage or unstage this file |
| `q` | close the sidebar |

### Checkboxes

| Box | Meaning |
| --- | --- |
| `[ ]` | nothing staged |
| `[~]` | partly staged, or has unsaved edits |
| `[x]` | fully staged |
| `[!]` | merge conflict |

Staged chunks are dimmed. In the gutter, `┃` marks an unstaged added line and `┆` a staged one.

## Config

`setup` is optional. These are the defaults.

```lua
require('multibuffer-git').setup {
  sidebar = true, -- open the sidebar with the multibuffer
  min_columns = 100, -- but only when Neovim is at least this wide
  sidebar_key = 'gl', -- false for no key
}
```

Colors are mixed from your colorscheme's background. To change them, set any of these highlight groups:
`MultibufferGitAdd`, `MultibufferGitAddWord`, `MultibufferGitDelete`, `MultibufferGitDeleteWord` (each also with
`Staged` at the end), `MultibufferGitBar`, `MultibufferGitBarStaged`, `MultibufferGitHeader`, `MultibufferGitFile`,
`MultibufferGitDir`, `MultibufferGitDivider`, `MultibufferGitAdded` and `MultibufferGitRemoved`.

## Limits

- Git can only stage what is saved, so `:w` before `gs`.
- Deleted lines are virtual: you can't move onto, search or copy them. Press `gs` on the line below them.
- Changed lines that touch are one chunk.
- `gs` on the name of a partly staged file stages all of it.
- Deleted files appear only in the sidebar, and not at all when nothing else changed.
- A renamed file shows as entirely added.
- If you stage a change and then undo it in the file, no chunk is left to show, but the file stays `[~]`.
- More than 50 untracked files, and binary or large ones, are left out with a message.
- The repo needs at least one commit.

## Tests

```sh
nvim --headless -u NONE -i NONE -l tests/run.lua
```

They look for quilt.nvim where `vim.pack` installs it. Set `QUILT=/path/to/quilt.nvim` to use another copy.

## License

MIT
