<p align="center"><img src="docs/images/icon.png" width="150" alt="Ikona Scenki: litera S z deszczu kodu"></p>

<h1 align="center">Scenka</h1>

<p align="center">
  <b>Animowane tapety dla macOS</b>: deszcz kodu z Matrixa, filmy Apple, fragmenty z YouTube<br>
  i transmisje na żywo na pulpicie, na ekranie blokady i jako wygaszacz.
</p>

<p align="center">
  <a href="#instalacja">Instalacja</a> ·
  <a href="#pierwsze-kroki">Pierwsze kroki</a> ·
  <a href="#sceny">Sceny</a> ·
  <a href="#import-z-youtube-i-z-plików">YouTube</a> ·
  <a href="#ekran-blokady-i-wygaszacz">Ekran blokady</a> ·
  <a href="#budowanie-ze-źródeł">Budowanie</a>
</p>

> **Linux:** powstaje wersja dla COSMIC (Pop!_OS): Matrix, Soft Motion, filmy z YouTube i okno biblioteki.
> Zobacz [linux/](linux/README.md).

> **In English:** Scenka is a native live-wallpaper app for macOS (Swift, AppKit, SwiftUI, Metal,
> AVFoundation, WebKit). It draws animated scenes under the desktop icons on every display:
> Matrix code rain (a native Metal shader and Rezmason's WebGL version), Apple's aerial films,
> clips imported from YouTube with seamless loops, and live streams. Through a wallpaper
> extension the same picture also runs on the lock screen and as the screen saver. The
> interface is in Polish. MIT licence.

![Matrix (Metal) na monitorze 21:9](docs/images/matrix-desktop.jpg)

## Co potrafi

- **Tapeta pod ikonami pulpitu** na każdym monitorze i w każdym Space, z płynnym przejściem
  przy zmianie sceny. Kliknięcia trafiają do pulpitu, ikony działają jak zwykle.
- **Matrix na dwa sposoby:** natywny shader Metal (8 presetów, ok. 7–11% jednego rdzenia) i
  [Rezmason/matrix](https://github.com/Rezmason/matrix) w WebGL (12 wersji: klasyczna, 3D,
  Resurrections, Megacity, Trinity, Morpheus…).
- **Filmy Apple:** cały katalog 156 ujęć z macOS (krajobrazy, miasta, pod wodą, Ziemia z
  kosmosu) z polskimi nazwami. Film pobiera się z serwerów Apple przy pierwszym wyborze.
- **YouTube i pliki:** wklejasz link (YouTube, Vimeo i wszystko, co zna yt-dlp) albo upuszczasz
  plik. Wybierasz fragment, kadr na ekranie 21:9 albo 16:9, a Scenka robi płynną pętlę w HEVC.
  Cały film może też grać prosto z sieci: rusza od razu, a w tle zapisuje się na dysku w 4K.
- **Shadery ze Shadertoy:** link (przez oficjalne API, z Twoim darmowym kluczem) albo wklejony
  kod, z podglądem przed dodaniem. Bufory A–D, tekstury i kursor jako iMouse.
- **Tapety ze stron:** MoeWalls i MotionBGs w oknie Scenki. Klikasz na stronie przycisk
  pobierania, a film trafia do zwykłego okna dodawania (kadr, pętla).
- **Filmy z Pixabay:** wyszukiwarka darmowych filmów (przyroda, miasta, kosmos, tła) z
  podglądem po najechaniu, pobieranie w 4K, z Twoim darmowym kluczem API.
- **Transmisje na żywo:** YouTube Live i kamery internetowe grają bez pobierania, na przykład
  Ziemia z ISS.
- **Ekran blokady i wygaszacz:** pozycja „Jak na pulpicie” w Ustawieniach systemowych pokazuje
  to samo co pulpit. Animacje Metal Scenka sama nagrywa do pętli wideo.
- **Biblioteka** z podglądami wszystkich scen, wyszukiwarką i przeciąganiem plików.
- **Nakładki:** zegar, data i pogoda na tapecie, pod ikonami. Na Matrixie świecą w kolorze
  deszczu kodu, na filmach wyglądają jak zegar na ekranie blokady.
- **Animacje reagują na kursor:** Matrix budzi się wokół kursora, Soft Motion niesie za nim
  światło. Tylko nad gołym pulpitem.
- **Efekty obrazu:** przyciemnienie i rozmycie, osobno dla każdej sceny, np. przygaszony
  jasny film Apple przy zwykłym Matrixie.
- **Ustawienia (⌘,)** z przełącznikami nakładek, efektów, energii, ekranu blokady i miejsca
  na filmy.
- **Oszczędzanie energii:** pauza przy blokadzie, uśpieniu, wygaszaczu, aplikacji na pełnym
  ekranie, w trybie niskiego zużycia energii i przy wysokiej temperaturze. Na baterii
  animacje grają w 30 kl./s.
- **Sterowanie linkami `scenka://`** z Terminala, Skrótów i przeglądarki.

## Instalacja

Wymagania: Mac z procesorem Apple (M1 lub nowszy) i macOS 15 lub nowszy. Ekran blokady
i wygaszacz działają od macOS 26. Import z YouTube i z plików potrzebuje
[yt-dlp](https://github.com/yt-dlp/yt-dlp) i [ffmpeg](https://ffmpeg.org) (`brew install yt-dlp ffmpeg`).

### Gotowa aplikacja (DMG)

1. Pobierz `Scenka-<wersja>.dmg` z [Releases](https://github.com/h4ckm4t/Scenka/releases/latest)
   i przeciągnij Scenkę do folderu Aplikacje.
2. Scenka nie jest podpisana kontem Apple Developer, więc za pierwszym razem macOS jej nie
   otworzy. Zdejmij znacznik „pobrane z internetu” i uruchom ją zwyczajnie:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Scenka.app
   ```

   Można też spróbować ją otworzyć, a potem w **Ustawienia systemowe › Prywatność i ochrona**
   kliknąć „Otwórz mimo to”. Polecenie `xattr` obejmuje jednak także rozszerzenie ekranu
   blokady, więc jest pewniejsze.

### Ze źródeł, jednym poleceniem

Skrypt sprawdza Command Line Tools (w razie potrzeby otwiera ich instalator), instaluje
yt-dlp i ffmpeg przez Homebrew, pobiera źródła, buduje Scenkę i kopiuje ją do
`~/Applications`. Aplikacja zbudowana na Twoim Macu otwiera się bez ostrzeżeń. Ponowne
uruchomienie skryptu aktualizuje Scenkę.

```bash
curl -fsSL https://raw.githubusercontent.com/h4ckm4t/Scenka/main/scripts/install.sh | zsh
```

Wolisz najpierw przeczytać skrypt? Jest w [scripts/install.sh](scripts/install.sh).

## Pierwsze kroki

Scenka to ikona ✨📺 w pasku menu. Tam wybierasz scenę i preset (dla wszystkich monitorów
albo jednego), dopasowanie obrazu, pauzę (⌘P), następną scenę (⌘N), bibliotekę (⌘L),
import z YouTube (⌘I), nakładki, opcje energii i autostart. Wszystkie przełączniki są też
w oknie **Ustawienia… (⌘,)**.

Animacje (Matrix, Soft Motion) i Filmy Apple są w menu na górze. Twoje filmy trafiają do
podmenu według źródła: „YouTube (N)”, „Na żywo (N)”, „Moje filmy (N)”. Dziesięć importów to
jedna pozycja w menu, a nie dziesięć.

### Biblioteka (⌘L)

![Biblioteka Scenki: animacje](docs/images/library-animations.png)

Po lewej są źródła z liczbą scen, u góry wyszukiwarka, a przy kilku monitorach wybór monitora.
Kliknięcie karty ustawia tapetę. Pod prawym przyciskiem są: dopasowanie obrazu, pobranie albo
usunięcie filmu Apple, strona źródła, „Pokaż w Finderze”, nagranie animacji na ekran blokady
i usunięcie własnej sceny do Kosza. Plik wideo upuszczony na okno otwiera import.

![Biblioteka Scenki: filmy Apple](docs/images/library-apple.png)

## Sceny

**Matrix (Metal):** natywny shader z lustrzanymi znakami katakana, poświatą i presetami
kolorów. Rysuje go karta graficzna w rozdzielczości ekranu, kosztuje ok. 7–11% jednego
rdzenia.

![Presety Matrix (Metal)](docs/images/matrix-metal.jpg)

**Matrix (WebGL):** [Rezmason/matrix](https://github.com/Rezmason/matrix) (MIT), dołączony do
aplikacji i działający offline. To najwierniejsza wersja z filmu i jej warianty, ok. 20–30%
jednego rdzenia.

![Wersje Matrix (WebGL)](docs/images/matrix-webgl.jpg)

**Soft Motion:** dwa miękkie światła krążące po elipsie, port z
[Wallnetic](https://github.com/fatihkan/wallnetic) (MIT). Poniżej 1% jednego rdzenia.

![Presety Soft Motion](docs/images/soft-motion.jpg)

**Filmy Apple:** w menu jest pięć ujęć (zorza, Hongkong, meduzy z Palau, jezioro Tahoe,
Islandia) i filmy już pobrane, a w bibliotece cały katalog. Film pobiera się z serwerów Apple
przy pierwszym wyborze (300 MB – 1,3 GB) do `~/Library/Application Support/Scenka/Cache/Aerials`.
Oryginały mają 240 kl./s, ale AVPlayer dekoduje tylko pokazywane klatki.

**Własne sceny** to foldery w `~/Library/Application Support/Scenka/Scenes/<id>/`, każdy
z plikiem `scene.json`. Format opisano w [docs/PLAN.md](docs/PLAN.md). Biblioteka odświeża się
sama, gdy dodasz albo usuniesz folder.

## Import z YouTube i z plików

<img src="docs/images/import.png" width="520" align="right" alt="Okno importu: fragment i dopasowanie do ekranu 21:9">

**Z menu: „Dodaj z YouTube…” (⌘I).** Wklej link (link ze schowka wpisuje się sam) i naciśnij
Sprawdź. Wybierasz fragment od–do i tytuł. Na dwóch podglądach w proporcjach Twojego monitora
porównujesz „wypełnij ekran” z suwakiem kadru oraz „cały kadr na rozmytym tle”.

Import pobiera tylko potrzebny fragment i wycina czarne pasy. Koniec pętli przenika
w początek, więc szwu nie widać. Film jest kodowany sprzętowo do HEVC i trafia do
biblioteki. Transmisję na żywo okno rozpoznaje samo i dodaje jako scenę bez pobierania.

**Cały film z sieci.** W oknie importu przełącz „Sposób” na „Cały film z sieci”. Film rusza
od razu ze strumienia YouTube, a jakość sama rośnie do 1080p w kilka sekund. W tle Scenka
zapisuje go na dysku w najlepszej jakości, jaką Mac dekoduje sprzętowo: AV1 do 4K na M3
i nowszych, a na starszych H.264 do 1080p. Po pierwszej pętli film gra już z dysku, czyli
bez sieci, w pełnej rozdzielczości i także na ekranie blokady. Sześciominutowy film NASA
w 4K zajmuje ok. 200 MB.

Kopie zajmują razem najwyżej 20 GB (`streamCacheGB` w `config.json`). Gdy brakuje miejsca,
znikają najdawniej oglądane. Film większy niż połowa limitu gra zawsze z sieci, a usunięcie
sceny usuwa też jej kopię. Podpis w bibliotece pokazuje stan: „na dysku”, „zapisuję 42%”
albo „z sieci”. Bez zapisu na dysku każda pętla pobiera film od nowa i film nie trafia na
ekran blokady.

**Z dysku.** Upuść plik na okno biblioteki albo wybierz „Dodaj film z dysku…”. Dostajesz te
same podglądy i opcje.

**Z przeglądarki.** W oknie importu wybierz „Z przeglądarki…” › „Kopiuj kod zakładki” i dodaj
zakładkę z tym kodem jako adresem. Kliknięta podczas oglądania filmu otwiera okno importu
z linkiem, a bieżący moment filmu staje się początkiem. Import i tak trzeba potwierdzić.

<br clear="right">

Pierwszy film, który trafił na tapetę Scenki:
**[Mr Klusek outro 2025](https://www.youtube.com/watch?v=d-ZdJmGTPrE)**. Zajrzyj na YouTube! 🎬

**Z terminala:**

```bash
S=/Applications/Scenka.app/Contents/MacOS/Scenka   # albo ~/Applications/…
$S --import "https://www.youtube.com/watch?v=…" --set                 # cały film
$S --import "<url>" --from 1:23 --to 1:53 --fit blur --set            # fragment, cały kadr
$S --import "<url>" --stream --set                                    # cały film z sieci
$S --import ~/Movies/plaża.mov --anchor-y 0.3 --title "Plaża"         # plik z dysku
```

`--fit fill|blur` to dopasowanie (wypełnij i przytnij albo cały kadr na rozmytym tle),
`--anchor-y` to kadr (0 = góra), `--stream` gra film z sieci (z `--no-cache` bez kopii na
dysku). Z filmów dłuższych niż 5 minut fragment jest wycinany wprost
ze strumienia, bez pobierania całości.

Import z YouTube jest przeznaczony do użytku prywatnego. Szanuj prawa autorów filmów.

## Shadery ze Shadertoy

Menu › „Dodaj shader ze Shadertoy…” (albo „Dodaj shader…” w bibliotece) otwiera okno
z dwiema drogami:

- **Link:** wklejasz `https://www.shadertoy.com/view/…`, a Scenka pobiera shader przez
  [oficjalne API](https://www.shadertoy.com/howto) razem z teksturami i miniaturą. API wymaga
  darmowego klucza: zaloguj się na shadertoy.com i utwórz aplikację w
  [Your Apps](https://www.shadertoy.com/myapps). Klucz wpisujesz raz (w oknie albo
  w Ustawieniach) i trafia do pęku kluczy macOS. Przez API działają tylko shadery, które
  autor opublikował jako „Public + API”.
- **Wklejony kod:** kod z zakładki Image (funkcja `mainImage`) dla pozostałych shaderów.

Przed dodaniem widzisz podgląd na żywo i ewentualne błędy kompilacji. Shader trafia do
biblioteki w sekcji „Shadery” z autorem i licencją (domyślna licencja Shadertoy to
CC BY-NC-SA 3.0, czyli do użytku niekomercyjnego, z podaniem autora).

Shader gra offline we wspólnym odtwarzaczu WebGL2 Scenki (`Resources/Web/shadertoy.js`):
bufory A–D, tekstury, klawiatura (nic nie wciśnięte), `iMouse` za kursorem nad pulpitem.
Muzyka, wideo, kamera, cubemapy i tekstury 3D są czarne. Obraz startuje w 3/4 rozdzielczości
i sam maleje (do 1/3), gdy shader nie nadąża z klatkami. Shadery nie trafiają jeszcze na
ekran blokady (to przyjdzie z nagrywaniem scen WebGL).

## Tapety ze stron

Menu › „Tapety ze stron (MoeWalls, MotionBGs)…” (albo „Tapety ze stron…” w bibliotece)
otwiera [MoeWalls](https://moewalls.com) i [MotionBGs](https://motionbgs.com) w oknie Scenki.
Wybierasz tapetę i klikasz na jej stronie przycisk pobierania („Download Wallpaper”, „4K”).
Scenka zapisuje film w pamięci podręcznej i otwiera okno „Dodaj tapetę”: kadr na ekranie
21:9, płynna pętla, tytuł ze strony. Tapeta trafia do sekcji „Tapety ze stron” z linkiem
do swojej strony, a pobrany plik znika po dodaniu (nieużyty po dobie). Link do MoeWalls lub
MotionBGs wklejony w okno importu z YouTube też otwiera to okno.

Scenka nie przeszukuje tych stron sama: widzi tylko to, co sam pobierzesz. Okno zostaje
na tych dwóch stronach (przejście gdzie indziej, zwykle w reklamę, zatrzymuje z informacją
i przyciskiem „Otwórz w przeglądarce”), nie otwiera wyskakujących okien innych stron
i po zamknięciu nie pamięta ciasteczek ani historii, więc strona za każdym razem pyta
o zgodę na ciasteczka. Pobiera tylko pliki wideo (mp4, mov, webm, mkv, m4v) do 3 GB.

Większość tapet z tych stron to fan-art gier i anime bez podanej licencji: używaj ich
prywatnie. Scenka zapisuje w scenie licencję „nieznana”.

## Filmy z Pixabay

Menu › „Filmy z Pixabay…” (albo „Filmy z Pixabay…” w bibliotece) otwiera wyszukiwarkę
darmowych filmów z [Pixabay](https://pixabay.com/videos/). Szukasz po polsku, wybierasz
kategorię (tła, przyroda, miejsca, kosmos…) i kolejność. Bez słów i kategorii okno pokazuje
wybór redakcji Pixabay. Po najechaniu karta odtwarza podgląd, a kliknięcie pobiera film
w 4K (albo w 1080p, gdy 4K nie ma) i otwiera okno „Dodaj film z Pixabay”: kadr, pętla,
dodanie. Film trafia do sekcji „Pixabay” z autorem i linkiem.

API wymaga darmowego klucza: zaloguj się na pixabay.com i otwórz
[pixabay.com/api/docs](https://pixabay.com/api/docs/), klucz jest przy parametrze `key`.
Wpisujesz go raz (w oknie albo w Ustawieniach) i trafia do pęku kluczy macOS. Zgodnie
z zasadami Pixabay Scenka trzyma wyniki wyszukiwania przez dobę w pamięci podręcznej,
pokazuje, skąd są filmy, i pobiera tylko te, które klikniesz. Filmy są na
[licencji Pixabay](https://pixabay.com/service/license-summary/): za darmo, także bez
podawania autora.

## Transmisje na żywo

Scena `kind: stream`, np. dodana z linku `https://www.youtube.com/@NASA/live`, gra strumień HLS
przez AVPlayer, bez pobierania. Zanim strumień ruszy, widać miniaturę. Po pauzie scena wraca
do bieżącego momentu. Adres strumienia odświeża się co 4 godziny i po każdym zerwaniu, bo
YouTube unieważnia go po kilku godzinach. Link do strony kanału `/live` działa dalej, gdy
transmisja zacznie się od nowa pod innym adresem. Zwykły film z YouTube może grać z sieci
w pętli tak samo, zob. „Cały film z sieci”.

## Ekran blokady i wygaszacz

W aplikacji jest rozszerzenie tapet systemowych (`ScenkaWallpaper.appex`). W **Ustawienia
systemowe › Tapeta** pojawia się sekcja „Scenka”:

1. Wybierz **„Jak na pulpicie”**. Ekran blokady i wygaszacz pokazują wtedy to samo co pulpit
   i zmieniają się razem z nim. Możesz też wybrać konkretną pozycję: własny import, pobrany
   film Apple albo nagraną animację.
2. Włącz „Pokaż jako wygaszacz ekranu”.

Rozszerzenie gra tylko pliki wideo. Dlatego animacje Metal (Matrix, Soft Motion) Scenka
nagrywa do pętli: 30 s w natywnej rozdzielczości ekranu, 30 kl./s, HEVC, z płynnym przejściem
końca w początek. Nagrywanie rusza samo ok. 10 s po wybraniu animacji i nie wpływa na tapetę.
Na ekranie 5120×2160 trwa ok. 11 s, a nagranie zajmuje ok. 55 MB. Każda animacja ma jedno
nagranie (najwyżej 24). Żeby wszystkie warianty Matrixa (Metal) i Soft Motion od razu były
na liście tapet i wygaszaczy, wybierz w menu „Ekran blokady i wygaszacz” › „Nagraj wszystkie
animacje” (11 nagrań, ok. 600 MB, ok. 2 minuty w tle). Pojedynczą animację nagrasz z menu
kontekstowego jej karty w bibliotece. Nagrywanie z pulpitu wyłączysz w tym samym menu. Strony WebGL i transmisje na żywo
nie mają jeszcze nagrania, więc przy nich „Jak na pulpicie” zostaje przy poprzedniej scenie.
Cały film z sieci trafia na ekran blokady, gdy tylko jego kopia zapisze się na dysku.

Gdy okno Scenki zakrywa pulpit, rozszerzenie wstrzymuje swoją kopię i gra tylko na ekranie
blokady i w wygaszaczu. Filmy Apple w 240 kl./s dekoduje w ok. 60 kl./s.

**Ekran logowania po włączeniu Maca (FileVault):** widać na nim klatkę ostatniej tapety, ale
bez animacji. Przed wpisaniem hasła dysk jest jeszcze zaszyfrowany i żadna aplikacja nie
działa, więc macOS pokazuje tylko zapisany wcześniej obrazek. Po zmianie sceny Scenka prosi
o nowy, a macOS zapisuje go przy najbliższym wygaszeniu ekranu, blokadzie albo zamknięciu
Ustawień. Działa to przy wybranej pozycji „Jak na pulpicie”.

Po aktualizacji Scenka przy pierwszym starcie sama odświeża systemowy proces tapet
(WallpaperAgent), żeby ekran blokady wczytał nową wersję. Tapeta może wtedy raz mignąć.

Gdy rozszerzenie się zatnie albo w Ustawieniach widać stary podgląd:

```bash
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Scenka.app
killall WallpaperAgent   # system sam go uruchomi, tapeta mignie
```

## Sterowanie linkami

```bash
open -g "scenka://set?id=matrix-webgl&preset=3d"
open -g "scenka://set?id=matrix-metal&preset=red&display=<UUID>"
open -g "scenka://set?shot=HK_B005_C011"   # dowolny film z katalogu Apple
open "scenka://library?section=apple"      # biblioteka (apple, youtube, live, files, shaders, sites…)
open -g "scenka://pause"                   # też: resume, toggle, next, reload
open -g "scenka://fps?value=30"
open -g "scenka://effects?dim=0.4&blur=0.5"   # efekty sceny na pulpicie (0–1)
open "scenka://shadertoy?url=https://www.shadertoy.com/view/…"   # okno shaderów z linkiem
open "scenka://sites?url=https://motionbgs.com/…"   # okno stron z tapetami na tej stronie
open "scenka://pixabay"                    # wyszukiwarka filmów z Pixabay
open -g "scenka://snapshot"                # migawki do …/Scenka/Cache/Snapshots
```

Link może otworzyć każda strona internetowa, więc linki robią tylko nieszkodliwe rzeczy:
przełączają sceny z biblioteki, zmieniają efekty obrazu, pauzują, robią migawkę. `scenka://import?url=…` tylko
wypełnia okno importu.

## Nakładki

Zegar z datą i pogoda leżą na tapecie, pod ikonami i oknami. Włączasz je w menu › Nakładki
albo w Ustawieniach (⌘,), tam też wybierasz róg ekranu i styl:

- **Według sceny:** na Matrixie zielona czcionka o stałej szerokości z poświatą w kolorze
  presetu, na filmach biała czcionka systemowa z cieniem.
- **Jak w Matrixie** albo **Systemowy:** jeden styl na każdej scenie.

Pogoda pochodzi z [Open-Meteo](https://open-meteo.com) (bez klucza i bez konta) i odświeża się
co 30 minut. Przy pierwszym włączeniu macOS pyta o zgodę na lokalizację; nazwę miejscowości
podaje mapa Apple. Do Open-Meteo trafia położenie zaokrąglone do ok. 1 km.

## Efekty obrazu

Każda scena (preset animacji, film Apple, Twój film) ma własne przyciemnienie (0–80%)
i rozmycie. Szybkie wartości są w menu › Efekty obrazu, suwaki w Ustawieniach (⌘,),
a w bibliotece pod prawym przyciskiem karty jest „Efekty obrazu…”. Karta z efektami ma
znaczek ◐. Efekty działają tylko na pulpicie: ekran blokady i wygaszacz pokazują czysty
obraz. Zegar i pogoda zostają ostre.

Linkiem: `open -g "scenka://effects?dim=0.4&blur=0.5"` ustawia efekty sceny, która jest
teraz na pulpicie (wartości 0–1).

## Kursor

Animacje Metal reagują na kursor nad gołym pulpitem: w Matrixie pod kursorem robi się
ciemniej, a znaki wokół niego jaśnieją i migoczą; Soft Motion niesie za kursorem trzecie,
jaśniejsze światło. Nad oknami, Dockiem i paskiem menu albo po 4 sekundach bez ruchu efekt
łagodnie znika. Scenka czyta tylko położenie kursora (bez kliknięć i klawiszy), więc nie
potrzebuje żadnych zgód. Wyłączasz to w menu › Efekty obrazu › „Animacje reagują na kursor”
albo w Ustawieniach. Nagrania na ekran blokady kursora nie pokazują.

## Energia

Tapeta wstrzymuje się przy zablokowanym ekranie, uśpieniu, wygaszaczu, przełączeniu
użytkownika, aplikacji na pełnym ekranie, w trybie niskiego zużycia energii i przy wysokiej
temperaturze. Opcjonalnie także na baterii, gdzie domyślnie gra w 30 kl./s. Opcja „Graj przy
zablokowanym ekranie” przydaje się, gdy korzystasz z Maca zdalnie, a lokalny ekran zasłania
kurtyna.

## Prywatność i sieć

Scenka nie zbiera żadnych danych i nic nie wysyła o Tobie. Z siecią łączy się tylko po filmy Apple (serwery Apple),
po filmy, miniatury, transmisje i filmy grane z sieci z YouTube (yt-dlp i sam proces
Scenki), przy włączonej pogodzie po prognozę z Open-Meteo, przy dodawaniu shadera do
Shadertoy (z Twoim kluczem API), w oknie „Filmy z Pixabay” do Pixabay (wyszukiwanie
z Twoim kluczem, miniatury, podglądy i wybrany film), a w oknie „Tapety ze stron” do
MoeWalls i MotionBGs (jak zwykła przeglądarka, z ich reklamami). Strony WebGL grają
offline. Zapora w stylu [LuLu](https://objective-see.org/products/lulu.html) musi przepuścić
Scenkę oraz yt-dlp i ffmpeg.

- **Lokalizacja:** tylko dla pogody i tylko po Twojej zgodzie. Do Open-Meteo trafia
  położenie zaokrąglone do dwóch miejsc po przecinku (ok. 1 km), a Scenka nigdzie go nie
  zapisuje.
- **Schowek:** okno importu wpisuje link ze schowka, ale od macOS 15.4 najpierw pyta system,
  czy w schowku jest adres. Inna zawartość schowka (hasło, wiadomość) nie jest czytana.
- **Logi:** tytuły filmów, adresy i ścieżki są w logach systemowych oznaczone jako prywatne,
  więc nie trafiają do archiwów diagnostycznych, które wysyłasz Apple albo dołączasz
  do zgłoszeń.
- **Linki `scenka://`:** nawet otwarte przez obcą stronę tylko przełączają sceny
  z biblioteki, pauzują albo wypełniają okno importu, którego i tak nie da się zatwierdzić
  bez kliknięcia.
- **Adresy do yt-dlp i ffmpeg:** tylko `http(s)://`, a yt-dlp dostaje je po `--`, więc
  żaden adres (także z pliku `scene.json`) nie zostanie odczytany jako opcja programu.
- **Sceny WebGL:** grają bez dostępu do sieci i widzą tylko pliki ze swojego folderu, także
  przez dowiązania symboliczne. Scena może poprosić o sieć w `scene.json`
  (`web.allowNetwork`), więc sceny z nieznanych źródeł traktuj jak programy.
- **Aplikacja** jest podpisana z hardened runtime (system nie wczyta do niej obcych
  bibliotek), a rozszerzenie ekranu blokady działa w piaskownicy i może tylko czytać
  folder Scenki i filmy Apple.

## Budowanie ze źródeł

Wystarczą Command Line Tools, Xcode nie jest potrzebny.

```bash
git clone https://github.com/h4ckm4t/Scenka.git && cd Scenka
scripts/build.sh --install --run   # buduje, kopiuje do ~/Applications i uruchamia
scripts/build.sh --run             # tylko build/Scenka.app
scripts/package.sh                 # dist/Scenka-<wersja>.dmg
swift scripts/make-icon.swift      # ikona (Resources/AppIcon.icns)
```

Najlepiej trzymać jedną kopię aplikacji: system zapamiętuje ścieżkę rozszerzenia tapet, a
`--install` wyrejestrowuje kopię z `build/`. Architektura, format scen i plan rozwoju są
w [docs/PLAN.md](docs/PLAN.md).

**Diagnostyka:**

```bash
/usr/bin/log stream --info --predicate 'subsystem == "local.scenka.app"'
/usr/bin/log stream --info --predicate 'subsystem == "local.scenka.app" AND category == "extension"'
```

(W zsh trzeba podać pełną ścieżkę `/usr/bin/log`, bo `log` to wbudowane polecenie powłoki.)

## Autor i licencja

Autor: **s3ga** ([s3ga@cyber7.eu](mailto:s3ga@cyber7.eu)). Licencja [MIT](LICENSE).

Pomysły wzięte z [Muro](https://github.com/MrRockySL/Muro),
[LiveWallpaperMacOS](https://github.com/thusvill/LiveWallpaperMacOS),
[Wallnetic](https://github.com/fatihkan/wallnetic) i
[Aerial](https://aerialscreensaver.github.io/). Kod pochodzi tylko z projektów na licencji MIT
(Aerial, Wallnetic, Rezmason/matrix), szczegóły w [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
Filmy Apple należą do Apple i są pobierane z serwerów Apple, tak jak robi to macOS.
