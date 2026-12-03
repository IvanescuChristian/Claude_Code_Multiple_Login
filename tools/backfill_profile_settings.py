#!/usr/bin/env python3
"""Backfill the standard settings into existing Claude profiles.

For every profile dir under the profiles dir (default $CLAUDE_LOGIN_NEW_PROFILES_DIR
or ~/.claude-profiles; names starting with "-" and non-dirs are skipped) and the
default account dir (~/.claude):

- settings.json exists: back it up to settings.json.<suffix> (an existing backup is
  never overwritten), then merge ONLY modelSettings.<id>.autoCompactWindow from the
  template into it. Every other key, including other keys under modelSettings.<id>,
  is kept. Written atomically (temp file + rename) with the original file mode.
- settings.json missing: created from the template.
- Malformed JSON (or a non-object modelSettings): skipped and reported, never written.

Credentials files are never read. Stdlib only. --dry-run prints the plan only.
"""
import argparse
import datetime
import json
import os
import shutil
import sys
import tempfile

HERE = os.path.dirname(os.path.realpath(__file__))
DEFAULT_TEMPLATE = os.path.join(HERE, "..", "share", "default-settings.json")


def load_template(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    windows = {}
    for model_id, cfg in data.get("modelSettings", {}).items():
        if isinstance(cfg, dict) and "autoCompactWindow" in cfg:
            windows[model_id] = cfg["autoCompactWindow"]
    if not windows:
        raise ValueError(f"template {path} has no modelSettings.<id>.autoCompactWindow")
    return data, windows


def atomic_write_json(path, data, mode):
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".settings.json.", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2)
            f.write("\n")
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise


def plan_merge(settings, windows):
    """Return (added_keys, error). Mutates settings in place."""
    ms = settings.setdefault("modelSettings", {})
    if not isinstance(ms, dict):
        return [], "modelSettings is not an object"
    changes = []
    for model_id, value in windows.items():
        entry = ms.get(model_id)
        if entry is None:
            entry = ms[model_id] = {}
        if not isinstance(entry, dict):
            return [], f"modelSettings.{model_id} is not an object"
        if entry.get("autoCompactWindow") != value:
            old = entry.get("autoCompactWindow", "<absent>")
            entry["autoCompactWindow"] = value
            changes.append(f"modelSettings.{model_id}.autoCompactWindow: {old} -> {value}")
    return changes, None


def process(label, cfg_dir, template_data, windows, suffix, dry_run):
    path = os.path.join(cfg_dir, "settings.json")
    tag = "[dry-run] " if dry_run else ""
    if not os.path.exists(path):
        print(f"{tag}{label}: no settings.json -> create from template "
              f"({len(windows)} autoCompactWindow keys)")
        if not dry_run:
            atomic_write_json(path, template_data, 0o644)
        return "created"
    try:
        with open(path, encoding="utf-8") as f:
            settings = json.load(f)
        if not isinstance(settings, dict):
            raise ValueError("top level is not an object")
    except (ValueError, OSError) as e:
        print(f"{tag}{label}: SKIP malformed settings.json ({e})")
        return "skipped"
    changes, err = plan_merge(settings, windows)
    if err:
        print(f"{tag}{label}: SKIP ({err})")
        return "skipped"
    if not changes:
        print(f"{tag}{label}: already up to date")
        return "unchanged"
    print(f"{tag}{label}: {len(changes)} change(s)")
    for c in changes:
        print(f"    {c}")
    if dry_run:
        return "changed"
    backup = path + "." + suffix
    if os.path.exists(backup):
        print(f"    backup {backup} already exists, kept as is")
    else:
        shutil.copy2(path, backup)
        print(f"    backup -> {backup}")
    mode = os.stat(path).st_mode & 0o7777
    atomic_write_json(path, settings, mode)
    return "changed"


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--profiles-dir", default=os.environ.get(
        "CLAUDE_LOGIN_NEW_PROFILES_DIR", os.path.expanduser("~/.claude-profiles")))
    p.add_argument("--default-dir", default=os.path.expanduser("~/.claude"),
                   help="default account config dir (pass '' to skip)")
    p.add_argument("--template", default=DEFAULT_TEMPLATE)
    p.add_argument("--backup-suffix",
                   default="bak-" + datetime.date.today().isoformat())
    p.add_argument("--dry-run", action="store_true")
    a = p.parse_args(argv)

    template_data, windows = load_template(a.template)
    targets = []
    if os.path.isdir(a.profiles_dir):
        for name in sorted(os.listdir(a.profiles_dir)):
            full = os.path.join(a.profiles_dir, name)
            if name.startswith("-") or not os.path.isdir(full) or os.path.islink(full):
                continue
            targets.append((name, full))
    else:
        print(f"profiles dir {a.profiles_dir} not found, skipped")
    if a.default_dir:
        if os.path.isdir(a.default_dir):
            targets.append(("(default) " + a.default_dir, a.default_dir))
        else:
            print(f"default dir {a.default_dir} not found, skipped")

    counts = {}
    for label, d in targets:
        r = process(label, d, template_data, windows, a.backup_suffix, a.dry_run)
        counts[r] = counts.get(r, 0) + 1
    print("summary: " + ", ".join(f"{k}={v}" for k, v in sorted(counts.items())))
    return 0


if __name__ == "__main__":
    sys.exit(main())
