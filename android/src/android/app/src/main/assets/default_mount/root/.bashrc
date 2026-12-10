# Interactive bash configuration for the nanoMuse Ubuntu sandbox.
# Overlaid on every boot by the app (default_mount/root/.bashrc).
# Login shells reach the same settings through /etc/profile.d/minis.sh.

[ -f /etc/profile.d/minis.sh ] && . /etc/profile.d/minis.sh

# Common quality-of-life aliases.
alias ll='ls -alF'
alias la='ls -A'
alias l='ls -CF'
alias ..='cd ..'
alias ...='cd ../..'
