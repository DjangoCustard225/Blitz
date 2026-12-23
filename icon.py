"""The compiled app icon: `stamp` records which AppIcon.icon it was made from; `add <app>` puts
it in a built app (exit status 3 if there is none, or it is out of date)."""
import hashlib
import pathlib
import plistlib
import shutil
import sys

here = pathlib.Path(__file__).resolve().parent
compiled = here / "AppIcon.compiled"
stamp = compiled / "source.sha256"


def source_hash():
    digest = hashlib.sha256()
    source = here / "AppIcon.icon"
    for file in sorted(f for f in source.rglob("*") if f.is_file() and f.name != ".DS_Store"):
        content = file.read_bytes()
        digest.update(f"{file.relative_to(source).as_posix()}\0{len(content)}\0".encode() + content)
    return digest.hexdigest()


def icon_keys():
    """What actool says to put in Info.plist, once it is clear that it made the adaptive icon."""
    info = plistlib.loads((compiled / "IconInfo.plist").read_bytes())
    keys = {key: value for key, value in info.items() if key.startswith("CFBundleIcon")}
    name = keys.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName")
    if name != "AppIcon" or not (compiled / "Assets.car").read_bytes().startswith(b"BOMStore"):
        sys.exit("AppIcon.compiled does not hold a compiled icon.")
    return keys


if sys.argv[1:] == ["stamp"]:
    icon_keys()
    stamp.write_text(source_hash() + "\n")
elif len(sys.argv) == 3 and sys.argv[1] == "add":
    if not stamp.is_file() or stamp.read_text().strip() != source_hash():
        sys.exit(3)
    app = pathlib.Path(sys.argv[2])
    keys = icon_keys()
    info_path = app / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    # The flat icon would take precedence over the compiled one.
    for key in [k for k in info if k.startswith("CFBundleIcon")]:
        del info[key]
    (app / "AppIcon.png").unlink(missing_ok=True)
    info.update(keys)
    info_path.write_bytes(plistlib.dumps(info))
    for file in compiled.iterdir():
        if file.name not in ("IconInfo.plist", stamp.name):
            shutil.copy(file, app)
else:
    sys.exit(__doc__)
