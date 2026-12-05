#!/usr/bin/env python3
"""Tags the App Review demo music (Musopen, public domain) so Plex shows proper titles and albums.

The Musopen downloads from archive.org have no tags, so Plex lists them as "Various Artists" with
no titles. Run this on the server, once per album folder:

    sudo apt install python3-mutagen        # or: python3 -m pip install --user mutagen
    python3 tag-demo-music.py "/mnt/media/demo-music/Frédéric Chopin/The Complete Chopin Collection"
    python3 tag-demo-music.py "/mnt/media/demo-music/Johann Sebastian Bach/Goldberg Variations"

Add --dry-run to see the titles without writing anything. Every existing tag is removed first, so
leftovers can't split an album; running it again is safe. It also downloads a public-domain
portrait into each folder as cover.jpg (Plex uses it as the album art). Then in Plex: the library's
⋯ > Scan Library Files, then the album's ⋯ > Refresh Metadata.

Sources (docs/app-store/review-notes.md): archive.org/details/musopen-chopin (CC0) and
archive.org/details/MusopenCollectionAsFlac (Public Domain Mark).
"""
import re
import sys
import urllib.request
from pathlib import Path

try:
    from mutagen.flac import FLAC
    from mutagen.mp4 import MP4
except ImportError:
    sys.exit("Needs mutagen: sudo apt install python3-mutagen  (or python3 -m pip install --user mutagen)")

# File name -> title, in album order. Titles follow the usual classical style.
CHOPIN = [
    ("Ballade no. 1 - Op. 23.m4a", "Ballade No. 1 in G Minor, Op. 23"),
    ("Ballade no. 2 - Op. 38.m4a", "Ballade No. 2 in F Major, Op. 38"),
    ("Ballade no. 3 - Op. 47.m4a", "Ballade No. 3 in A-flat Major, Op. 47"),
    ("Ballade no. 4 - Op. 52.m4a", "Ballade No. 4 in F Minor, Op. 52"),
    ("Nocturne Op. 9 no. 2 in E flat major.m4a", "Nocturne in E-flat Major, Op. 9 No. 2"),
    ("NocturneOp.9No.1InBFlatMinor.m4a", "Nocturne in B-flat Minor, Op. 9 No. 1"),
    ("NocturneOp.9No.3.m4a", "Nocturne in B Major, Op. 9 No. 3"),
    ("Nocturne Op. 15 no. 1 In F major.m4a", "Nocturne in F Major, Op. 15 No. 1"),
    ("Nocturne Op. 27 no. 1 in C sharp minor.m4a", "Nocturne in C-sharp Minor, Op. 27 No. 1"),
    ("NocturneOp27No2.m4a", "Nocturne in D-flat Major, Op. 27 No. 2"),
    ("Nocturne Op. 32 no. 1 in B major.m4a", "Nocturne in B Major, Op. 32 No. 1"),
    ("Nocturne Op. 32 no. 2 in A flat major.m4a", "Nocturne in A-flat Major, Op. 32 No. 2"),
    ("Nocturne Op. 48 no. 1 in C minor.m4a", "Nocturne in C Minor, Op. 48 No. 1"),
    ("Nocturne Op. 48 no. 2 in F sharp minor.m4a", "Nocturne in F-sharp Minor, Op. 48 No. 2"),
    ("Nocturne Op. 55 no. 1 in F minor.m4a", "Nocturne in F Minor, Op. 55 No. 1"),
    ("Nocturne Op. 55 no. 2 in E flat major.m4a", "Nocturne in E-flat Major, Op. 55 No. 2"),
    ("Nocturne Op. 62 no. 2 in E major.m4a", "Nocturne in E Major, Op. 62 No. 2"),
    ("NocturneOp.72No.1InEMinor.m4a", "Nocturne in E Minor, Op. 72 No. 1"),
    ("Nocturne B. 108 in C minor.m4a", "Nocturne in C Minor, B. 108"),
    ("Nocturne B. 49 in C sharp minor 'Lento con gran espressione' (1).m4a",
     "Nocturne in C-sharp Minor, B. 49 “Lento con gran espressione”"),
    ("Nocturne B. 49 in C sharp minor 'Lento con gran espressione' (2).m4a",
     "Nocturne in C-sharp Minor, B. 49 “Lento con gran espressione” (Alternate Recording)"),
    ("NocturneOp9No2.m4a", "Nocturne in E-flat Major, Op. 9 No. 2 (Alternate Recording)"),
    ("Impromptu no. 1 - Op. 29.m4a", "Impromptu No. 1 in A-flat Major, Op. 29"),
    ("Impromptu no. 2 - Op. 36.m4a", "Impromptu No. 2 in F-sharp Major, Op. 36"),
    ("Impromptu no. 3 - Op. 51.m4a", "Impromptu No. 3 in G-flat Major, Op. 51"),
    ("Fantasie Impromptu Op. 66.m4a", "Fantaisie-Impromptu in C-sharp Minor, Op. 66"),
    ("Fantasy Op. 49 in F minor.m4a", "Fantasy in F Minor, Op. 49"),
    ("Grande Valse Brilliante Op.18 In E flat major.m4a", "Grande Valse Brillante in E-flat Major, Op. 18"),
    ("WaltzOp.34No.2InAMinor.m4a", "Waltz in A Minor, Op. 34 No. 2"),
    ("WaltzOp.34No.3InFMajor.m4a", "Waltz in F Major, Op. 34 No. 3"),
    ("Waltz Op. 64 no. 1 in D flat major.m4a", "Waltz in D-flat Major, Op. 64 No. 1 “Minute”"),
    ("Waltz Op. 64 no. 2 in C sharp minor.m4a", "Waltz in C-sharp Minor, Op. 64 No. 2"),
    ("Waltz no.8 - Op.64 no.3_ Ab-major.m4a", "Waltz in A-flat Major, Op. 64 No. 3"),
    ("Waltz Op. 69 no. 1 in A flat major.m4a", "Waltz in A-flat Major, Op. 69 No. 1"),
    ("Waltz Op. 69 no. 2 in B minor.m4a", "Waltz in B Minor, Op. 69 No. 2"),
    ("Waltz Op. 70 no. 1 in G flat major.m4a", "Waltz in G-flat Major, Op. 70 No. 1"),
    ("Waltz Op. 70 no. 2 in F minor.m4a", "Waltz in F Minor, Op. 70 No. 2"),
    ("Waltz Op. 70 no. 3 in D flat major.m4a", "Waltz in D-flat Major, Op. 70 No. 3"),
    ("WaltzB.21InAFlatMajor.m4a", "Waltz in A-flat Major, B. 21"),
    ("WaltzB.46InEFlatMajor.m4a", "Waltz in E-flat Major, B. 46"),
    ("WaltzB.56InEMinor.m4a", "Waltz in E Minor, B. 56"),
    ("Waltz B. 133 in E flat major.m4a", "Waltz in E-flat Major, B. 133"),
    ("Valse.m4a", "Valse"),
    ("Mazurka Op. 7 no. 3 in F minor.m4a", "Mazurka in F Minor, Op. 7 No. 3"),
    ("Mazurka Op. 7 no. 4 in A flat major.m4a", "Mazurka in A-flat Major, Op. 7 No. 4"),
    ("Mazurka Op. 17 no. 3 in A flat major.m4a", "Mazurka in A-flat Major, Op. 17 No. 3"),
    ("Mazurka Op. 17 no. 4 in A minor.m4a", "Mazurka in A Minor, Op. 17 No. 4"),
    ("Mazurka Op. 24 no. 2 in C major.m4a", "Mazurka in C Major, Op. 24 No. 2"),
    ("Mazurka Op. 24 no. 3 in A flat major.m4a", "Mazurka in A-flat Major, Op. 24 No. 3"),
    ("Mazurka Op. 24 no. 4 in B flat minor.m4a", "Mazurka in B-flat Minor, Op. 24 No. 4"),
    ("Mazurka Op. 50 no. 1 in G major.m4a", "Mazurka in G Major, Op. 50 No. 1"),
    ("Mazurka Op. 50 no. 2 in A flat major.m4a", "Mazurka in A-flat Major, Op. 50 No. 2"),
    ("Mazurka Op. 50 no. 3 in C sharp minor.m4a", "Mazurka in C-sharp Minor, Op. 50 No. 3"),
    ("Mazurka Op. 56 no. 1 in B major.m4a", "Mazurka in B Major, Op. 56 No. 1"),
    ("Mazurka Op. 56 no. 2 in C major.m4a", "Mazurka in C Major, Op. 56 No. 2"),
    ("Mazurka Op. 56 no. 3 in C minor.m4a", "Mazurka in C Minor, Op. 56 No. 3"),
    ("Mazurka Op. 59 no. 1 in A minor.m4a", "Mazurka in A Minor, Op. 59 No. 1"),
    ("Mazurka Op. 59 no. 2 in A flat major.m4a", "Mazurka in A-flat Major, Op. 59 No. 2"),
    ("Mazurka Op. 59 no. 3 in F sharp minor.m4a", "Mazurka in F-sharp Minor, Op. 59 No. 3"),
    ("PolonaiseOp.26No.1.m4a", "Polonaise in C-sharp Minor, Op. 26 No. 1"),
    ("PolonaiseOp.26No.2.m4a", "Polonaise in E-flat Minor, Op. 26 No. 2"),
    ("Polonaise no.5 - Op.40 no.2_ C-minor.m4a", "Polonaise in C Minor, Op. 40 No. 2"),
    ("PolonaiseOp.53InAFlatMajorheroic.m4a", "Polonaise in A-flat Major, Op. 53 “Heroic”"),
    ("PolonaiseOp.71No.1InDMinor.m4a", "Polonaise in D Minor, Op. 71 No. 1"),
    ("PolonaiseOp.71No.2InBFlatMajor.m4a", "Polonaise in B-flat Major, Op. 71 No. 2"),
    ("PolonaiseB.1InGMinor.m4a", "Polonaise in G Minor, B. 1"),
    ("PolonaiseB.5InAFlatMajor.m4a", "Polonaise in A-flat Major, B. 5"),
    ("PolonaiseB.6InG-sharpMinor.m4a", "Polonaise in G-sharp Minor, B. 6"),
    ("PolonaiseB.13InBFlatMinor.m4a", "Polonaise in B-flat Minor, B. 13"),
    ("PolonaiseB.36InG-flatMajor.m4a", "Polonaise in G-flat Major, B. 36"),
    ("Allegro de Concert Op. 46 in A Major.m4a", "Allegro de Concert in A Major, Op. 46"),
    ("TarantelleOp.43.m4a", "Tarantelle in A-flat Major, Op. 43"),
    ("Fugue in A minor B. 144.m4a", "Fugue in A Minor, B. 144"),
    ("Canon in F minor.m4a", "Canon in F Minor"),
    ("VariationsInAMajorsouvenirDePaganiniB.37.m4a", "Variations in A Major “Souvenir de Paganini”, B. 37"),
    ("Variations for flute and piano.m4a", "Variations for Flute and Piano"),
    ("Wiosna.m4a", "Wiosna (Spring)"),
    ("ValseMlancoliqueleRegretcharlesMayerOp.332.m4a", "Valse Mélancolique “Le Regret”, Op. 332 (attr.)"),
    ("Sonata for Piano and Cello in G Minor, Op. 65 - I. Allegro Moderato.m4a",
     "Cello Sonata in G Minor, Op. 65: I. Allegro moderato"),
    ("Sonata for Piano and Cello in G Minor, Op. 65 - II. Scherzo.m4a", "Cello Sonata in G Minor, Op. 65: II. Scherzo"),
    ("Sonata for Piano and Cello in G Minor, Op. 65 - III. Largo.m4a", "Cello Sonata in G Minor, Op. 65: III. Largo"),
    ("Sonata for Piano and Cello in G Minor, Op. 65 - IV. Finale. Allegro.m4a",
     "Cello Sonata in G Minor, Op. 65: IV. Finale. Allegro"),
]

ALBUMS = {
    "chopin": {
        "artist": "Frédéric Chopin", "album": "The Complete Chopin Collection",
        # Louis-Auguste Bisson's 1849 photograph (public domain).
        "cover": "https://commons.wikimedia.org/wiki/Special:FilePath/Frederic_Chopin_photo.jpeg?width=1400",
    },
    "bach": {
        "artist": "Johann Sebastian Bach", "album": "Goldberg Variations, BWV 988",
        # Elias Gottlob Haussmann's 1746 portrait (public domain).
        "cover": "https://commons.wikimedia.org/wiki/Special:FilePath/Johann_Sebastian_Bach.jpg?width=1400",
    },
}

SMALL_WORDS = {"a", "an", "and", "at", "by", "da", "de", "for", "in", "of", "on", "the", "to"}


def bach_title(name: str) -> tuple[int, str]:
    """JohannSebastianBach-04-GoldbergVariationsBwv.988-Variation3.CanonOnTheUnison.flac
    -> (4, "Variation 3: Canon on the Unison")."""
    m = re.match(r".*?-(\d+)-GoldbergVariationsBwv\.988-(.+)\.flac$", name)
    if not m:
        raise ValueError(name)
    number, rest = int(m.group(1)), m.group(2)
    head, _, tail = rest.partition(".")
    words = lambda s: re.sub(r"(?<=[a-z])(?=[A-Z0-9])|(?<=[0-9])(?=[A-Za-z])", " ", s).split()
    head_words = words(head)
    title = " ".join([head_words[0]] + [w.lower() if w.lower() in SMALL_WORDS else w for w in head_words[1:]])
    if tail:
        tail_words = words(tail.replace(".", " "))
        tail_words = [w if i == 0 or w.lower() not in SMALL_WORDS else w.lower() for i, w in enumerate(tail_words)]
        title += ": " + " ".join(tail_words)
    return number, title


def plan(folder: Path):
    """[(path, track number, title)] and which album it is."""
    m4a = sorted(folder.glob("*.m4a"))
    flac = sorted(folder.glob("*.flac"))
    if m4a:
        known = {name: (i + 1, title) for i, (name, title) in enumerate(CHOPIN)}
        rows, missing = [], []
        for path in m4a:
            if path.name in known:
                rows.append((path, *known[path.name]))
            else:
                missing.append(path)
        # Anything not in the list goes at the end, titled from its file name.
        for extra, path in enumerate(missing, start=len(CHOPIN) + 1):
            rows.append((path, extra, path.stem))
            print(f"  not in the list, titled from its file name: {path.name}")
        return "chopin", sorted(rows, key=lambda r: r[1])
    if flac:
        return "bach", sorted(((p, *bach_title(p.name)) for p in flac), key=lambda r: r[1])
    sys.exit(f"No .m4a or .flac files in {folder}")


def main():
    args = [a for a in sys.argv[1:] if a != "--dry-run"]
    dry = "--dry-run" in sys.argv
    if len(args) != 1:
        sys.exit(__doc__)
    folder = Path(args[0])
    kind, rows = plan(folder)
    info = ALBUMS[kind]
    total = len(rows)
    for path, number, title in rows:
        print(f"{number:3d}. {title}")
        if dry:
            continue
        if path.suffix == ".m4a":
            audio = MP4(path)
            # Start from nothing: leftover tags (a year, a MusicBrainz album ID, a disc number) make
            # Plex split one album into several.
            if audio.tags is not None:
                audio.tags.clear()
            audio["\xa9nam"], audio["\xa9ART"], audio["aART"] = [title], [info["artist"]], [info["artist"]]
            audio["\xa9alb"], audio["\xa9wrt"], audio["\xa9gen"] = [info["album"]], [info["artist"]], ["Classical"]
            audio["trkn"], audio["cpil"] = [(number, total)], False
        else:
            audio = FLAC(path)
            if audio.tags is not None:
                audio.tags.clear()
            audio.clear_pictures()
            audio["title"], audio["artist"], audio["albumartist"] = title, info["artist"], info["artist"]
            audio["album"], audio["composer"], audio["genre"] = info["album"], info["artist"], "Classical"
            audio["tracknumber"], audio["tracktotal"] = str(number), str(total)
        audio.save()
    cover = folder / "cover.jpg"
    if not dry and not cover.exists():
        request = urllib.request.Request(info["cover"], headers={"User-Agent": "demo-music-tagger/1.0"})
        cover.write_bytes(urllib.request.urlopen(request, timeout=60).read())
        print(f"Saved the album cover: {cover}")
    print(f"{'Would tag' if dry else 'Tagged'} {total} tracks: {info['artist']} – {info['album']}")


if __name__ == "__main__":
    main()
