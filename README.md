# Scenka – animowane tapety dla macOS

Natywna aplikacja (Swift, AppKit, Metal, AVFoundation, WebKit) rysująca animowane sceny
na pulpicie, pod ikonami, na każdym monitorze i w każdym Space. Sceny wideo działają też
na ekranie blokady i jako wygaszacz, tak jak tapety Apple. Plan i decyzje są w
[docs/PLAN.md](docs/PLAN.md).

Autor: **s3ga** ([s3ga@cyber7.eu](mailto:s3ga@cyber7.eu)) · licencja [MIT](LICENSE) ·
kod i pomysły z innych projektów: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Budowanie i uruchamianie

Wystarczą Command Line Tools (Xcode nie jest potrzebny).

```bash
scripts/build.sh --install --run  # buduje, kopiuje do ~/Applications i uruchamia
scripts/build.sh --run            # tylko build/Scenka.app
```

Najlepiej trzymać jedną kopię w `~/Applications`: system zapamiętuje ścieżkę rozszerzenia
tapet, a `--install` wyrejestrowuje kopię z `build/`.

Ikona ✨📺 w pasku menu: wybór sceny i presetu (dla wszystkich monitorów albo jednego),
dopasowanie obrazu sceny wideo, pauza (⌘P), następna scena (⌘N), „Biblioteka…” (⌘L),
„Dodaj z YouTube…” (⌘I), energia, folder scen, autostart, „O Scence”.

Sceny w menu są pogrupowane. Animacje (Matrix, Soft Motion) i „Filmy Apple” są na
górze, a Twoje filmy trafiają do podmenu według źródła: „YouTube (N)”, „Na żywo (N)”,
„Moje filmy (N)”, „Filmy z sieci (N)”, z miniaturami. Dziesięć importów to jedna
pozycja w menu, a nie dziesięć.

## Biblioteka (⌘L)

Okno z kartami wszystkich scen: po lewej źródła (Animacje, Filmy Apple, YouTube, Na
żywo, Moje filmy) z liczbą scen, u góry wyszukiwarka, a przy kilku monitorach wybór
monitora. Kliknięcie karty ustawia tapetę. Prawy przycisk daje dopasowanie obrazu
(wypełnij albo cały kadr na rozmytym tle), pobranie albo usunięcie filmu Apple, stronę
źródła, „Pokaż w Finderze” i usunięcie własnej sceny do Kosza.

- Każdy preset Matrixa i Soft Motion ma własną kartę z podglądem. Sceny Metal renderują
  się poza ekranem w kilka milisekund. Strony WebGL grają po ok. 6 s w ukrytym oknie
  pod tapetą. Podglądy czekają w `Cache/Thumbnails` i odnawiają się po zmianie sceny.
- „Filmy Apple” to cały katalog z macOS (156 filmów: krajobrazy, miasta, pod wodą,
  Ziemia z kosmosu) z polskimi nazwami systemu. Ikona chmurki oznacza, że film pobierze
  się przy wyborze.
- Plik wideo upuszczony na okno (albo „Dodaj film z dysku…”) otwiera okno importu z tym
  plikiem: fragment, tytuł i dopasowanie do ekranu jak przy YouTube.

## Sceny

Wbudowane:

- **Matrix (Metal)**: natywny shader z presetami (klasyczny, czerwona/niebieska pigułka,
  złoty, fiolet, binarny, ulewa, spokojny). Około 7–11% jednego rdzenia.
- **Matrix (WebGL)**: [Rezmason/matrix](https://github.com/Rezmason/matrix) (MIT),
  12 wersji (klasyczna, 3D, Resurrections, Operator, Megacity…). Około 20–30% jednego rdzenia.
- **Soft Motion**: dwa miękkie światła krążące po elipsie (port z Wallnetic, MIT), presety
  Laguna, Żar, Zorza. Poniżej 1% jednego rdzenia.
- **Filmy Apple (Aerial)**: w menu pięć ujęć (zorza, Hongkong, meduzy z Palau, jezioro
  Tahoe, Islandia) i filmy już pobrane, w bibliotece cały katalog 156 filmów, który
  macOS trzyma na dysku. Film pobiera się z serwerów Apple przy pierwszym wyborze
  (300 MB – 1,3 GB) do `Cache/Aerials`. Każdy pobrany film trafia też do Ustawień
  systemowych (ekran blokady, wygaszacz).

Własne sceny trafiają do `~/Library/Application Support/Scenka/Scenes/<id>/`, każda
z plikiem `scene.json`, który opisano w [docs/PLAN.md](docs/PLAN.md). Biblioteka
odświeża się sama, gdy dodasz albo usuniesz folder.

## Import z YouTube i z plików

Potrzebne są `yt-dlp` i `ffmpeg` (Homebrew).

**Z menu: „Dodaj z YouTube…” (⌘I).** Wklej link (YouTube, Vimeo i wszystko, co zna yt-dlp;
link ze schowka wpisuje się sam) i naciśnij Sprawdź. Wybierasz fragment od–do, tytuł i
dopasowanie do ekranu na dwóch podglądach w proporcjach Twojego monitora: „wypełnij”
z suwakiem kadru albo „cały kadr na rozmytym tle”. Czarne pasy wtopione w film podgląd
od razu pomija, tak jak zrobi to import. Transmisję na żywo okno rozpoznaje samo i dodaje
jako scenę bez pobierania.

**Z przeglądarki.** W oknie importu „Z przeglądarki…” › „Kopiuj kod zakładki”, potem nowa
zakładka w przeglądarce z tym kodem jako adresem. Kliknięta podczas oglądania otwiera
okno importu z linkiem i bieżącym momentem filmu jako początkiem. Import i tak trzeba
potwierdzić, a sam link (`scenka://import?url=…&t=…`) niczego nie pobiera.

**Z terminala:**

```bash
S=~/Applications/Scenka.app/Contents/MacOS/Scenka
$S --import "https://www.youtube.com/watch?v=…" --set                 # cały film
$S --import "<url>" --from 1:23 --to 1:53 --fit blur --set            # fragment, cały kadr
$S --import ~/Movies/plaża.mov --anchor-y 0.3 --title "Plaża"         # plik z dysku
```

Z filmów dłuższych niż 5 minut fragment jest wycinany wprost ze strumienia, bez pobierania
całości. Import pobiera film, wycina czarne pasy, robi płynną pętlę (przenikanie końca w początek),
koduje do HEVC sprzętowo i dodaje scenę. `--fit fill|blur` to dopasowanie do ekranu 21:9
(wypełnij i przytnij albo cały kadr na rozmytym tle), `--anchor-y` to kadr (0 = góra).

## Transmisje na żywo

Scena `kind: stream` (np. dodana z linku `https://www.youtube.com/@sen/live`) gra strumień
HLS przez AVPlayer, bez pobierania. Do czasu startu pokazuje miniaturę, po pauzie wraca do
bieżącego momentu, a adres (YouTube unieważnia go po kilku godzinach) odświeża co 4 h i po
każdym zerwaniu. Link do strony kanału `/live` działa dalej, gdy transmisja zacznie się od
nowa pod innym adresem.

## Ekran blokady i wygaszacz

W paczce jest rozszerzenie tapet systemowych (`ScenkaWallpaper.appex`, katalog `Extension/`).
W **Ustawienia systemowe › Tapeta** jest sekcja „Scenka”:

1. Wybierz **„Jak na pulpicie”**: ekran blokady i wygaszacz pokazują wtedy to samo, co
   Scenka na pulpicie, i zmieniają się razem z nią. Możesz też wybrać konkretną pozycję:
   własny import, pobrany film Apple albo nagraną animację.
2. Włącz „Pokaż jako wygaszacz ekranu”, żeby ten sam obraz był wygaszaczem.

Rozszerzenie gra tylko pliki wideo, więc animacje Metal (Matrix, Soft Motion) Scenka nagrywa
do pętli: 30 s w natywnej rozdzielczości ekranu (na Dellu 5120×2160), 30 kl./s, HEVC,
z płynnym przejściem końca w początek. Robi to sama ok. 10 s po wybraniu animacji na
pulpicie, bez okna i bez wpływu na tapetę. Matrix nagrywa się w ok. 11 s i zajmuje ok.
55 MB, a w `Baked/` zostaje 8 ostatnich nagrań. Nagrywanie wyłączysz w menu
„Ekran blokady i wygaszacz”. Konkretny preset nagrasz też z biblioteki (prawy przycisk
na karcie, kłódka oznacza nagraną). Strony WebGL i transmisje na żywo nie mają jeszcze
nagrania: przy nich „Jak na pulpicie” zostaje przy poprzedniej scenie.

Pulpit dalej rysuje aplikacja (może tam być inna scena, np. Matrix). Kiedy okno Scenki
zakrywa pulpit, rozszerzenie wstrzymuje swoją kopię filmu i gra tylko na ekranie blokady
i w wygaszaczu. Filmy Apple w 240 kl./s rozszerzenie dekoduje w około 60 kl./s (pomija
najwyższe warstwy czasowe HEVC), więc kosztują ¼ mocy dekodera.

Gdy rozszerzenie się zatnie albo w Ustawieniach widać stary podgląd:

```bash
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/Scenka.app
killall WallpaperAgent   # system sam go uruchomi; tapeta mignie
```

## Sterowanie linkami

```bash
open -g "scenka://set?id=matrix-webgl&preset=3d"
open -g "scenka://set?id=matrix-metal&preset=red&display=<UUID>"
open -g "scenka://set?shot=HK_B005_C011"   # dowolny film z katalogu Apple
open "scenka://library?section=apple"      # biblioteka (apple, youtube, live, files, animations)
open -g "scenka://pause"     # też: resume, toggle, next, reload
open -g "scenka://fps?value=30"
open -g "scenka://snapshot"  # migawki do ~/Library/Application Support/Scenka/Cache/Snapshots
```

## Zapora sieciowa (LuLu)

Pobieranie filmów Apple, transmisje na żywo i miniatury idą z procesu Scenki, więc zapora
w stylu LuLu musi go przepuścić (Scenka łączy się z serwerami Apple i YouTube/Google).
yt-dlp i ffmpeg mają własne reguły. Po każdym przebudowaniu podpis ad-hoc się zmienia,
więc LuLu może zapytać ponownie.

## Energia

Tapeta wstrzymuje się przy zablokowanym ekranie, uśpieniu, wygaszaczu, przełączeniu
użytkownika, aplikacji na pełnym ekranie, w trybie niskiego zużycia energii i przy wysokiej
temperaturze. Opcjonalnie także na baterii, gdzie domyślnie działa w 30 kl./s. Opcja
„Graj przy zablokowanym ekranie” jest przydatna, gdy korzystasz z Maca zdalnie, a lokalny
ekran zasłania kurtyna.

## Diagnostyka

```bash
/usr/bin/log stream --info --predicate 'subsystem == "local.scenka.app"'
/usr/bin/log stream --info --predicate 'subsystem == "local.scenka.app" AND category == "extension"'
```

(W zsh trzeba podać pełną ścieżkę `/usr/bin/log`, bo `log` to wbudowane polecenie powłoki.)
