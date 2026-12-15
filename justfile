# Helpers for this configs repo; run `just` to list them.

set shell := ["bash", "-euo", "pipefail", "-c"]

fish_dir := justfile_directory() / ".configs/fish"
# Written into every generated file so `_fish-clean` can find them (and only them)
fish_cache_marker := "just-fish-cache-generated"

[private]
default:
    @just --list

# Symlink dotfiles and ~/.config dirs into this repo
links:
    ./setup_links.sh

# One-time fish setup: universal env vars, aliases (written to functions/), paths; rerun after editing setup.fish
fish-setup:
    fish {{ quote(fish_dir / "setup.fish") }}

# Remove leftovers from things we've retired (submodule, venvs, old functions/env vars, unused mise tools); safe to rerun
clean:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{ quote(justfile_directory()) }}
    cleaned=0
    note() { echo "removed: $*"; cleaned=1; }

    # base16-shell submodule: index entry, .gitmodules, .git/config, and the cloned module dir
    if [[ $(git ls-files --stage -- base16) == 160000* ]]; then
        git rm -qf base16
        note "base16 submodule from the index"
    fi
    if [[ -f .gitmodules ]] && git config -f .gitmodules --get submodule.base16.path >/dev/null; then
        git config -f .gitmodules --remove-section submodule.base16
        if [[ -z $(git config -f .gitmodules --get-regexp '^submodule\..*\.path$' || true) ]]; then
            git rm -qf --ignore-unmatch .gitmodules
            rm -f .gitmodules
            note ".gitmodules (no submodules left)"
        else
            git add .gitmodules
            note "base16 entry from .gitmodules"
        fi
    fi
    if git config --get submodule.base16.url >/dev/null; then
        git config --remove-section submodule.base16
        note "submodule.base16 from .git/config"
    fi
    module_dir=$(git rev-parse --git-path modules/base16)
    if [[ -d $module_dir ]]; then
        rm -rf "$module_dir"
        note "$module_dir"
    fi
    if [[ -e base16 ]] && ! git ls-files --error-unmatch base16 >/dev/null 2>&1; then
        rm -rf base16
        note "base16 working directory"
    fi

    # nvim python/node provider venv (the providers are disabled now)
    venv_dir="${XDG_CACHE_HOME:-$HOME/.cache}/nvim_venvs"
    if [[ -d $venv_dir ]]; then
        rm -rf "$venv_dir"
        note "$venv_dir"
    fi

    # ~/.config links (from setup_links.sh) to config dirs we've removed; only dangling links, never real dirs
    for name in ashell mako; do
        link="${XDG_CONFIG_HOME:-$HOME/.config}/$name"
        if [[ -L $link && ! -e $link ]]; then
            rm "$link"
            note "dangling link $link"
        fi
    done

    # fish functions we no longer define (generated or hand-written; they linger on machines that had them)
    for name in gcola normpkgs oplogs pdump setupv synpip synpipf synpipr whosts; do
        file={{ quote(fish_dir) }}/functions/$name.fish
        if [[ -e $file || -L $file ]]; then
            rm -f "$file"
            note "function $name"
        fi
    done

    # fish universal variables we no longer set (LC_ALL was replaced by LANG)
    if command -v fish >/dev/null; then
        for var in nvim_venvs LC_ALL; do
            if fish -c "set -qU $var"; then
                fish -c "set -Ue $var"
                note "universal variable \$$var"
            fi
        done
    fi

    # mise: versions and tools (black, isort, pypi:ruff, ...) no longer referenced by any tracked config
    if command -v mise >/dev/null; then
        mise prune
    fi

    if [[ $cleaned == 0 ]]; then echo "nothing else to clean"; fi

# Cache the fish init scripts and completions so shell startup doesn't regenerate them; rerun after upgrading a tool
fish-cache: _fish-clean _fish-generate

# Delete previously generated files so tools removed from the list below don't leave stale ones behind
# (rg, not fd: fd matches names and the completions have to keep their `<tool>.fish` names; --no-ignore since both dirs are gitignored)
[private]
@_fish-clean:
    { rg --files-with-matches --null --no-ignore --fixed-strings {{ quote(fish_cache_marker) }} {{ quote(fish_dir / "conf.d") }} {{ quote(fish_dir / "completions") }} || true; } | xargs -0 rm -fv

# mise: run as if from a shell without mise active, otherwise it emits a "deactivate" preamble that bakes in the current PATH
# fnox, gh: run via `mise x` so a shell whose PATH predates an upgrade still finds the current install
# fnox: its absolute (versioned) path becomes `command fnox` so upgrades don't break the cache; hook-env reads
# FNOX_SHELL_OUTPUT at runtime, so it is patched into the cached script instead of set globally
[parallel]
[private]
_fish-generate: (_init "10" "mise" "env -u __MISE_DIFF -u __MISE_SESSION -u __MISE_ENV_CACHE_KEY PATH=\"${__MISE_ORIG_PATH:-$PATH}\" \"$(command -v mise)\" activate fish") (_init "20" "fnox" "mise x -- fnox activate fish | sd \"(command )?'?/[^ ()']*/fnox'? \" 'command fnox ' | sd 'command fnox hook-env' 'FNOX_SHELL_OUTPUT=none command fnox hook-env' | sd '(?m)^__fnox_env_eval$' ''") (_init "20" "atuin" "atuin init fish --disable-up-arrow") (_init "20" "zoxide" "zoxide init fish") _fish-completions && _os-cache

# One line per tool: `comp <bin> <command that prints its fish completions>`; generated in parallel
[private]
_fish-completions:
    #!/usr/bin/env bash
    set -euo pipefail
    pids=()
    comp() { {{ quote(just_executable()) }} --justfile {{ quote(justfile()) }} _completion "$1" "$2" & pids+=($!); }

    comp bat   "bat --completion fish"
    comp fnox  "mise x -- fnox completion fish"
    comp gh    "mise x gh -- gh completion -s fish"
    comp ink   "ink completions fish"
    comp just  "just --completions fish"
    comp mise  "mise completion fish"
    comp rg    "rg --generate complete-fish"
    comp tombi "tombi completion fish"
    comp dayton "dayton update --completions fish"

    status=0
    for pid in "${pids[@]}"; do wait "$pid" || status=1; done
    exit $status

# macOS only: brew's env has to land before the other init scripts, which expect brew-installed tools on PATH
[macos]
[private]
_os-cache: (_gen fish_dir / "conf.d/00-brew.fish" "/opt/homebrew/bin/brew" "interactive" "/opt/homebrew/bin/brew shellenv fish")

[linux]
[private]
_os-cache:

# `order` prefixes the file name since conf.d loads alphabetically (mise before the tools it installs)
[private]
_init order bin cmd: (_gen fish_dir / "conf.d" / order + "-" + bin + ".fish" bin "interactive" cmd)

[private]
_completion bin cmd: (_gen fish_dir / "completions" / bin + ".fish" bin "plain" cmd)

# Run `cmd` into `dest` via a temp file so a failing generator never leaves a truncated script; skips missing tools
# (`mise which` covers mise tools whose PATH entry went stale after an upgrade)
[private]
_gen dest bin kind cmd:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v {{ bin }} >/dev/null || mise which {{ bin }} >/dev/null 2>&1 || { echo "skip {{ bin }}: not installed"; exit 0; }
    mkdir -p {{ quote(parent_directory(dest)) }}
    tmp={{ quote(dest + ".tmp") }}
    trap 'rm -f "$tmp"' EXIT
    {
        if [[ {{ kind }} == interactive ]]; then echo 'status is-interactive; or return'; fi
        echo '# {{ fish_cache_marker }}: do not edit; regenerate with `just fish-cache`'
        {{ cmd }}
    } > "$tmp"
    mv "$tmp" {{ quote(dest) }}
    echo "wrote {{ dest }}"

# Only touches token-contrib/, so review with `git diff` and then run `just token-apply`
# Mirror the token colorscheme's generated contrib/ into token-contrib/ (TOKEN_DIR overrides the ~/opt/token checkout)
sync-token:
    #!/usr/bin/env bash
    set -euo pipefail
    src="${TOKEN_DIR:-$HOME/opt/token}/contrib"
    [[ -d $src ]] || { echo "no token contrib dir at $src (set TOKEN_DIR)" >&2; exit 1; }
    rsync -a --delete --itemize-changes "$src/" {{ quote(justfile_directory() / "token-contrib/") }}

# bat and ghostty read token-contrib/ directly (symlinks), but lazygit, ripgrep, and delta (~/.gitconfig, since
# sandboxes may not be able to read this repo) get the colors merged inline, bat needs its cache rebuilt, and fish's
# colors are universal vars
# Bring this machine's themes in line with token-contrib/ (run after `just sync-token` or a pull)
token-apply:
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{ quote(justfile_directory()) }}
    name=token-meridian-dark

    SRC="token-contrib/lazygit/$name.yml" yq -i '.gui.theme = load(strenv(SRC)).gui.theme' .configs/lazygit/config.yml
    echo "merged $name into .configs/lazygit/config.yml"
    # Strip trailing blank lines so the rewrite doesn't grow a gap on every run
    trim() { cat -s | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; }
    tmp=$(mktemp)
    trap 'rm -f "$tmp"' EXIT
    { rg -v '^--colors=' .ripgreprc | trim; echo; rg -v '^#' "token-contrib/ripgrep/$name.ripgreprc" | trim; } > "$tmp"
    cat "$tmp" > .ripgreprc
    echo "merged $name into .ripgreprc"

    uv run setup_git.py --theme "$name" --theme-only >/dev/null
    echo "inlined $name into the global gitconfig"

    if command -v bat >/dev/null; then bat cache --build >/dev/null && echo "rebuilt bat cache"; fi
    if command -v fish >/dev/null; then fish .configs/fish/theme.fish && echo "set fish universal colors"; fi

# Apply global git settings (`just git --help` for options)
[positional-arguments]
git *args:
    uv run setup_git.py "$@"

# Manage cargo-installed tools through pueue: install [-m|-p PKG|-f], missing, list
[positional-arguments]
cargo *args:
    uv run cpkgs.py "$@"

# Format everything dprint knows about (dprint.jsonc: json/yaml natively; lua, fish, sh, toml, py via their own formatters)
fmt:
    dprint fmt

# Lint (shellcheck, ruff, ty, fish syntax, LuaLS for the Hyprland and nvim configs, systemd units) and check that everything is formatted
lint: _lint-systemd _lint-nvim
    shellcheck *.sh .configs/hypr/session.sh
    ruff check --quiet
    ty check --quiet
    git ls-files -z "*.fish" | xargs -0 -n1 fish --no-execute
    just _luals .configs/hypr
    dprint check

# LuaLS over the nvim config, set up the way lazydev does it in the editor (nvim's runtime plus each plugin's lua/ dir,
# strict require paths); generated rather than a committed .luarc.json, which lazydev warns breaks it
[private]
_lint-nvim:
    #!/usr/bin/env bash
    set -euo pipefail
    shopt -s nullglob
    lazy="${XDG_DATA_HOME:-$HOME/.local/share}/nvim/lazy"
    if [[ ! -d $lazy ]]; then echo "skip nvim LuaLS: plugins aren't installed ($lazy)"; exit 0; fi
    runtime=$(nvim --clean --headless -c 'lua io.stdout:write(vim.env.VIMRUNTIME)' -c q)
    cfg="${TMPDIR:-/tmp}/luals-lint/nvim-luarc.json"
    mkdir -p "$(dirname "$cfg")"
    printf '%s\n' "$runtime/lua" "$lazy"/*/lua | jq -R . | jq -s '{
        "runtime.version": "LuaJIT",
        "runtime.pathStrict": true,
        "workspace.library": .,
        "workspace.checkThirdParty": false
    }' > "$cfg"
    just _luals nvim "$cfg"

# Run LuaLS's checker over `dir` (with an optional config file) and print any problems from its JSON report
[private]
_luals dir config="":
    #!/usr/bin/env bash
    set -euo pipefail
    out="${TMPDIR:-/tmp}/luals-lint"
    report="$out/$(basename {{ quote(dir) }}).json"
    mkdir -p "$out"
    rm -f "$report"
    if ! lua-language-server --check={{ quote(dir) }} --checklevel=Warning {{ if config == "" { "" } else { "--configpath=" + quote(config) } }} \
        --logpath="$out" --check_format=json --check_out_path="$report" >/dev/null; then
        jq -r 'to_entries[] | .key as $f | .value[] | "\($f | sub("^file://"; "")):\(.range.start.line + 1): \(.code): \(.message | split("\n")[0])"' "$report"
        exit 1
    fi

# systemd-analyze only warns about bad keys/values, so any output fails; masked units (symlinks to /dev/null) and
# programs not installed on this machine are expected and filtered out
[linux]
[private]
_lint-systemd:
    #!/usr/bin/env bash
    set -euo pipefail
    out=$(git ls-files -z '.configs/systemd/*.service' '.configs/systemd/*.socket' '.configs/systemd/*.timer' '.configs/systemd/*.path' \
        | xargs -0 -n1 systemd-analyze --user verify 2>&1 \
        | grep -vE ' is masked\.$|Command .* is not executable: No such file or directory$' || true)
    if [[ -n $out ]]; then echo "$out"; exit 1; fi

[macos]
[private]
_lint-systemd:
