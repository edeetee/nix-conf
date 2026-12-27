# compact-bash-call

**Why:** pi renders the bash tool *call* (`$ <command>`) verbatim and never
truncates it, so a heredoc or multi-line commit message fills the screen even
when collapsed.

**What:** override the `bash` tool's `renderCall`: collapsed shows the first 4
lines, lines clipped to 160 chars; expanded (ctrl+o) shows the full command.
Execution and result rendering are the stock implementation.

**Tunables:** `MAX_LINES = 4`, `MAX_LINE_CHARS = 160` (constants in the pi file).

**Semantic part (portable):** keep shell command output small in the first
place — prefer `head`/`tail`, summaries, or write to a file and read selected
lines. Carried into MausBot as an `everyBotRules` instruction.

**Where applied:**
- pi: `home/pi-agent/extensions/compact-bash-call.ts`
- MausBot: `everyBotRules` (hosts/homeserver-edt/mausbot.nix seed + live config)
  — no UI row to shorten there; its own chat UI renders tool calls itself.
