#!/usr/bin/env python3
"""Sinh danh mục dấu vết ứng dụng từ Homebrew Cask.

    python3 scripts/update-cask-leftovers.py            tải cask.json rồi ghi lại tài nguyên
    python3 scripts/update-cask-leftovers.py cask.json  dùng tệp đã tải sẵn

Mỗi cask khai báo những gì ứng dụng để lại (mục `zap` và `uninstall`). Script chỉ giữ phần
Deep Clean dùng được: tên .app, bundle ID, đường dẫn, nhãn launchd và mã gói cài. Lệnh và
script gỡ riêng của từng cask bị bỏ qua — Deep Clean không bao giờ chạy lệnh lấy từ danh mục.

Nguồn: https://formulae.brew.sh/api/cask.json (Homebrew Cask, giấy phép BSD 2-Clause).
"""
import json, os, sys, urllib.request

SOURCE = "https://formulae.brew.sh/api/cask.json"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "native", "DeepCleanCore", "Sources", "DeepCleanCore", "Resources", "cask-leftovers.json")

def strings(value):
    if isinstance(value, str): return [value]
    if isinstance(value, list): return [v for v in value if isinstance(v, str)]
    return []

def usable(path):
    # Chỉ đường dẫn tuyệt đối hoặc trong home, không có biến hay ký tự điều khiển.
    return (path.startswith("~/") or path.startswith("/")) and ".." not in path.split("/") and "$" not in path and "\n" not in path and len(path) > 3

def main():
    if len(sys.argv) > 1: casks = json.load(open(sys.argv[1]))
    else:
        with urllib.request.urlopen(SOURCE, timeout=120) as response: casks = json.load(response)
    entries = []
    for cask in casks:
        apps, ids, paths, labels, packages = set(), set(), set(), set(), set()
        for artifact in cask.get("artifacts", []):
            for app in artifact.get("app", []):
                if isinstance(app, str) and app.endswith(".app"): apps.add(os.path.basename(app))
            for key in ("zap", "uninstall"):
                for step in artifact.get(key, []):
                    if not isinstance(step, dict): continue
                    ids.update(strings(step.get("quit")))
                    labels.update(strings(step.get("launchctl")))
                    packages.update(strings(step.get("pkgutil")))
                    for kind in ("trash", "delete"):
                        paths.update(p for p in strings(step.get(kind)) if usable(p))
        if not (apps or ids) or not (paths or labels or packages): continue
        entry = {"a": sorted(apps), "b": sorted(ids), "p": sorted(paths), "l": sorted(labels), "k": sorted(packages)}
        entries.append({k: v for k, v in entry.items() if v})
    entries.sort(key=lambda e: json.dumps(e, sort_keys=True))
    data = {"source": SOURCE, "license": "Homebrew Cask, BSD 2-Clause", "casks": entries}
    with open(OUT, "w") as out: json.dump(data, out, ensure_ascii=False, separators=(",", ":"), sort_keys=True)
    print(f"{len(entries)} cask → {os.path.normpath(OUT)} ({os.path.getsize(OUT) // 1024} KB)")

if __name__ == "__main__": main()
