"""ZIP-Download aller Nutzdateien (ohne Jellyfin) für backup.<domain>/download.

Warum ein eigener, winziger Dienst und nicht der backup-trigger-Container:
backup-trigger darf bewusst NICHTS lesen außer seinem eigenen Verzeichnis. Wer
ihn übernimmt, kann höchstens ein Backup auslösen. Dieser Dienst hier liest
dagegen alle Fotos, Cloud-Dateien, Kalender, Mails und App-Datenbanken – er bekommt deshalb
seinen eigenen Container, nur Lesezugriff und hinter Authelia einen zweiten
Faktor (config/authelia/configuration.yml).

Nur die Python-Standardbibliothek: kein pip, nichts nachzuladen, nichts zu
pflegen außer dem Image-Digest.

Das ZIP wird beim Herunterladen gestreamt, nie vorab gebaut: bei ~1,5 TB gäbe
es dafür weder Platz noch Zeit. Deshalb:
  - ZIP_STORED (keine Kompression). Fotos, Videos und PDFs sind ohnehin
    komprimiert; Deflate würde nur die CPU auslasten und kaum etwas sparen.
  - ZIP64, sobald nötig (Dateien > 4 GB, Archiv > 4 GB, > 65 535 Einträge).
    Windows-Explorer, macOS und 7-Zip lesen das.
  - Keine Content-Length (die Größe steht erst am Ende fest). Die Verbindung
    endet mit dem letzten Byte.

Gelesen wird ausschließlich unter /data, und dort sind nur die Bereiche
eingehängt, die in compose/tools/backup-download.yml stehen. /mnt/media/jellyfin
ist gar nicht erst im Container – es gibt keinen Pfad, über den man es doch
herunterladen könnte.
"""

import hashlib
import json
import os
import shutil
import stat
import sys
import threading
import time
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

PORT = 8080
PREFIX = "/download"

# id, Anzeigename (auch Ordnername im ZIP), Wurzel im Container, Unterordner,
# ausgeschlossene relative Pfade, ausgeschlossene Datei-/Ordnernamen.
# Ausgeschlossen ist nur, was sich von selbst neu erzeugt (Vorschaubilder,
# umkodierte Videos, Caches) – so wie beim Backup auf die Wechselplatte.
AREAS = [
    {
        "id": "fotos",
        "name": "Fotos (Immich)",
        "root": "/data/fotos",
        "sub": "",
        "skip_paths": {"thumbs", "encoded-video"},
        "skip_names": set(),
    },
    {
        # OpenCloud speichert seit 2.0 mit dem posix-Treiber als normale
        # Ordnerstruktur unter storage/users. Der Rest von /mnt/media/opencloud
        # (NATS, Suchindex, IDM) sind Dienstinterna und gehören nicht in ein
        # "meine Dateien"-ZIP – die stecken im Backup auf der Wechselplatte.
        "id": "cloud",
        "name": "Cloud (OpenCloud)",
        "root": "/data/cloud",
        "sub": "storage/users",
        "skip_paths": set(),
        "skip_names": set(),
    },
    {
        "id": "kalender",
        "name": "Kalender und Kontakte (Radicale)",
        "root": "/data/kalender",
        "sub": "",
        "skip_paths": set(),
        "skip_names": {".Radicale.cache", ".Radicale.lock", ".Radicale.tmp"},
    },
    {
        # Nächtliche, bei angehaltenem Dienst gezogene Kopie
        # (scripts/backup-databases.sh), nicht der laufende Datenordner. Deshalb
        # zeigt die Seite dafür einen Stand an ("stand_file").
        "id": "mail",
        "name": "Mailarchiv (Bichon)",
        "root": "/data/app-kopien",
        "sub": "bichon",
        "skip_paths": set(),
        "skip_names": set(),
        "stand_file": "STAND.txt",
    },
    {
        # Dumps von Immich, Vaultwarden, Grocy und Lyftr samt Anhängen und
        # Bildern. Ohne sie ließen sich die Fotos zwar kopieren, aber Alben,
        # Personen und Tresor nicht wieder einspielen. Server-Schlüssel (.env,
        # Authelia) sind bewusst nicht dabei.
        "id": "apps",
        "name": "App-Daten (Immich, Vaultwarden, Grocy, Lyftr)",
        "root": "/data/app-kopien",
        "sub": "app-daten",
        "skip_paths": set(),
        "skip_names": set(),
        "stand_file": "STAND.txt",
    },
]
AREA_BY_ID = {a["id"]: a for a in AREAS}

# Ein Download gleichzeitig. Zwei parallele Läufe über dieselbe Platte wären
# beide nur halb so schnell, und ein versehentlicher Doppelklick soll nicht
# zwei Terabyte-Ströme starten.
DOWNLOAD_SLOT = threading.Semaphore(1)

CHUNK = 1 << 20  # 1 MiB
SIZE_REFRESH = 30 * 60

# Einziger beschreibbarer Ordner. Nach einem VOLLSTÄNDIGEN Download wird hier
# eine leere Datei angelegt; scripts/media-backup.sh liest nur ihre Zeit und
# zählt den Download damit als Backup.
DONE_FILE = "/zip-status/vollstaendig"
# Mailarchiv und App-Daten entstehen jede Nacht. Ist die Kopie älter, läuft der
# nächtliche Lauf nicht mehr – dann wäre "heute gesichert" gelogen.
MAX_STAND_AGE = 48 * 3600

# Ergebnis des letzten Downloads für die Seite, samt Prüfsummen. Liegt als Datei
# daneben, damit ein Neustart des Containers sie nicht vergisst: geprüft wird
# das ZIP oft erst Stunden später.
LAST_FILE = "/zip-status/letzter.json"
HASH_BLOCK = 16 << 20  # muss zu BLOCK in config/backup-trigger/html/index.html passen
_last = {}


def set_last(**result):
    _last.clear()
    _last.update(result, at=int(time.time()))
    try:
        with open(LAST_FILE + ".tmp", "w") as f:
            json.dump(_last, f)
        os.replace(LAST_FILE + ".tmp", LAST_FILE)
    except OSError as e:
        log(f"Ergebnis nicht gespeichert: {e.strerror}")


def load_last():
    try:
        with open(LAST_FILE) as f:
            _last.update(json.load(f))
    except (OSError, ValueError):
        pass

_sizes = {"computed_at": 0, "areas": {}}
_sizes_lock = threading.Lock()


def log(msg):
    print(f"backup-download: {msg}", file=sys.stderr, flush=True)


class Errors(list):
    """Hinweise für _NICHT_ENTHALTEN.txt. "gone" zählt Dateien, die während des
    Downloads gelöscht wurden: ein Hinweis, aber kein Loch im Backup."""

    gone = 0

    def add(self, text, exc):
        self.append(text)
        if isinstance(exc, FileNotFoundError):
            self.gone += 1


def walk_area(area, errors):
    """Liefert (absoluter Pfad, Pfad im ZIP, lstat) für jede reguläre Datei und
    (None, Ordnerpfad im ZIP, None) für leere Ordner – damit auch die
    Ordnerstruktur ankommt, nicht nur die Dateien."""
    base = os.path.join(area["root"], area["sub"]) if area["sub"] else area["root"]
    if not os.path.isdir(base):
        errors.append(f"{area['name']}: Ordner {area['sub'] or '/'} nicht vorhanden")
        return

    def onerror(exc):
        errors.append(f"{area['name']}: {exc.filename}: {exc.strerror}")

    for dirpath, dirnames, filenames in os.walk(base, onerror=onerror, followlinks=False):
        rel_dir = os.path.relpath(dirpath, base)
        rel_dir = "" if rel_dir == "." else rel_dir
        # In-place filtern, damit os.walk gar nicht erst hinabsteigt.
        dirnames[:] = sorted(
            d for d in dirnames
            if d not in area["skip_names"]
            and os.path.join(rel_dir, d) not in area["skip_paths"]
        )
        files = sorted(f for f in filenames if f not in area["skip_names"])
        if not dirnames and not files and rel_dir:
            yield None, f"{area['name']}/{rel_dir}/", None
        for name in files:
            path = os.path.join(dirpath, name)
            try:
                st = os.lstat(path)
            except OSError as e:
                errors.add(f"{area['name']}: {path}: {e.strerror}", e)
                continue
            # Symlinks, Sockets, FIFOs: nicht folgen, nicht mitnehmen. Ein
            # Symlink könnte sonst aus dem eingehängten Bereich herauszeigen.
            if not stat.S_ISREG(st.st_mode):
                continue
            arc = f"{area['name']}/{rel_dir}/{name}" if rel_dir else f"{area['name']}/{name}"
            yield path, arc, st


def area_stand(area):
    """Zeitpunkt der Kopie (epoch), None = noch keine Kopie vorhanden."""
    try:
        return int(os.stat(os.path.join(area["root"], area["sub"], area["stand_file"])).st_mtime)
    except OSError:
        return None


def compute_sizes():
    result = {}
    for area in AREAS:
        total = files = 0
        errors = Errors()
        for path, _arc, st in walk_area(area, errors):
            if path is not None:
                total += st.st_size
                files += 1
        result[area["id"]] = {"bytes": total, "files": files, "errors": len(errors)}
    with _sizes_lock:
        _sizes["areas"] = result
        _sizes["computed_at"] = int(time.time())


def size_loop():
    while True:
        try:
            compute_sizes()
        except Exception as e:  # Größenanzeige ist Komfort, nie ein Absturzgrund
            log(f"Größenberechnung fehlgeschlagen: {e}")
        time.sleep(SIZE_REFRESH)


class _Out:
    """Nur write(), kein tell()/seek(): zipfile erkennt daran einen nicht
    spulbaren Strom und schreibt Größen und CRC in Data-Descriptors hinter
    jede Datei, statt in den Kopf zurückzuspringen."""

    def __init__(self, raw):
        self.raw = raw
        self.size = 0
        # Zwei Prüfsummen über denselben Strom:
        #   sha256  die übliche über die ganze Datei, für Get-FileHash/sha256sum
        #   blocks  SHA-256 über die SHA-256-Werte aller 16-MiB-Blöcke, für die
        #           Prüfung auf der Seite. Der Browser kann SHA-256 nur auf ganze
        #           Speicherblöcke anwenden, nicht fortlaufend; die übliche Summe
        #           hieße dort, das ganze ZIP in den Speicher zu laden.
        self.sha = hashlib.sha256()
        self.blocks = hashlib.sha256()
        self.block = hashlib.sha256()
        self.room = HASH_BLOCK

    def write(self, b):
        self.raw.write(b)
        self.size += len(b)
        self.sha.update(b)
        view = memoryview(b)
        while view:
            part = view[:self.room]
            self.block.update(part)
            self.room -= len(part)
            view = view[len(part):]
            if self.room == 0:
                self._close_block()
        return len(b)

    def _close_block(self):
        self.blocks.update(self.block.digest())
        self.block = hashlib.sha256()
        self.room = HASH_BLOCK

    def result(self):
        if self.room < HASH_BLOCK:
            self._close_block()
        return {"size": self.size, "sha256": self.sha.hexdigest(),
                "block_sha256": self.blocks.hexdigest()}

    def flush(self):
        self.raw.flush()


class ClientGone(Exception):
    pass


def why_incomplete(areas, errors):
    """None = zählt als Backup, sonst der Grund für die Seite."""
    if len(areas) < len(AREAS):
        return "nicht alle Bereiche gewählt"
    if len(errors) > errors.gone:
        return "nicht alles lesbar, siehe _NICHT_ENTHALTEN.txt im ZIP"
    for area in areas:
        if "stand_file" in area:
            stand = area_stand(area)
            if stand is None or time.time() - stand > MAX_STAND_AGE:
                return f"Kopie veraltet: {area['name']}"
    return None


def finish(areas, errors, out, name):
    reason = why_incomplete(areas, errors)
    if reason is None:
        try:
            # Neu anlegen statt nur utime: der Inhalt bleibt leer, die mtime ist
            # der Zeitpunkt des fertigen Downloads.
            with open(DONE_FILE, "w"):
                pass
        except OSError as e:
            reason = f"Zeitpunkt nicht speicherbar ({e.strerror})"
    set_last(counted=reason is None, reason=reason, name=name, **out.result())
    log("zählt als Backup" if reason is None else f"zählt nicht als Backup: {reason}")


def stream_zip(wfile, areas, name):
    out = _Out(wfile)
    errors = Errors()
    # strict_timestamps=False: Dateien mit mtime vor 1980 (kaputte Kamera-Uhr,
    # entpackte Altarchive) bekommen 1980-01-01 statt den Download abzubrechen.
    zf = zipfile.ZipFile(out, "w", zipfile.ZIP_STORED, allowZip64=True,
                         strict_timestamps=False)
    count = 0
    try:
        for area in areas:
            for path, arc, st in walk_area(area, errors):
                if path is None:
                    zf.mkdir(arc.rstrip("/"))
                    continue
                try:
                    src = open(path, "rb")
                except OSError as e:
                    errors.add(f"{arc}: nicht lesbar ({e.strerror})", e)
                    continue
                with src:
                    zinfo = zipfile.ZipInfo.from_file(path, arc, strict_timestamps=False)
                    zinfo.compress_type = zipfile.ZIP_STORED
                    # ZIP64 nur, wo nötig. Die Entscheidung fällt VOR dem
                    # Schreiben; 1 GiB Reserve, falls die Datei währenddessen
                    # noch wächst (laufender Upload).
                    big = st.st_size > (3 << 30)
                    try:
                        with zf.open(zinfo, "w", force_zip64=big) as dst:
                            while True:
                                try:
                                    buf = src.read(CHUNK)
                                except OSError as e:
                                    errors.append(f"{arc}: Lesefehler, unvollständig ({e.strerror})")
                                    break
                                if not buf:
                                    break
                                try:
                                    dst.write(buf)
                                except (BrokenPipeError, ConnectionResetError) as e:
                                    raise ClientGone() from e
                    except RuntimeError as e:
                        # Datei ist über die ZIP64-Reserve hinaus gewachsen.
                        errors.append(f"{arc}: während des Downloads verändert ({e})")
                count += 1
        if errors:
            zf.writestr("_NICHT_ENTHALTEN.txt",
                        "Diese Dateien oder Ordner fehlen in diesem ZIP oder sind unvollständig:\n\n"
                        + "\n".join(errors) + "\n")
        zf.close()
        wfile.flush()
    except (BrokenPipeError, ConnectionResetError, ClientGone):
        # Abgebrochen (Browser zu, Netz weg). zf NICHT schließen – das würde
        # versuchen, das Inhaltsverzeichnis in eine tote Verbindung zu schreiben.
        log(f"Download nach {count} Dateien vom Gerät abgebrochen")
        set_last(counted=False, reason="Übertragung abgebrochen")
        return
    log(f"Download fertig: {count} Dateien, {len(errors)} Hinweise")
    finish(areas, errors, out, name)


class Handler(BaseHTTPRequestHandler):
    server_version = "backup-download"
    sys_version = ""

    def log_message(self, fmt, *args):
        pass  # Zugriffe protokolliert Traefik; hier nur Ereignisse (log()).

    def _json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == f"{PREFIX}/health":
            return self._json(200, {"ok": True})
        if url.path == f"{PREFIX}/bereiche.json":
            with _sizes_lock:
                sizes = dict(_sizes["areas"])
                at = _sizes["computed_at"]
            return self._json(200, {
                "computed_at": at,
                "busy": DOWNLOAD_SLOT._value == 0,
                "last": dict(_last) or None,
                "bereiche": [
                    {"id": a["id"], "name": a["name"], **sizes.get(a["id"], {}),
                     **({"stand": area_stand(a)} if "stand_file" in a else {})}
                    for a in AREAS
                ],
            })
        if url.path == f"{PREFIX}/anmelden":
            # Hierher kommt nur, wer den zweiten Faktor hat (Authelia-Regel).
            # ?pruefen: Abfrage per fetch. Sonst: Rückweg nach der Anmeldung.
            if url.query == "pruefen":
                return self._json(200, {"ok": True})
            self.send_response(302)
            self.send_header("Location", "/")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if url.path == f"{PREFIX}/dateien.zip":
            return self._download(parse_qs(url.query).get("b", []))
        self.send_error(404)

    def _download(self, wanted):
        if wanted:
            unknown = [w for w in wanted if w not in AREA_BY_ID]
            if unknown:
                return self.send_error(400, "Unbekannter Bereich")
            areas = [a for a in AREAS if a["id"] in wanted]
        else:
            areas = list(AREAS)
        if not DOWNLOAD_SLOT.acquire(blocking=False):
            body = "Es läuft bereits ein Download. Bitte warten, bis er fertig ist.\n".encode()
            self.send_response(429)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        try:
            log(f"Download gestartet: {', '.join(a['id'] for a in areas)}")
            name = f"apphost-dateien-{time.strftime('%Y-%m-%d')}.zip"
            self.close_connection = True
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Disposition", f'attachment; filename="{name}"')
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()
            stream_zip(self.wfile, areas, name)
        finally:
            DOWNLOAD_SLOT.release()


def main():
    load_last()
    threading.Thread(target=size_loop, daemon=True).start()
    srv = ThreadingHTTPServer(("0.0.0.0", PORT), Handler)
    srv.daemon_threads = True
    log(f"lauscht auf :{PORT}")
    srv.serve_forever()


if __name__ == "__main__":
    main()
