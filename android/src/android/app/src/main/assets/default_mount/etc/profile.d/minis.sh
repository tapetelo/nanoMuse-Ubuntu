# MinisApp shell configuration
# Loaded by /etc/profile via the profile.d mechanism (login shells only).

# T294: prompt parity with iOS — `root@minis:/var/minis#`. iOS bakes the
# literal "minis" into PS1 (deps/prepare_alpine_rootfs.sh) rather than
# relying on \h, so the prompt is stable regardless of what /etc/hostname
# happens to contain. We do the same on Android so a fresh install
# matches without needing a rootfs rebuild.
# Ubuntu fork: /bin/sh is dash, which does not expand \u/\w in PS1; bash does.
# dash does expand PS1 with parameter/command substitution, so render the
# working directory with a command substitution (~ for $HOME) instead of
# the literal \w that v1 showed on the phone (root@minis:\w$).
if [ -n "${BASH_VERSION:-}" ]; then
  export PS1='\u@minis:\w\$ '
else
  export PS1='root@minis:$(case "$PWD" in "$HOME") echo "~";; "$HOME"/*) echo "~${PWD#$HOME}";; *) echo "$PWD";; esac)$ '
fi

# Enable bash command history with arrow keys
export HISTFILE="$HOME/.bash_history"
export HISTSIZE=1000

# Ubuntu login shell is bash; interactive bash reads ~/.bashrc and /etc/bash.bashrc.

# Default pager — less is preinstalled in this Ubuntu rootfs; keep explicit for scripts
# that probe $PAGER.
export PAGER=less

# URL interception: $BROWSER is also seeded directly into every process
# envp via PRootKernel.customEnvironment so non-login shells (which never
# source profile.d) still see it. The xdg-open / sensible-browser /
# www-browser / x-www-browser / gnome-open / kde-open wrappers live as
# real files in default_mount/usr/local/bin/ and are overlaid on every
# boot.
export BROWSER=/usr/local/bin/minis-open

# T222: PRoot's link2symlink extension creates .l2s.* sentinel files alongside
# every hardlinked file. uv's default `hardlink` mode tries to re-link these
# sentinels when populating site-packages, which PRoot rejects with EPERM.
# Force uv to symlink package files instead — the sentinels are then never
# touched as link sources. Reported as openminis/openminis#7.
export UV_LINK_MODE=symlink
