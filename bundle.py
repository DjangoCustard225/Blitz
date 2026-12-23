"""bundle.py <binary> <app>: makes the app folder from a built binary, as xtool does on Linux."""
import pathlib
import plistlib
import re
import shutil
import sys

here = pathlib.Path(__file__).resolve().parent
binary, app = map(pathlib.Path, sys.argv[1:])
settings = (here / "xtool.yml").read_text()
portrait, *others = [f"UIInterfaceOrientation{way}" for way in
                     ("Portrait", "PortraitUpsideDown", "LandscapeLeft", "LandscapeRight")]

info = {
    "CFBundleDevelopmentRegion": "en",
    "CFBundleExecutable": "Blitz",
    "CFBundleIdentifier": re.search(r"^bundleID: (.+)$", settings, re.M)[1],
    "CFBundleInfoDictionaryVersion": "6.0",
    "CFBundleName": "Blitz",
    "CFBundlePackageType": "APPL",
    "CFBundleSupportedPlatforms": ["iPhoneOS"],
    "LSRequiresIPhoneOS": True,
    "MinimumOSVersion": re.search(r'\.iOS\("(.+?)"\)', (here / "Package.swift").read_text())[1],
    "UIDeviceFamily": [1, 2],
    "UIRequiredDeviceCapabilities": ["arm64"],
    "UISupportedInterfaceOrientations": [portrait],
    "UISupportedInterfaceOrientations~ipad": [portrait, *others],
}
info |= plistlib.loads((here / "Info.plist").read_bytes())

shutil.rmtree(app, ignore_errors=True)
app.mkdir(parents=True)
shutil.copy(binary, app / "Blitz")
(app / "Info.plist").write_bytes(plistlib.dumps(info))
for file in [re.search(r"^iconPath: (.+)$", settings, re.M)[1], *re.findall(r"^  - (.+)$", settings, re.M)]:
    shutil.copy(here / file, app)
