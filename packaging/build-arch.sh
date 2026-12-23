#!/usr/bin/env bash
# Genera dist/gdsync-<version>-1-any.pkg.tar.zst (Arch, CachyOS, Manjaro, EndeavourOS…).
# Escribe el paquete con bsdtar en vez de makepkg para poder compilarlo también en Ubuntu (CI).
source "$(dirname "$0")/common.sh"

command -v bsdtar >/dev/null || { echo "Falta bsdtar (libarchive / libarchive-tools)" >&2; exit 1; }
command -v zstd >/dev/null || { echo "Falta zstd" >&2; exit 1; }

PKG="$ROOT/build/arch"
rm -rf "$PKG"
stage_app "$PKG/usr"
echo pacman > "$PKG/usr/lib/gdsync/PACKAGE"   # lo lee updater.install_kind()

mkdir -p "$PKG/usr/bin" "$PKG/usr/share/applications" \
         "$PKG/usr/share/icons/hicolor/scalable/apps" "$PKG/usr/share/licenses/gdsync"
ln -s ../lib/gdsync/gdsync "$PKG/usr/bin/gdsync"
ln -s ../lib/gdsync/gdsync-desktop "$PKG/usr/bin/gdsync-desktop"
desktop_entry "/usr/bin/gdsync-desktop" > "$PKG/usr/share/applications/$APP_ID.desktop"
install -m 644 "$ROOT/data/icons/hicolor/scalable/apps/$APP_ID.svg" "$PKG/usr/share/icons/hicolor/scalable/apps/"
install -m 644 "$ROOT/LICENSE" "$PKG/usr/share/licenses/gdsync/LICENSE"
find "$PKG" -type d -exec chmod 755 {} +
find "$PKG" -type f ! -perm -u+x -exec chmod 644 {} +

SIZE="$(du -sb "$PKG/usr" | cut -f1)"
cat > "$PKG/.PKGINFO" <<INFO
pkgname = gdsync
pkgbase = gdsync
pkgver = $VERSION-1
pkgdesc = Google Drive folder sync for the Linux desktop (GTK4, rclone bisync)
url = https://github.com/Dotngnix/gdsync
builddate = $(date +%s)
packager = Dotngnix <https://github.com/Dotngnix/gdsync>
size = $SIZE
arch = any
license = MIT
depend = python>=3.10
depend = python-gobject
depend = gtk4
depend = libadwaita>=1:1.5
depend = curl
depend = unzip
depend = systemd
optdepend = rclone: motor de sincronización (la app también puede instalarlo en ~/.local/bin)
optdepend = polkit: actualizar desde la app
optdepend = gnome-shell-extension-appindicator: icono de la bandeja en GNOME
INFO
chmod 644 "$PKG/.PKGINFO"

OUT="$DIST/gdsync-${VERSION}-1-any.pkg.tar.zst"
cd "$PKG"
OWNER=(--uid 0 --gid 0 --uname root --gname root)
bsdtar -czf .MTREE --format=mtree "${OWNER[@]}" \
  --options='!all,use-set,type,uid,gid,mode,time,size,sha256,link' .PKGINFO usr
chmod 644 .MTREE
bsdtar -cf - "${OWNER[@]}" .MTREE .PKGINFO usr | zstd -q -19 -f -o "$OUT"
echo "$OUT"
