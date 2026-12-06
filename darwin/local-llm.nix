# A tiny local model for naming things (first use: herdr space/tab names).
#
# Not the homeserver endpoint in `modules/nixos/llama-cpp.nix`: that box sleeps and
# serves a 35B MoE for real work. This is a 1.7B GGUF on the Mac's GPU, called
# once per tab, with a ~2 s cold start and no daemon to keep alive.
#
# Metal is on by default for aarch64-darwin in nixpkgs' `llama-cpp`, so this needs
# no override. A 0.6B model was tried first and produced noise ("herdrenamescommon_");
# 1.7B at Q4_K_M names the task in a few words, which is the whole job.
#
# `llm-name` reads the first exchange of a session on stdin and prints one title
# line. Consumers must treat a missing binary or a non-zero exit as "no name" and
# fall back to their own heuristic — herdr's autoname does exactly that.
{ pkgs, ... }:
let
  llama = pkgs.llama-cpp;

  model = pkgs.fetchurl {
    url = "https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/main/Qwen3-1.7B-Q4_K_M.gguf";
    hash = "sha256-sTmUnFvXSTetjtjIzz2f+x6ZyGbIIyBNxCwNkfoYGJc=";
    name = "Qwen3-1.7B-Q4_K_M.gguf";
  };

  # One line, lowercase, no punctuation, 3-6 words. Few-shot beats instructions
  # alone at this size.
  systemPrompt = ''
    You name coding sessions. Given the first exchange of a session, reply with a
    3 to 6 word lowercase title, no punctuation, no quotes, nothing else.
    Examples:
    "fix the login redirect loop" -> fix login redirect loop
    "rename herdr spaces automatically" -> auto rename herdr spaces
    "add vaultwarden to the flake" -> add vaultwarden to flake
  '';

  llmName = pkgs.writeShellScriptBin "llm-name" ''
    set -eu
    # The prompt as one argument, or on stdin.
    if [ "$#" -gt 0 ]; then
      prompt="$1"
    else
      prompt="$(cat)"
    fi
    if [ -z "$prompt" ]; then
      exit 1
    fi
    # -st -cnv: one user turn, then exit. The reply is the last non-empty line
    # before the timing summary; the banner and prompt echo are above it.
    ${llama}/bin/llama-cli \
      -m ${model} \
      -st -cnv -n 24 --temp 0 \
      -rea off --reasoning-budget 0 \
      --simple-io --no-display-prompt \
      -sys ${pkgs.lib.escapeShellArg systemPrompt} \
      -p "$prompt" </dev/null 2>/dev/null \
      | sed -e '/^\[ Prompt/,$d' \
      | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' \
      | grep -v '^$' \
      | tail -1
  '';
in
{
  home.packages = [ llmName ];
}
