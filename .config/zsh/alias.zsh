# Better ls (eza required; fall back to plain ls if absent)
if (( $+commands[eza] )); then
  alias ls='eza --icons'
  alias ll='eza -lh --icons --git'       # Detailed Listing
  alias la='eza -lah --icons --git'     # Detailed Listing including hidden files
  alias tree='eza --tree --icons'       # Tree view

fi

# WSL-specific clipboard aliases & Windows interop
if is_wsl; then
  # Resolve Windows executables through wslpath so custom automount roots work
  # (the usual /mnt/c path is only the fallback).
  _win_exe() {
    local resolved
    resolved="$(wslpath -u "$1" 2>/dev/null)" || resolved=""
    printf '%s' "${resolved:-$2}"
  }
  WIN_CLIP="$(_win_exe 'C:\Windows\System32\clip.exe' /mnt/c/Windows/System32/clip.exe)"
  WIN_PS="$(_win_exe 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe)"
  WIN_EXPLORER="$(_win_exe 'C:\Windows\explorer.exe' /mnt/c/Windows/explorer.exe)"
  WIN_CMD="$(_win_exe 'C:\Windows\System32\cmd.exe' /mnt/c/Windows/System32/cmd.exe)"
  unfunction _win_exe

  pbcopy() { "$WIN_CLIP" "$@"; }
  # Paste from the Windows clipboard. A function (not an alias) keeps the
  # quoting sane: the PowerShell script is single-quoted so embedded double
  # quotes survive intact.
  pbpaste() {
    "$WIN_PS" -NoLogo -NoProfile -c \
      '$c=Get-Clipboard -Raw; if($null -ne $c){[Console]::Out.Write($c.ToString().Replace("`r",""))}'
  }

  # Windows interop helpers. appendWindowsPath=false (and the /mnt/* PATH
  # stripping above) means bare `explorer.exe`/`cmd.exe` are NOT on PATH, so
  # invoke them by absolute path. USERPROFILE is not propagated into WSL by
  # default either, so resolve it through cmd.exe.
  explorer() {
    local target="${1:-.}" win
    [[ -e "$target" ]] || { print -u2 "explorer: no such path: $target"; return 1; }
    win="$(wslpath -w "$target" 2>/dev/null || print -r -- "$target")"
    "$WIN_EXPLORER" "$win"
  }
  start() { "$WIN_CMD" /c start "" "$@"; }  # open files/URLs with the default Windows app
  winpath() { wslpath -w "$@"; }            # Linux path -> Windows path

  # Jump to the Windows user profile (e.g. C:\Users\name), optionally a subpath.
  cdwin() {
    local win dest
    win="$("$WIN_CMD" /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r')"
    [[ -n "$win" ]] || return 1
    dest="$(wslpath "$win")" || return 1
    [[ -n "${1:-}" ]] && dest="${dest%/}/$1"
    cd -- "$dest"
  }

  # Open files/URLs in the default Windows app. Prefer wsl-open (robust,
  # no curl validation) and fall back to wslview.
  if (( $+commands[wsl-open] )); then
    alias open='wsl-open'
  elif (( $+commands[wslview] )); then
    alias open='wslview'
  fi
fi

alias git_personal='git config user.email "s0nprem0@proton.me" && git config user.name "s0nprem0"'
alias git_academic='git config user.email "jaysonbulugagao@gmail.com" && git config user.name "202302986"'
