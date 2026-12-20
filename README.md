<p align="center">
  <img src="https://raw.githubusercontent.com/yashanand1910/handy/main/branding/icon.png" width="96" alt="Handy icon">
</p>

<h1 align="center">handy.nvim</h1>

<p align="center">Chat with your coding agents beside your code. Walk away and keep them going from your iPhone with the Handy app, then jump straight back into the same chat.</p>

handy.nvim is the Neovim client of [Handy](https://handy.yashanand.dev). Sessions don't live
in your editor: [agentd](https://github.com/yashanand1910/handy/tree/main/agentd) runs each
one in the background on your machine, so you can close nvim, keep talking from another
machine's nvim or from the Handy app on your iPhone or iPad, and come back to the same chat.

![The chat pane beside your code: a session's replies, tool steps and status](assets/chat.png)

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

## What it does

- **A chat pane** beside your code: replies stream in as they're written, and a permission
  prompt opens a picker to answer it.
- **Every session on every machine** in one picker, newest first, with its status, model and age.
- **Ask about code:** send the visual selection, the current file or its diagnostics.
- **Review a turn's edits** file by file, and undo them.
- **Any model, mid-chat:** switch model and effort for the next turn; the history stays.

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
| `:Handy` | Open the chat (the last one, else pick one); again: close it |
| `:Handy open <id> [machine]` | Open a session by id |
| `:Handy new` | New chat where you're editing |
| `:Handy pick` | Every session on every machine |
| `:Handy model` / `:Handy effort` | Model and effort from the next turn |
| `:Handy stop` / `:Handy retry` | Stop the turn / resend what didn't arrive |
| `:Handy review` / `:Handy review session` / `:Handy undo` | Review the last turn's edits, or the whole session's / undo them |
| `:Handy close` | Close the pane; the session keeps running |

## Keys

With `keys = true`:

| Key | |
| --- | --- |
| `<leader>aa` | Open the chat; in visual mode, ask about the selection |
| `<leader>an` | New chat here; in visual mode, about the selection |
| `<leader>al` | Sessions on every machine |
| `<leader>am` / `<leader>ae` | Model / effort |
| `<leader>ab` / `<leader>ad` | Add this file / its diagnostics to the message |
| `<leader>ax` | Stop the turn |
| `<leader>ar` / `<leader>aR` | Review the last turn's / the session's edits |

In the chat: `<CR>` sends (`<C-s>` from insert mode), `<C-c>` stops, `<C-l>` zooms the pane,
`q` closes it.

Full reference: `:help handy`.

## The Handy family

- **[Handy](https://handy.yashanand.dev)** for iPhone and iPad: every session at a glance,
  notifications when one needs you, Live Activities, and replies from the Lock Screen.
- **[agentd](https://github.com/yashanand1910/handy/tree/main/agentd)**: runs the sessions
  and serves them to the app and to handy.nvim.
- **handy.nvim**: this plugin.

## License

[AGPL-3.0](LICENSE). Contributions need the [CLA](CLA.md); the Handy name and icon aren't
covered by the licence ([TRADEMARK.md](TRADEMARK.md)).
