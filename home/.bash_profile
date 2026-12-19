export LANG=C.UTF-8
[ -f ~/.bashrc ] && . ~/.bashrc
if [ "$(tty)" = /dev/tty1 ] && [ -z "${TMUX:-}" ]; then
  setfont /usr/share/consolefonts/Uni2-Terminus20x10.psf.gz 2>/dev/null
  exec /usr/local/bin/claude-link
fi
