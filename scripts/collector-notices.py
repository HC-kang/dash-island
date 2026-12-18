"""Write the notices bundled with the Rust collector from locked, local crates."""
import json
from pathlib import Path
import sys

metadata = json.load(sys.stdin)
packages = sorted(metadata["packages"], key=lambda p: (p["name"], p["version"]))
print("Dash Island collector dependencies\n")
for package in packages:
    if package["id"] == metadata["resolve"]["root"]:
        continue
    name = f'{package["name"]} {package["version"]}'
    directory = Path(package["manifest_path"]).parent
    # Prefer the MIT text for crates that offer a choice.
    for filename in ["LICENSE-MIT", "LICENSE", "LICENSE.txt"]:
        path = directory / filename
        if path.is_file():
            text = path.read_text(encoding="utf-8").strip()
            if text:
                print(f"{name}\n{'=' * len(name)}\n{text}\n")
                break
    else:
        raise SystemExit(f"Missing license for {name}")
