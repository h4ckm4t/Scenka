# Scenka na Linuksa

Animowane tapety rysowane na żywo pod oknami: deszcz kodu z Matrixa (8 wariantów) i Soft
Motion (3). To wczesna wersja: filmy, YouTube i okno biblioteki są w [planie](../docs/PLAN.md).

**Gdzie działa:** COSMIC (Pop!_OS 24.04) i inne pulpity Wayland z protokołem
`wlr-layer-shell`, np. Sway i Hyprland. W GNOME nie zadziała, bo nie ma tego protokołu.
Potrzebna jest karta graficzna z OpenGL ES 3.

## Użycie

```bash
scenka run                    # Matrix Klasyczny na wszystkich monitorach, Ctrl+C kończy
scenka run matrix/red         # inny wariant
scenka run soft-motion/ember --fps 30
scenka list                   # wszystkie sceny i warianty
scenka render matrix obraz.png --size 3840x1600   # jedna klatka do pliku
scenka doctor                 # system, pulpit i karta graficzna, gdy coś nie działa
```

`--stats` wypisuje co 5 sekund liczbę klatek i czas ich przygotowania. Gdy karta graficzna
jest niedostępna, rysuje procesor, najwyżej 10 kl./s. Na NVIDII najczęstszy powód to
aktualizacja sterownika bez ponownego uruchomienia komputera; `scenka doctor` to pokaże.

## Budowanie

```bash
sudo apt install build-essential pkg-config libwayland-dev
curl --proto '=https' -sSf https://sh.rustup.rs | sh   # Rust, jeśli go nie ma
cd linux && cargo build --release                      # target/release/scenka
```

Testy: `cargo test`. Shadery są w `shaders/`; muszą dawać ten sam obraz co pliki `.metal`
w `Resources/Scenes/`, z których biorą też parametry i warianty (`scene.json`).

Licencja MIT. Czcionki w `assets/` to wycinki Noto (SIL OFL, zob. `assets/OFL.txt`).
