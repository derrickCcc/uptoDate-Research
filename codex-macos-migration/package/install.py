#!/usr/bin/env python3
"""Install the sanitized Codex capability bundle on macOS."""

from __future__ import annotations

import argparse
import hashlib
import os
import platform
import re
import shutil
import sys
import tomllib
from datetime import datetime
from pathlib import Path


ROOT = Path(__file__).resolve().parent
PAYLOAD = ROOT / "payload"
MANAGED_ROOT_KEYS = {"model_provider", "model", "model_reasoning_effort", "disable_response_storage"}
MANAGED_SECTIONS = {
    "model_providers.custom",
    "mcp_servers.chat2excel",
    "desktop",
    'plugins."browser@openai-bundled"',
    'plugins."chrome@openai-bundled"',
    'plugins."computer-use@openai-bundled"',
    'plugins."visualize@openai-bundled"',
    "features",
}
SHARED_AGENT_SKILLS = ("frontend-skill", "imagegen", "jupyter-notebook", "pptx", "xlsx")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Install the sanitized Codex migration package on macOS.")
    parser.add_argument("--project-root", required=True, type=Path, help="Path to the migrated project")
    parser.add_argument("--home", type=Path, default=Path.home(), help=argparse.SUPPRESS)
    parser.add_argument("--dry-run", action="store_true", help="Print planned changes without writing files")
    return parser.parse_args()


def split_toml(text: str) -> tuple[list[str], list[tuple[str, list[str]]]]:
    root: list[str] = []
    sections: list[tuple[str, list[str]]] = []
    current_name: str | None = None
    current_lines: list[str] = []
    for line in text.splitlines():
        match = re.match(r"^\s*\[([^]]+)]\s*$", line)
        if match:
            if current_name is None:
                root.extend(current_lines)
            else:
                sections.append((current_name, current_lines))
            current_name = match.group(1)
            current_lines = [line]
        else:
            current_lines.append(line)
    if current_name is None:
        root.extend(current_lines)
    else:
        sections.append((current_name, current_lines))
    return root, sections


def merge_config(existing: str, portable: str) -> str:
    existing_root, existing_sections = split_toml(existing)
    portable_root, portable_sections = split_toml(portable)

    kept_root = []
    for line in existing_root:
        match = re.match(r"^\s*([A-Za-z0-9_.-]+)\s*=", line)
        if not match or match.group(1) not in MANAGED_ROOT_KEYS:
            kept_root.append(line)

    portable_by_name = {name: list(lines) for name, lines in portable_sections}
    for name, lines in existing_sections:
        if name not in MANAGED_SECTIONS or name not in portable_by_name:
            continue
        managed_keys = {
            match.group(1)
            for line in portable_by_name[name][1:]
            if (match := re.match(r"^\s*([A-Za-z0-9_.-]+)\s*=", line))
        }
        unknown_lines = []
        for line in lines[1:]:
            match = re.match(r"^\s*([A-Za-z0-9_.-]+)\s*=", line)
            if match and match.group(1) in managed_keys:
                continue
            if line.strip():
                unknown_lines.append(line)
        portable_by_name[name].extend(unknown_lines)

    kept_sections = [(name, lines) for name, lines in existing_sections if name not in MANAGED_SECTIONS]
    chunks = ["\n".join(kept_root).strip(), "\n".join(portable_root).strip()]
    chunks.extend("\n".join(portable_by_name[name]).strip() for name, _ in portable_sections)
    chunks.extend("\n".join(lines).strip() for _, lines in kept_sections)
    merged = "\n\n".join(chunk for chunk in chunks if chunk) + "\n"
    tomllib.loads(merged)
    return merged


class Installer:
    def __init__(self, home: Path, project_root: Path, dry_run: bool) -> None:
        self.home = home.expanduser().resolve()
        self.project_root = project_root.expanduser().resolve()
        self.dry_run = dry_run
        stamp = datetime.now().strftime("%Y%m%d-%H%M%S-%f")
        self.backup_root = self.home / ".codex-migration-backups" / stamp

    def log(self, message: str) -> None:
        prefix = "[DRY RUN] " if self.dry_run else ""
        print(prefix + message)

    def validate(self) -> None:
        if platform.system() != "Darwin" and os.environ.get("CODEX_MIGRATION_ALLOW_NON_MACOS") != "1":
            raise SystemExit("此安装器仅支持 macOS。")
        if sys.version_info < (3, 11):
            raise SystemExit("需要 Python 3.11 或更高版本。")
        if platform.system() == "Darwin":
            app_installed = (Path("/Applications/Codex.app").exists() or (self.home / "Applications" / "Codex.app").exists())
            if not app_installed and shutil.which("codex") is None:
                raise SystemExit("未检测到 Codex。请先安装并使用目标账号登录一次。")
        if not self.project_root.is_dir():
            raise SystemExit(f"项目目录不存在：{self.project_root}")
        required = [PAYLOAD / "global", PAYLOAD / "project-addon", PAYLOAD / "config.portable.toml"]
        missing = [str(path) for path in required if not path.exists()]
        if missing:
            raise SystemExit("迁移包不完整：" + ", ".join(missing))

    def backup(self, target: Path) -> None:
        if not target.exists() and not target.is_symlink():
            return
        relative = Path("home") / target.relative_to(self.home) if target.is_relative_to(self.home) else Path("project") / target.relative_to(self.project_root)
        destination = self.backup_root / relative
        self.log(f"备份 {target} -> {destination}")
        if self.dry_run:
            return
        destination.parent.mkdir(parents=True, exist_ok=True)
        if target.is_dir() and not target.is_symlink():
            shutil.make_archive(str(destination), "zip", root_dir=target.parent, base_dir=target.name)
        elif target.is_symlink():
            destination.with_suffix(destination.suffix + ".symlink.txt").write_text(os.readlink(target), encoding="utf-8")
        else:
            shutil.copy2(target, destination)

    def copy_tree(self, source: Path, target: Path) -> None:
        self.log(f"安装 {target}")
        if self.dry_run:
            return
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(source, target, dirs_exist_ok=True, symlinks=False)

    def copy_file(self, source: Path, target: Path) -> None:
        self.log(f"安装 {target}")
        if self.dry_run:
            return
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)

    def link(self, target: Path, link: Path) -> None:
        self.log(f"链接 {link} -> {target}")
        if self.dry_run:
            return
        link.parent.mkdir(parents=True, exist_ok=True)
        if link.is_symlink() or link.is_file():
            link.unlink()
        elif link.is_dir():
            shutil.rmtree(link)
        try:
            link.symlink_to(target, target_is_directory=True)
        except OSError:
            if platform.system() == "Darwin" or os.environ.get("CODEX_MIGRATION_ALLOW_NON_MACOS") != "1":
                raise
            shutil.copytree(target, link)

    def install_config(self) -> None:
        target = self.home / ".codex" / "config.toml"
        existing = target.read_text(encoding="utf-8") if target.exists() else ""
        portable = (PAYLOAD / "config.portable.toml").read_text(encoding="utf-8")
        merged = merge_config(existing, portable)
        self.log(f"合并 {target}")
        if not self.dry_run:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(merged, encoding="utf-8", newline="\n")

    def write_manifest(self) -> None:
        target = self.home / ".codex" / "migration-manifest.sha256"
        roots = [self.home / ".codex" / "AGENTS.md", self.home / ".codex" / "config.toml", self.home / ".codex" / "skills", self.home / ".agents" / "skills", self.project_root / ".codex", self.project_root / ".agents"]
        rows = []
        for root in roots:
            paths = [root] if root.is_file() else sorted(path for path in root.rglob("*") if path.is_file() and not path.is_symlink()) if root.exists() else []
            for path in paths:
                digest = hashlib.sha256(path.read_bytes()).hexdigest()
                rows.append(f"{digest}  {path}")
        self.log(f"写入校验清单 {target}")
        if not self.dry_run:
            target.write_text("\n".join(rows) + "\n", encoding="utf-8", newline="\n")

    def run(self) -> None:
        self.validate()
        affected = [self.home / ".codex" / "AGENTS.md", self.home / ".codex" / "config.toml", self.home / ".codex" / "skills", self.home / ".codex" / "superpowers", self.home / ".agents" / "skills", self.project_root / ".codex" / "hooks.json", self.project_root / ".agents" / "skills" / "project-session-log"]
        for target in affected:
            self.backup(target)

        global_payload = PAYLOAD / "global"
        self.copy_file(global_payload / ".codex" / "AGENTS.md", self.home / ".codex" / "AGENTS.md")
        self.copy_tree(global_payload / ".codex" / "skills", self.home / ".codex" / "skills")
        self.copy_tree(global_payload / ".codex" / "superpowers", self.home / ".codex" / "superpowers")
        self.copy_tree(global_payload / ".agents" / "skills", self.home / ".agents" / "skills")
        self.link(self.home / ".codex" / "superpowers" / "skills", self.home / ".codex" / "skills" / "superpowers")
        self.link(self.home / ".codex" / "superpowers" / "skills", self.home / ".agents" / "skills" / "superpowers")
        for name in SHARED_AGENT_SKILLS:
            self.link(self.home / ".codex" / "skills" / name, self.home / ".agents" / "skills" / name)

        self.copy_tree(PAYLOAD / "project-addon" / ".codex", self.project_root / ".codex")
        self.copy_tree(PAYLOAD / "project-addon" / ".agents", self.project_root / ".agents")
        self.install_config()
        if not self.dry_run:
            self.write_manifest()

        self.log("安装步骤完成。请重新登录 Codex、配置新 API key，并在 Codex 中审核项目 Hook。")
        self.log("chat2excel MCP 默认禁用；配置 Java 与 JAR 路径后再启用。")


def main() -> None:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    if hasattr(sys.stderr, "reconfigure"):
        sys.stderr.reconfigure(encoding="utf-8")
    args = parse_args()
    Installer(args.home, args.project_root, args.dry_run).run()


if __name__ == "__main__":
    main()
