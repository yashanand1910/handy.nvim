<p align="center">
  <img src="https://raw.githubusercontent.com/yashanand1910/handy/main/branding/icon.png" width="96" alt="Handy icon">
</p>

<h1 align="center">handy.nvim</h1>

<p align="center">A Cursor-style agent pane for Neovim, powered by Claude Code. Use it on its own, or keep the same chats going from your iPhone with the Handy app.</p>

Chat with an agent beside your code, send it a selection or your diagnostics, and review
its edits file by file. It's all Claude Code underneath, with your skills, hooks, MCP servers
and `CLAUDE.md`. The one difference from other AI plugins: sessions don't live in your editor.
A small local service, [agentd](https://github.com/yashanand1910/handy/tree/main/agentd), runs
each one in the background, so you can close nvim mid-task, reopen it, or open the same chat
from another machine, and it's still going.

You don't need the app or a phone. The [Handy app](#take-it-with-you-the-handy-app) is an
optional extra for when you step away.

![The chat pane beside your code: a session's replies, tool steps and status](assets/chat.png)

## What it does

- **A chat pane** beside your code: replies stream in as they're written, and a permission
  prompt opens a picker to answer it.
- **Every session on every machine** in one picker, newest first, with its status, model and age.
- **Ask about code:** send the visual selection, the current file or its diagnostics.
- **Review a turn's edits** file by file, and undo them.
- **Any model, mid-chat:** switch model and effort for the next turn; the history stays.
  Claude models work out of the box; GPT, Gemini and others through a model gateway.

## Take it with you: the Handy app

Step away from your desk and your iPhone becomes the remote for the same sessions: see what
each one is doing, approve commands and answer questions with a tap, and get a notification
or a Live Activity when one needs you. Back at a keyboard, **Jump in** opens the session's
tmux pane in Rootshell, with Neovim and handy.nvim already on that chat.

<p align="center">
  <a href="https://handy.yashanand.dev"><img src="https://raw.githubusercontent.com/yashanand1910/handy/main/docs/images/list.png" width="30%" alt="Every session on every machine"></a>
  <a href="https://handy.yashanand.dev"><img src="https://raw.githubusercontent.com/yashanand1910/handy/main/docs/images/asks.png" width="30%" alt="Answering a session's questions with a tap"></a>
  <a href="https://handy.yashanand.dev"><img src="https://raw.githubusercontent.com/yashanand1910/handy/main/docs/images/chat.png" width="30%" alt="A chat on the phone"></a>
</p>

<p align="center"><a href="https://handy.yashanand.dev"><img src="https://raw.githubusercontent.com/yashanand1910/handy/main/docs/images/jump-in.png" width="100%" alt="Jump in: from the phone to this same chat in tmux and Neovim"></a></p>

<p align="center"><a href="https://handy.yashanand.dev"><b>See Handy for iPhone and iPad</b></a> · free, App Store coming soon</p>

## Requirements

- Neovim 0.10 or newer, and `curl`
- [agentd](https://github.com/yashanand1910/handy/tree/main/agentd) on the machine, with
  [Claude Code](https://claude.com/claude-code) logged in
- Optional: [Telescope](https://github.com/nvim-telescope/telescope.nvim) for the pickers
  (otherwise `vim.ui.select`)

Install agentd (Linux; it installs itself as a user service):

```sh
curl -fsSL https://handy.yashanand.dev/install | sh
```

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
	"yashanand1910/handy.nvim",
	opts = { keys = true },
}
```

Or call it yourself: `require("handy").setup({ keys = true })`.

Then run `:checkhealth handy`. It checks agentd and lists anything left to set up (push
notifications, other machines, GitHub), each with the command that sets it up.

## Options

| Option | Default | |
| --- | --- | --- |
| `url` | `$HANDY_AGENTD`, else `http://127.0.0.1:7787` | This machine's agentd |
| `token_file` | `~/.config/agentd/token` | agentd's token |
| `keys` | `false` | Map the keys below |

Other machines are found through this machine's agentd (`/machines`): nothing to configure here.

## Commands

| Command | |
| --- | --- |
| `:Handy` | Open a new chat, or bring back the one you had; again: close it |
| `:Handy open <id> [machine]` | Open a session by id |
| `:Handy jump <id> [machine]` | Open a session, and quit Neovim when it closes (what the app's Jump in runs) |
| `:Handy new` | New chat where you're editing |
| `:Handy pick` | Every session on every machine |
| `:Handy model` / `:Handy effort` | Model and effort from the next turn |
| `:Handy actions` | The session's menu: answer, allow, resume after a limit, the queue, open or remove links, close |
| `:Handy usage` | Plan limits and tokens, over every machine |
| `:Handy stop` / `:Handy retry` | Stop the turn / resend what didn't arrive |
| `:Handy review` / `:Handy review session` / `:Handy undo` | Review the last turn's edits, or the whole session's / undo them |
| `:Handy close` | Close the pane; the session keeps running |

## Keys

With `keys = true`:

| Key | |
| --- | --- |
| `<leader>aa` | Show or hide the chat (new the first time); in visual mode, ask about the selection |
| `<leader>an` | New chat here; in visual mode, about the selection |
| `<leader>al` | Sessions on every machine |
| `<leader>am` / `<leader>ae` | Model / effort |
| `<leader>ab` / `<leader>ad` | Add this file / its diagnostics to the message |
| `<leader>ax` | Stop the turn |
| `<leader>ar` / `<leader>aR` | Review the last turn's / the session's edits |

The pane takes 40% of the screen (at least 60 columns while that leaves half for the code).
Under 100 columns, on a phone say, whichever of the pane and the code you're in gets the whole
width: move between them as between any two windows.

In the chat: `<C-s>` sends from any mode (`<CR>` too, from the input in normal mode), `<CR>` in the
chat or an empty input opens the session's menu (and unfolds steps), `<C-c>` stops, `<C-l>` zooms the pane,
`q` closes it. What you've typed and not sent is shared with the Handy app: carry on there, or
back here.

Full reference: `:help handy`.

## Compared with other plugins

[avante.nvim](https://github.com/yetone/avante.nvim) was the inspiration: I used it daily
before writing handy.nvim. [codecompanion.nvim](https://github.com/olimorris/codecompanion.nvim)
and [claudecode.nvim](https://github.com/coder/claudecode.nvim) are great too. Pick handy.nvim
if you want:

- **Sessions that outlive your editor.** They run in agentd, not inside nvim, so they keep
  going when you close it and you can reopen them from any machine.
- **Every session on every machine** in one picker, including ones started in a terminal.
- **Your phone as a remote**, with the [Handy app](https://handy.yashanand.dev).

If you want inline completions or one plugin that calls model APIs directly with no
background service, avante.nvim and codecompanion.nvim are the better fit.

## The Handy family

- **[Handy](https://handy.yashanand.dev)** for iPhone and iPad: every session at a glance,
  notifications when one needs you, Live Activities, and replies from the Lock Screen.
- **[agentd](https://github.com/yashanand1910/handy/tree/main/agentd)**: runs the sessions
  and serves them to the app and to handy.nvim.
- **handy.nvim**: this plugin.

## License

[AGPL-3.0](LICENSE). Contributions need the [CLA](CLA.md); the Handy name and icon aren't
covered by the licence ([TRADEMARK.md](TRADEMARK.md)).
