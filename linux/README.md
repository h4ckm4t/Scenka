# Scenka na Linuksa

Animowane tapety pod oknami: deszcz kodu z Matrixa (8 wariantów) i Soft Motion (3) rysowane
na żywo oraz filmy w pętli, z dysku albo z YouTube. To wczesna wersja: okno biblioteki
i paczka `.deb` są w [planie](../docs/PLAN.md).

**Gdzie działa:** COSMIC (Pop!_OS 24.04) i inne pulpity Wayland z protokołem
`wlr-layer-shell`, np. Sway i Hyprland (tam wyłącz inny program z tapetą, bo może zasłonić
Scenkę). W GNOME nie zadziała, bo nie ma tego protokołu. Potrzebna jest karta graficzna
z OpenGL ES 3.

## Użycie

```bash
scenka set matrix/red         # pokaż scenę i zapamiętaj ją; tapeta działa w tle
scenka set film.mp4           # plik wideo bez dodawania do biblioteki
scenka stop                   # wyłącz tapetę
scenka list                   # animacje z wariantami i filmy z biblioteki
scenka autostart on           # uruchamiaj przy logowaniu
scenka doctor                 # system, pulpit i karta graficzna, gdy coś nie działa
```

Filmy z YouTube, Vimeo i innych stron obsługiwanych przez yt-dlp:

```bash
scenka add https://www.youtube.com/watch?v=… --set
scenka add https://www.youtube.com/watch?v=… --from 1:23 --to 1:45 --title "Ocean"
scenka add film.mkv --fit whole      # cały kadr na rozmytym tle zamiast wypełnienia
scenka remove yt-…                   # usuń z biblioteki
```

Import wycina fragment, usuwa czarne pasy, robi płynną pętlę i zapisuje film H.264 do 4K
i 60 kl./s. Koduje karta NVIDIA, a gdy jej nie ma, procesor. Potrzebny jest `ffmpeg` z systemu. Najnowszy yt-dlp
i deno (yt-dlp potrzebuje go do YouTube) Scenka pobiera sama z GitHuba do swojego folderu,
sprawdza ich sumy SHA-256 i raz w tygodniu szuka nowszego yt-dlp. Filmy leżą
w `~/.local/share/scenka/Scenes`, w tym samym formacie co na Macu.

Do testów: `scenka run [SCENA] --stats` uruchamia tapetę w terminalu, a
`scenka render matrix obraz.png --size 3840x1600` zapisuje jedną klatkę.

`--stats` wypisuje co 5 sekund liczbę klatek i czas ich przygotowania. Gdy karta graficzna
jest niedostępna, rysuje procesor, najwyżej 10 kl./s. Na NVIDII najczęstszy powód to
aktualizacja sterownika bez ponownego uruchomienia komputera; `scenka doctor` to pokaże.

## Budowanie

```bash
sudo apt install build-essential pkg-config libwayland-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
curl --proto '=https' -sSf https://sh.rustup.rs | sh   # Rust, jeśli go nie ma
cd linux && cargo build --release                      # target/release/scenka
```

Testy: `cargo test`. Shadery są w `shaders/`; muszą dawać ten sam obraz co pliki `.metal`
w `Resources/Scenes/`, z których biorą też parametry i warianty (`scene.json`).

Licencja MIT. Czcionki w `assets/` to wycinki Noto (SIL OFL, zob. `assets/OFL.txt`).
