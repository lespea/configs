#!/usr/bin/env python3

import argparse
import io
import json
import math
import os
import platform
import re
import subprocess
import sys
import time

GROUP_NAME = "cargo_pkgs"

only_pkgs = {}


def validate_pueue(recheck: bool = False):
    out = subprocess.check_output(["pueue", "status", "-g", "default"])

    if b"running" not in out:
        if recheck:
            raise RuntimeError("Pueue status couldn't be determined?")
        else:
            subprocess.check_call(["pueued", "-d"])
            validate_pueue(True)


def get_run_info() -> tuple[os._Environ, bool]:
    env = os.environ

    nix = is_nix()
    mold = nix

    if nix or is_dar():
        if nix:
            cflags = [
                "-march=native",
                "-mtune=native",
                "-fstack-clash-protection",
                "-fcf-protection",
            ]
        else:
            cflags = []

        cflags = cflags + [
            # "-O2",
            "-pipe",
            "-fno-plt",
            "-fexceptions",
            "-Wp,-D_FORTIFY_SOURCE=2",
            "-Wformat",
            "-Werror=format-security",
        ]

        env["CFLAGS"] = " ".join(cflags)
        env["CXXFLAGS"] = " ".join(cflags + ["-Wp,-D_GLIBCXX_ASSERTIONS"])
        env["RUSTFLAGS"] = "-C strip=symbols -C target-cpu=native"

        if nix:
            env["LDFLAGS"] = "-Wl,-O1,--sort-common,--as-needed,-z,relro,-z,now"
        else:
            env["LDFLAGS"] = "-pie"
            env["RUSTFLAGS"] += " -C link-arg=-fuse-ld=/opt/homebrew/bin/ld64.mold"

        env["LTOFLAGS"] = "-flto=auto"
        env["MAKEFLAGS"] = "-j20"

    # openssl-sys only supports OpenSSL 1.1/3.x; the system openssl is 4.x, so
    # build against the openssl-3 compat package when it's installed.
    if os.path.isdir("/usr/include/openssl-3"):
        env["OPENSSL_LIB_DIR"] = "/usr/lib/openssl-3"
        env["OPENSSL_INCLUDE_DIR"] = "/usr/include/openssl-3"

    return env, mold


def run_cmds(*cmds: list[str]):
    for cmd in cmds:
        subprocess.check_call(cmd)


def setup_groups():
    if GROUP_NAME.encode() in subprocess.check_output(["pueue", "group"]):
        run_cmds(
            ["pueue", "kill", "-g", GROUP_NAME],
            ["pueue", "clean", "-g", GROUP_NAME],
        )

        time.sleep(1)

        out = json.loads(
            subprocess.check_output(
                [
                    "pueue",
                    "status",
                    "-j",
                    "-g",
                    GROUP_NAME,
                ]
            )
        )["tasks"]

        for task_id in out:
            subprocess.check_call(["pueue", "remove", task_id])

        time.sleep(0.5)

        run_cmds(
            ["pueue", "kill", "-g", GROUP_NAME],
            ["pueue", "clean", "-g", GROUP_NAME],
            ["pueue", "group", "remove", GROUP_NAME],
        )

    # Set a min of 6 at-once (for now)
    cores = max(
        math.ceil((os.cpu_count() or 8) / 4),
        6,
    )

    run_cmds(
        ["pueue", "group", "add", GROUP_NAME],
        ["pueue", "parallel", "-g", GROUP_NAME, str(cores)],
    )


def wait_and_clean():
    run_cmds(
        ["pueue", "wait", "-g", GROUP_NAME],
        # ['pueue', 'clean', '-g', GROUP_NAME],
        # ['pueue', 'group', 'remove', GROUP_NAME],
    )


def install(args):
    limit = set()
    if args.missing:
        limit = find_installed(True)
        if len(limit) == 0:
            print("No outdated packages found")
            if args.packages is None:
                return
        else:
            print(f"Found {len(limit)} outdated packages: {', '.join(limit)}")

    if args.packages is not None:
        for pkgs in args.packages:
            for pkg in pkgs.split(","):
                limit.add(pkg.strip())

    pkgs = get_packages(limit)
    if len(pkgs) == 0:
        print("No packages to install")
        return

    env, is_mold = get_run_info()

    validate_pueue()
    setup_groups()
    for pkg in pkgs:
        if len(only_pkgs) == 0 or pkg.pkg in only_pkgs:
            runenv = env

            # Merge the envs if there are any
            if pkg.envs is not None or pkg.env_append is not None:
                runenv = env.copy()
                for k, v in (pkg.envs or {}).items():
                    runenv[k] = v
                for k, v in (pkg.env_append or {}).items():
                    runenv[k] = f"{runenv[k]} {v}" if runenv.get(k) else v

            subprocess.check_call(pkg.args(is_mold, args.force), env=runenv)
    wait_and_clean()


def find_installed(only_outdated: bool) -> set[str]:
    pkg = re.compile(r"""(?i)^(\S+)\s+v.*(yes|no)$""")
    pkgs = set()

    out = subprocess.check_output(["cargo", "install-update", "-al"]).decode()
    for line in io.StringIO(out):
        m = pkg.match(line)
        if m is not None:
            if only_outdated and m.group(2).lower() == "no":
                continue
            pkgs.add(m.group(1))

    return pkgs


def find_missing(_):
    pkgs = find_installed(False)

    missing = set()
    for pInfo in get_packages(set()):
        name = pInfo.pkg
        if name not in pkgs:
            missing.add(name)

    if len(missing) > 0:
        print("Missing the follow packages: " + ", ".join(missing))
    else:
        print("No missing packages found!")


def list_all_pkgs(_):
    for pInfo in sort_packages(get_packages(set())):
        print(pInfo)


def main():
    # Setup
    parser = argparse.ArgumentParser(
        prog="Cargo Packages", description="Installs our wanted rust applications"
    )
    sub = parser.add_subparsers(required=True)

    # Install
    inst = sub.add_parser(
        "install", description="Installs our wanted rust applications"
    )

    inst.add_argument(
        "-f", "--force", action="store_true", help="force install via cargo"
    )

    inst.add_argument(
        "-p", "--packages", action="append", help="install a specific package"
    )

    inst.add_argument(
        "-m",
        "--missing",
        action="store_true",
        help="include all outdated packages as reported by install-update; merged with -p",
    )

    inst.set_defaults(func=install)

    # Missing
    missing = sub.add_parser(
        "missing", description="Finds any cargo packages not managed by this helper"
    )
    missing.set_defaults(func=find_missing)

    # List
    list_pkgs = sub.add_parser("list", description="List all the packages + args")
    list_pkgs.set_defaults(func=list_all_pkgs)

    # Parse and run
    args = parser.parse_args(["install"] if len(sys.argv) == 1 else None)

    args.func(args)


class PkgInfo:
    def __init__(
        self,
        pkg: str,
        use_defaults: bool = True,
        nightly: bool = False,
        locked: bool = False,
        high_priority: bool = False,
        disabled: bool = False,
        features: list[str] | None = None,
        envs: dict[str, str] | None = None,
        env_append: dict[str, str] | None = None,
        extras: list[str] | None = None,
    ):
        self.pkg = pkg
        self.use_defaults = use_defaults
        self.high_priority = high_priority
        self.nightly = nightly
        self.locked = locked
        self.disabled = disabled

        self.envs = envs
        self.env_append = env_append
        self.extras = extras

        if features is None:
            self.features = []
        else:
            self.features = sorted(features)

    def __repr__(self):
        features = ""
        if len(self.features) > 0:
            features = f"; ({', '.join(self.features)})"

        extra = []

        if not self.use_defaults:
            extra.append("no_defaults")

        if self.high_priority:
            extra.append("high_priority")
        if self.nightly:
            extra.append("nightly")
        if self.locked:
            extra.append("locked")

        if self.extras:
            extra.extend(self.extras)

        extra_str = ""
        if len(extra) > 0:
            extra_str = f"; [{', '.join(extra)}]"

        return f"PkgInfo({self.pkg}{features}{extra_str})"

    def args(self, mold: bool, force: bool) -> list[str]:
        a = [
            "pueue",
            "add",
            "--group",
            GROUP_NAME,
            "--label",
            self.pkg,
        ]

        if mold:
            a.extend(("mold", "--run"))

        a.append("cargo")
        if self.nightly:
            a.append("+nightly")
        a.extend(("install", self.pkg))

        if not self.use_defaults:
            a.append("--no-default-features")

        if len(self.features) > 0:
            a.append("--features")
            a.append(",".join(self.features))

        if self.locked:
            a.append("--locked")

        if force:
            a.append("--force")

        if self.extras:
            a.extend(self.extras)

        return a


def sort_packages(pkgs: list[PkgInfo]) -> list[PkgInfo]:
    return sorted(
        [p for p in pkgs if not p.disabled], key=lambda x: (not x.high_priority, x.pkg)
    )


def get_packages(limit: set[str]) -> list[PkgInfo]:
    want = [
        PkgInfo("b3sum"),
        PkgInfo("bacon"),
        PkgInfo("bat"),
        PkgInfo("bingrep"),
        PkgInfo("blake2_bin"),
        PkgInfo("broot"),
        PkgInfo("cargo-audit"),
        PkgInfo("cargo-cache"),
        PkgInfo("cargo-edit"),
        PkgInfo("cargo-geiger"),
        PkgInfo("cargo-generate"),
        PkgInfo("cargo-nextest", locked=True),
        PkgInfo("cargo-outdated"),
        PkgInfo("cargo-show-asm"),
        PkgInfo("cargo-update"),
        PkgInfo("cargo-zigbuild"),
        PkgInfo("csview"),
        PkgInfo("difftastic"),
        PkgInfo("dprint"),
        PkgInfo("du-dust"),
        PkgInfo("eza", locked=True),
        PkgInfo("fd-find"),
        PkgInfo("fse_dump"),
        PkgInfo("git-delta"),
        PkgInfo("gitoxide"),
        PkgInfo("gping"),
        PkgInfo("hexyl"),
        # bundled oniguruma (onig_sys) uses pre-C23 `int (*)()` fn pointers; GCC 15+ defaults to C23
        PkgInfo("ht", env_append={"CFLAGS": "-std=gnu17"}),
        PkgInfo("hyperfine"),
        # crates.io 1.2.0's bundled Cargo.lock pins time 0.3.23, which no longer compiles
        # (cargo install honors it); upstream HEAD has a fresh lock
        PkgInfo(
            "igrep",
            env_append={"CFLAGS": "-std=gnu17"},
            extras=["--git", "https://github.com/konradsz/igrep"],
        ),
        PkgInfo("ink-md"),
        PkgInfo("jsonxf"),
        PkgInfo("just"),
        PkgInfo("just-lsp"),
        PkgInfo("kondo"),
        PkgInfo("lscolors", features=["crossterm", "nu-ansi-term"]),
        PkgInfo("mdcat", locked=True),
        PkgInfo("miniserve"),
        PkgInfo("nickel-lang-cli", high_priority=True),
        PkgInfo("nickel-lang-lsp", high_priority=True),
        PkgInfo("onefetch"),
        # rustc 1.100 LLVM "Cannot select: sign_extend v16i32" in libbz2_rs_sys with AVX-512
        PkgInfo("ouch", env_append={"RUSTFLAGS": "-C target-feature=-avx512f"}),
        PkgInfo("procs"),
        PkgInfo("ptail"),
        PkgInfo("ripgrep", features=["pcre2"], extras=["--profile", "release-lto"]),
        PkgInfo("ripgrep_all"),
        PkgInfo("sd"),
        PkgInfo("simple-http-server"),
        PkgInfo("smartedit-cli"),
        PkgInfo("splog"),
        PkgInfo("stylua"),
        PkgInfo("tailspin"),
        PkgInfo("tokei", features=["all"]),
        PkgInfo("trippy"),
        PkgInfo("viu"),
        PkgInfo("vivid"),
        PkgInfo("watchexec-cli"),
        PkgInfo("zoxide"),
    ]

    nix_pkgs = [
        PkgInfo(
            "atuin", use_defaults=False, features=["client", "daemon"], locked=True
        ),
        PkgInfo("bandwhich"),
        PkgInfo("bottom"),
        PkgInfo("cargo-xwin"),
        PkgInfo("gitui", locked=True),
        PkgInfo("jless"),
        # PkgInfo(
        #     "mise",
        #     high_priority=True,
        #     locked=True,
        #     use_defaults=False,
        #     features=[
        #         "rustls-native-roots",
        #         "self_update",
        #         "vfox/vendored-lua",
        #     ],
        #     # extras=["--profile", "serious"],
        # ),
        PkgInfo("skim", disabled=True, use_defaults=False, features=["cli"]),
        PkgInfo("systemd-lsp"),
        # PkgInfo("topgrade", high_priority=True),
        PkgInfo("usage-cli"),
        PkgInfo("wasm-pack"),
        PkgInfo("xcp"),
    ]

    win_pkgs = [
        # PkgInfo("czkawka_cli", high_priority=True),
        PkgInfo("nu", locked=True),
        PkgInfo("pueue"),
        PkgInfo("starship", high_priority=True),
    ]

    gui_pkgs = [
        # PkgInfo("czkawka_gui", high_priority=True),
    ]

    server_pkgs = [
        # PkgInfo("czkawka_cli", high_priority=True),
    ]

    uutils_feats = [
        "default",
        "feat_Tier1",
    ]

    if is_nix():
        uutils_feats.extend(["feat_systemd_logind", "unix"])
        want.extend(nix_pkgs)

        sess = os.getenv("XDG_SESSION_TYPE")
        if sess is None or sess != "wayland":
            want.extend(server_pkgs)
        else:
            want.extend(gui_pkgs)

    elif is_dar():
        uutils_feats.append("unix")
        want.extend(nix_pkgs)
        want.extend(gui_pkgs)

    elif is_win():
        uutils_feats.append("windows")
        want.extend(win_pkgs)

    else:
        raise RuntimeError("Weird platform? " + platform.system())

    want.append(
        PkgInfo(
            "coreutils",
            high_priority=True,
            features=uutils_feats,
            envs={
                "PROJECT_NAME_FOR_VERSION_STRING": "coreurilts-local",
            },
        )
    )

    if len(limit) > 0:
        want = [x for x in want if x.pkg in limit]

    return sort_packages(want)


def is_win():
    return platform.system() == "Windows"


def is_dar():
    return platform.system() == "Darwin"


def is_nix():
    return platform.system() == "Linux"


if __name__ == "__main__":
    main()
