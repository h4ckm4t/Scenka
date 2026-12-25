"""Licences of all Rust packages built into the programs, one text file."""
import json, pathlib, subprocess, sys

seen, texts = {}, {}
for project in sys.argv[1:]:
    data = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", "x86_64-unknown-linux-gnu"], cwd=project))
    for package in data["packages"]:
        if package["source"] is None:
            continue  # Scenka itself
        key = f'{package["name"]} {package["version"]}'
        if key in seen:
            continue
        seen[key] = f'{key}\n  {package["license"] or "see its files"}\n  {package["repository"] or package["source"]}'
        folder = pathlib.Path(package["manifest_path"]).parent
        for file in sorted(folder.iterdir()):
            if file.is_file() and file.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "COPYRIGHT")):
                texts.setdefault(file.read_text("utf-8", "replace").strip(), []).append(key)

print("Scenka is built with these Rust packages. Those under MPL-2.0 (libcosmic and")
print("others) are used unchanged; their source is at the addresses below.\n")
print("\n".join(seen[key] for key in sorted(seen)))
for text, users in texts.items():
    print("\n" + "=" * 78 + "\n" + ", ".join(users) + "\n" + "-" * 78 + "\n" + text)
