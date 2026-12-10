# MinisApp shell configuration
# Loaded by /etc/profile via the profile.d mechanism (login shells only).
# Ubuntu: /bin/sh is dash, bash is installed alongside. Keep this file
# POSIX so both dash and bash can source it.

# Prompt parity with iOS — `root@minis:/var/minis#`. The literal "minis"
# keeps the prompt stable regardless of /etc/hostname. Bash understands
# \u and \w; dash expands PS1 via substitution, so render ~ for $HOME.
if [ -n "${BASH_VERSION:-}" ]; then
  export PS1='\u@minis:\w\$ '
else
  export PS1='root@minis:$(case "$PWD" in "$HOME") echo "~";; "$HOME"/*) echo "~${PWD#$HOME}";; *) echo "$PWD";; esac)$ '
fi

# Command history (bash reads HISTFILE; dash uses it too when built
# with line editing). Interactive bash also sources ~/.bashrc, which
# sources this file, so the settings apply outside login shells too.
export HISTFILE="$HOME/.bash_history"
export HISTSIZE=1000

# Default pager — less is installed in the Ubuntu rootfs; keep explicit
# for scripts that probe $PAGER.
export PAGER=less

# URL interception: $BROWSER is also seeded directly into every process
# envp via PRootKernel.customEnvironment so non-login shells (which never
# source profile.d) still see it. The xdg-open / sensible-browser /
# www-browser / x-www-browser / gnome-open / kde-open wrappers live as
# real files in default_mount/usr/local/bin/ and are overlaid on every
# boot.
export BROWSER=/usr/local/bin/minis-open

# PRoot's link2symlink extension creates .l2s.* sentinel files alongside
# every hardlinked file. uv's default `hardlink` mode tries to re-link these
# sentinels when populating site-packages, which PRoot rejects with EPERM.
# Force uv to symlink package files instead — the sentinels are then never
# touched as link sources. Reported as openminis/openminis#7.
export UV_LINK_MODE=symlink
