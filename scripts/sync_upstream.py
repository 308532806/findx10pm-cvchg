#!/usr/bin/env python3
"""
sync_upstream.py — 自动检测上游 aapplle/op13-cvchg 新版本，安全 3-way 合并核心控充脚本，
通过全套语法/零冲突/打包门禁后自动更新 module.prop、CHANGELOG.md、update.json 并输出构建产物。
若存在冲突或校验不通过，绝不破坏主分支，而是生成冲突报告供 GitHub Actions 自动创建 Issue。
"""
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.request

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STATE_FILE = os.path.join(REPO_ROOT, ".upstream-state.json")
PROP_FILE = os.path.join(REPO_ROOT, "产物", "cvchg", "module.prop")
UPDATE_JSON = os.path.join(REPO_ROOT, "update.json")
CHANGELOG_FILE = os.path.join(REPO_ROOT, "CHANGELOG.md")
CONFLICT_REPORT = os.path.join(REPO_ROOT, ".sync_conflict.md")
GITHUB_OUTPUT = os.environ.get("GITHUB_OUTPUT", "")

# 仅对核心控充引擎做 3-way 合并，保留所有 PMX110 适配、集成温控与自定义 WebUI
MERGE_FILES = [
    "src/cvchg.sh",
    "产物/cvchg/lib/common.sh",
]


def set_output(k: str, v: str) -> None:
    if GITHUB_OUTPUT:
        with open(GITHUB_OUTPUT, "a", encoding="utf-8") as f:
            f.write(f"{k}={v}\n")
    print(f"[OUTPUT] {k}={v}")


def gh_get_json(url: str) -> dict:
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "findx10pm-cvchg-upstream-sync",
    }
    tok = os.environ.get("GITHUB_TOKEN")
    if tok:
        headers["Authorization"] = f"Bearer {tok}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=20) as resp:
        return json.loads(resp.read().decode("utf-8"))


def run(cmd, cwd=None, check=True):
    return subprocess.run(cmd, cwd=cwd, text=True, capture_output=True, check=check)


def read_prop() -> dict:
    d = {}
    with open(PROP_FILE, "r", encoding="utf-8") as f:
        for line in f:
            if "=" in line:
                k, v = line.strip().split("=", 1)
                d[k] = v
    return d


def write_prop(version: str, version_code: int) -> None:
    with open(PROP_FILE, "r", encoding="utf-8") as f:
        lines = f.readlines()
    out = []
    for line in lines:
        if line.startswith("version="):
            out.append(f"version={version}\n")
        elif line.startswith("versionCode="):
            out.append(f"versionCode={version_code}\n")
        else:
            out.append(line)
    with open(PROP_FILE, "w", encoding="utf-8") as f:
        f.writelines(out)


def write_conflict(up_tag: str, up_url: str, up_body: str, reason: str) -> None:
    content = f"""上游 `aapplle/op13-cvchg` 已发布新版本 **{up_tag}**（[查看上游 Release]({up_url})），但自动同步未能通过安全门禁，已保持主分支原样未推送。

### 阻断原因
{reason}

### 上游更新说明
{up_body or '（上游未填写 Release Notes）'}

---
请人工核对冲突点后合入，再更新 `.upstream-state.json` 并发布新版本。
"""
    with open(CONFLICT_REPORT, "w", encoding="utf-8") as f:
        f.write(content)
    set_output("UPDATED", "false")
    set_output("CONFLICT", "true")
    set_output("UPSTREAM_TAG", up_tag)


def main() -> int:
    with open(STATE_FILE, "r", encoding="utf-8") as f:
        state = json.load(f)

    up_repo = state["upstream_repo"]
    cur_tag = state["upstream_tag"]
    base_sha = state["upstream_sha"]

    rel = gh_get_json(f"https://api.github.com/repos/{up_repo}/releases/latest")
    up_tag = rel.get("tag_name", "").strip()
    up_url = rel.get("html_url", f"https://github.com/{up_repo}/releases")
    up_body = (rel.get("body") or "").strip()

    if not up_tag:
        print("Upstream has no latest release tag, skipping.")
        set_output("UPDATED", "false")
        set_output("CONFLICT", "false")
        return 0

    if up_tag == cur_tag and os.environ.get("FORCE_SYNC", "0") != "1":
        print(f"Already up to date with upstream {cur_tag}.")
        set_output("UPDATED", "false")
        set_output("CONFLICT", "false")
        return 0

    print(f"New upstream release detected: {cur_tag} -> {up_tag}")

    with tempfile.TemporaryDirectory() as tmp:
        up_dir = os.path.join(tmp, "upstream")
        run(["git", "clone", "--no-tags", f"https://github.com/{up_repo}.git", up_dir])
        run(["git", "fetch", "origin", "tag", up_tag, "--no-tags"], cwd=up_dir)
        new_sha = run(["git", "rev-parse", f"refs/tags/{up_tag}^{{commit}}"], cwd=up_dir).stdout.strip()

        conflicts = []
        backups = {}

        for rel_path in MERGE_FILES:
            local_p = os.path.join(REPO_ROOT, rel_path)
            if not os.path.exists(local_p):
                continue
            base_blob = run(["git", "show", f"{base_sha}:{rel_path}"], cwd=up_dir, check=False)
            theirs_blob = run(["git", "show", f"{new_sha}:{rel_path}"], cwd=up_dir, check=False)
            if base_blob.returncode != 0 or theirs_blob.returncode != 0:
                conflicts.append(f"- `{rel_path}`: 上游路径变更或不存在")
                continue
            if base_blob.stdout == theirs_blob.stdout:
                print(f"No upstream change in {rel_path}")
                continue

            backups[rel_path] = open(local_p, "rb").read()
            base_f = os.path.join(tmp, "base.tmp")
            theirs_f = os.path.join(tmp, "theirs.tmp")
            with open(base_f, "w", encoding="utf-8") as f:
                f.write(base_blob.stdout)
            with open(theirs_f, "w", encoding="utf-8") as f:
                f.write(theirs_blob.stdout)

            m = run(["git", "merge-file", "-L", "pmx110", "-L", cur_tag, "-L", up_tag, local_p, base_f, theirs_f], check=False)
            if m.returncode != 0:
                conflicts.append(f"- `{rel_path}`: 3-way 自动合并出现冲突（需人工适配 PMX110 差异）")

        if conflicts:
            for rel_path, raw in backups.items():
                with open(os.path.join(REPO_ROOT, rel_path), "wb") as f:
                    f.write(raw)
            write_conflict(up_tag, up_url, up_body, "\n".join(conflicts))
            return 0

        # 同步 src/cvchg.sh -> 产物/cvchg/bin/cvchg.sh
        shutil.copy2(
            os.path.join(REPO_ROOT, "src", "cvchg.sh"),
            os.path.join(REPO_ROOT, "产物", "cvchg", "bin", "cvchg.sh"),
        )

        # 生成新版本号与递增 versionCode
        prop = read_prop()
        old_vc = int(prop.get("versionCode", "94"))
        new_vc = old_vc + 1
        clean_tag = up_tag if up_tag.startswith("v") else f"v{up_tag}"
        new_ver = f"{clean_tag}-pmx110.1"
        if new_ver == prop.get("version"):
            new_ver = f"{clean_tag}-pmx110.{new_vc}"

        write_prop(new_ver, new_vc)

        # PMX110 适配与集成温控不变量回归校验（防止上游合入意外覆盖关键定制）
        invariants_err = []
        with open(os.path.join(REPO_ROOT, "src", "cvchg.sh"), "r", encoding="utf-8") as _f:
            _cv = _f.read()
        with open(os.path.join(REPO_ROOT, "产物", "cvchg", "lib", "common.sh"), "r", encoding="utf-8") as _f:
            _cm = _f.read()
        with open(PROP_FILE, "r", encoding="utf-8") as _f:
            _mp = _f.read()
        if "CELL_SERIES" not in _cv or "CURR_REF" not in _cv:
            invariants_err.append("src/cvchg.sh 缺失 PMX110 1S 单电芯/CURR_REF 适配")
        if "TH_PID" not in _cm or "bin/thermald.sh" not in _cm:
            invariants_err.append("lib/common.sh 缺失 thermald.sh 进程管控逻辑")
        if "updateJson=" not in _mp:
            invariants_err.append("module.prop 缺失 updateJson 在线更新地址")

        if invariants_err:
            for rel_path, raw in backups.items():
                with open(os.path.join(REPO_ROOT, rel_path), "wb") as f:
                    f.write(raw)
            run(["git", "checkout", "--", PROP_FILE, "产物/cvchg/bin/cvchg.sh"], cwd=REPO_ROOT, check=False)
            write_conflict(up_tag, up_url, up_body, "PMX110 定制不变量校验失败：\n" + "\n".join(f"- {e}" for e in invariants_err))
            return 0

        # 检查上游是否改动了未自动合并的定制层文件（如 service.sh / webroot / webui.sh），并在更新说明中提示
        extra_changed = []
        diff_out = run(["git", "diff", "--name-only", base_sha, new_sha], cwd=up_dir, check=False).stdout.splitlines()
        for df in diff_out:
            if df not in MERGE_FILES and not df.startswith("产物/cvchg/bin/cvchg.sh"):
                extra_changed.append(df)

        # 运行打包与静态门禁校验
        pack = run(["bash", os.path.join(REPO_ROOT, "src", "build.sh"), "--pack-only"], cwd=REPO_ROOT, check=False)
        if pack.returncode != 0:
            for rel_path, raw in backups.items():
                with open(os.path.join(REPO_ROOT, rel_path), "wb") as f:
                    f.write(raw)
            run(["git", "checkout", "--", PROP_FILE, "产物/cvchg/bin/cvchg.sh"], cwd=REPO_ROOT, check=False)
            write_conflict(up_tag, up_url, up_body, f"打包或语法门禁失败：\n```\n{pack.stdout}\n{pack.stderr}\n```")
            return 0

        # 更新 .upstream-state.json
        state["upstream_tag"] = up_tag
        state["upstream_sha"] = new_sha[:12]
        with open(STATE_FILE, "w", encoding="utf-8") as f:
            json.dump(state, f, indent=2, ensure_ascii=False)
            f.write("\n")

        # 更新 CHANGELOG.md（置顶新版本，供 KernelSU 更新界面直接展示）
        today = datetime.date.today().isoformat()
        owner_repo = os.environ.get("GITHUB_REPOSITORY", "308532806/findx10pm-cvchg")
        summary_body = up_body if up_body else f"自动同步上游 `{up_repo}` {up_tag} 核心控充引擎改动。"
        entry = (
            f"## {new_ver} ({today})\n"
            f"- **上游自动同步**：已无冲突合并 [`{up_repo}` {up_tag}]({up_url}) 核心控充引擎，完整保留 PMX110 1S 单电芯适配、集成温控与原生 WebUI。\n"
            f"- **上游更新说明**：\n"
            + "\n".join(f"  {ln}" if ln.strip() else "" for ln in summary_body.splitlines()[:25])
            + "\n\n"
        )
        old_cl = ""
        if os.path.exists(CHANGELOG_FILE):
            with open(CHANGELOG_FILE, "r", encoding="utf-8") as f:
                old_cl = f.read()
        if old_cl.startswith("# "):
            first_nl = old_cl.find("\n")
            new_cl = old_cl[: first_nl + 1] + "\n" + entry + old_cl[first_nl + 1 :].lstrip("\n")
        else:
            new_cl = "# 更新日志 (Changelog)\n\n" + entry + old_cl
        with open(CHANGELOG_FILE, "w", encoding="utf-8") as f:
            f.write(new_cl)

        # 更新 update.json
        zip_name = f"cvchg-{new_ver}.zip"
        upd = {
            "version": new_ver,
            "versionCode": new_vc,
            "zipUrl": f"https://github.com/{owner_repo}/releases/download/{new_ver}/{zip_name}",
            "changelog": f"https://raw.githubusercontent.com/{owner_repo}/main/CHANGELOG.md",
        }
        with open(UPDATE_JSON, "w", encoding="utf-8") as f:
            json.dump(upd, f, indent=2, ensure_ascii=False)
            f.write("\n")

        set_output("UPDATED", "true")
        set_output("CONFLICT", "false")
        set_output("NEW_VERSION", new_ver)
        set_output("UPSTREAM_TAG", up_tag)
        set_output("ZIP_NAME", zip_name)
        notes_path = "/tmp/cvchg_release_notes.md"
        notes_lines = [
            f"自动同步上游 `{up_repo}` **{up_tag}** 核心控充引擎，已通过全部语法、PMX110 不变量与打包门禁。",
            "",
            "完整保留 OPPO Find X10 Pro Max (PMX110) 1S 单电芯适配、集成温控守护、默认游戏名单与原生 WebUI。",
            "",
            "### 上游更新说明",
            summary_body,
        ]
        if extra_changed:
            notes_lines += [
                "",
                "### 备注：上游本次还修改了以下定制层文件（未自动覆盖以防破坏本地定制）",
                *[f"- `{x}`" for x in extra_changed[:15]],
            ]
        with open(notes_path, "w", encoding="utf-8") as nf:
            nf.write("\n".join(notes_lines) + "\n")

        set_output("ZIP_PATH", os.path.join("产物", zip_name))
        set_output("NOTES_FILE", notes_path)
        return 0


if __name__ == "__main__":
    sys.exit(main())
