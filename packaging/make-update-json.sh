#!/usr/bin/env bash
# Genera dist/update.json (lo lee la app y el CLI para avisar/obligar a actualizar)
# y dist/SHA256SUMS.
source "$(dirname "$0")/common.sh"

# Las URLs de los archivos usan el nombre anterior de la cuenta (GitHub redirige al nuevo):
# las versiones < 1.5.0 solo aceptan ese prefijo. Integridad: SHA-256 en este manifiesto.
BASE="https://github.com/CamiloFerreira/gdsync/releases/download/v$VERSION"
DEB="gdsync_${VERSION}_all.deb"
APPIMG="gdsync-${VERSION}-x86_64.AppImage"
ARCH="gdsync-${VERSION}-1-any.pkg.tar.zst"
cd "$DIST"
sha256sum "$DEB" "$APPIMG" "$ARCH" > SHA256SUMS

python3 - "$ROOT/release.json" "$VERSION" "$BASE" "$DEB" "$APPIMG" "$ARCH" > update.json <<'PY'
import hashlib, json, sys
rel_file, version, base, deb, appimg, arch = sys.argv[1:]
rel = json.load(open(rel_file))
sha = lambda f: hashlib.sha256(open(f, "rb").read()).hexdigest()
parse = lambda v: tuple(int(x) for x in v.split("."))
if parse(rel["min_supported"]) > parse(version):
    sys.exit(f"min_supported ({rel['min_supported']}) > VERSION ({version})")
json.dump({
    "version": version,
    "min_supported": rel["min_supported"],
    "advisory": rel.get("advisory", ""),
    "url": f"https://github.com/Dotngnix/gdsync/releases/tag/v{version}",
    "assets": {
        "deb": {"url": f"{base}/{deb}", "sha256": sha(deb)},
        "appimage": {"url": f"{base}/{appimg}", "sha256": sha(appimg)},
        "pacman": {"url": f"{base}/{arch}", "sha256": sha(arch)},
    },
}, sys.stdout, indent=2)
PY
echo "$DIST/update.json"
