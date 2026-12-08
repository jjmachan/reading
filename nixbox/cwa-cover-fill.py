"""Fill in covers for books in the Library that have none.

Calibre-Web-Automated v4.0.6 is meant to fetch covers itself, but that step is
an unimplemented stub, so covers never get set: not on import, not on demand.
This goes around it. For every book without a cover it asks the metadata
providers (Hardcover's API first, then Kobo, then Google), takes the first
result that has a cover image, downloads it (with a browser's user agent: the
image hosts refuse a bare urllib), and sets it with calibredb, which updates
cover.jpg and the has_cover flag together.

It runs inside the Calibre-Web container, which has the providers, the
HARDCOVER_TOKEN and calibredb. The server pipes this file into
`python3 -` there; see library.nix.
"""
import sys, urllib.request, subprocess, sqlite3, os, time
sys.path.append("/app/calibre-web-automated"); sys.path.insert(1, "/app/calibre-web-automated/scripts/")
from cps.calibre_init import init_calibre_db_from_app_db; init_calibre_db_from_app_db()
from cps.metadata_provider.hardcover import Hardcover
from cps.metadata_provider.kobo import Kobo
from cps.metadata_provider.google import Google
UA = {"User-Agent": "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36"}
providers = [("hardcover", Hardcover()), ("kobo", Kobo()), ("google", Google())]
con = sqlite3.connect("/calibre-library/metadata.db")
rows = con.execute("SELECT id,title,author_sort FROM books WHERE has_cover=0 ORDER BY id").fetchall()
if not rows:
    print("no cover-less books"); sys.exit(0)
print("cover-less books:", len(rows)); done = 0
for bid, title, author in rows:
    q = (title + " " + (author or "")).replace(chr(8217), "").replace(chr(8216), "")
    cover = src = None
    for name, prov in providers:
        try:
            res = prov.search(q)
            if res and getattr(res[0], "cover", None):
                cover = res[0].cover; src = name; break
        except Exception:
            pass
        time.sleep(1)
    if not cover:
        print("  no-cover-found", bid, title[:36]); continue
    try:
        data = urllib.request.urlopen(urllib.request.Request(cover, headers=UA), timeout=25).read()
        p = "/tmp/cvf_%d.jpg" % bid; open(p, "wb").write(data)
        r = subprocess.run(["calibredb", "set_metadata", "--with-library", "/calibre-library", str(bid), "--field", "cover:" + p], capture_output=True)
        os.remove(p)
        if r.returncode == 0:
            done += 1; print("  cover(%s)" % src, bid, title[:36])
    except Exception as e:
        print("  err", bid, repr(e)[:40])
    time.sleep(1)
print("covers set:", done, "of", len(rows))
