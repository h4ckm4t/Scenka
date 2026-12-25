# Scenka – animowane tapety dla macOS

Natywna aplikacja w Swift (AppKit + SwiftUI + Metal + AVFoundation + WebKit),
budowana bez Xcode (SwiftPM + skrypt składający `.app`).

## Decyzje (2026-12-23)

| Temat | Decyzja |
|---|---|
| Podejście | Własna aplikacja. Z czterech projektów bierzemy pomysły, a kod tylko z MIT (Aerial, Wallnetic, Rezmason/matrix). Muro (PolyForm Shield) i LiveWallpaperMacOS (GPL-3) służą tylko jako inspiracja. |
| Ekran blokady i wygaszacz | Tak (prywatne rozszerzenie `com.apple.wallpaper`, tak jak Aerial 4.1, Phosphene i Muro). Zbudowane bez Xcode: `swiftc` + punkt wejścia `_NSExtensionMain` + ręczne złożenie `.appex`. |
| Autor i licencja | s3ga <s3ga@cyber7.eu>, MIT. |
| Matrix | Oba od razu: natywny shader Metal i Rezmason/matrix (WebGL, MIT) z wariantami. |
| YouTube | Link wklejany w menu, kliknięcie w przeglądarce (bookmarklet z bieżącym czasem filmu), transmisje na żywo. |
| Interfejs | Pasek menu + okno biblioteki. |
| Źródła | Apple Aerials, Pexels/Pixabay, strony z tapetami (MoeWalls, MotionBGs, Wallpaper Engine), Shadertoy. |
| Dodatki | Nakładki, efekty obrazu, sceny interaktywne. |
| Ekran 21:9 | Przy każdym imporcie podgląd obu trybów na Twoim ekranie (wypełnij z wyborem kadru albo cały kadr z rozmytym tłem). Domyślnie zaznaczone jest wypełnienie. |

## Architektura

```
Scenka.app
 ├─ Silnik (WallpaperEngine)
 │   ├─ DisplayController × monitor → okno tuż pod ikonami pulpitu (wszystkie Spaces)
 │   ├─ Renderery: metal · web · video · stream
 │   └─ PowerMonitor: blokada, uśpienie, wygaszacz, pełny ekran (occlusion),
 │      Low Power Mode, bateria, temperatura
 ├─ Biblioteka scen (foldery + scene.json, obserwowane na żywo)
 ├─ Importery: YouTube/yt-dlp, pliki, transmisje live, Apple Aerials, Pexels/Pixabay…
 └─ UI: pasek menu, okno biblioteki, okno importu, link scenka://
```

### Scena = folder

```
~/Library/Application Support/Scenka/Scenes/<id>/
    scene.json      opis: rodzaj, plik wejściowy, parametry, presety, źródło, dopasowanie
    …               pliki sceny (video.mov, index.html, *.metal, miniatura)
```

Wbudowane sceny leżą w `Scenka.app/Contents/Resources/Scenes/`. Nowa scena (z importera
albo napisana ręcznie) to nowy folder i silnik od razu ją widzi.

Rodzaje (`kind`):

- `metal`: shader MSL kompilowany w locie. Atlas glifów i bloom zapewnia host.
  Parametry trafiają do shadera jako `PARAM_<klucz>`.
- `web`: strona HTML/WebGL w WKWebView przez własny schemat `scenka-scene://`.
  Domyślnie bez dostępu do sieci.
- `video`: plik HEVC w pętli bez przerw (AVPlayerLooper). Tryby `fill`
  (z kadrem `anchorX/anchorY`) i `fitBlur`.
- `stream`: transmisja HLS (np. YouTube Live przez yt-dlp, kamery internetowe).

### Import z YouTube (faza 2)

1. `yt-dlp -J` pobiera metadane (tytuł, długość, czy to transmisja live, miniatura).
2. Okno importu: zakres od–do, podgląd obu trybów dopasowania na proporcjach ekranu, kadr.
3. `yt-dlp --download-sections` pobiera tylko potrzebny fragment wideo (SDR, ≤ 2160p).
4. `ffmpeg`: przycięcie, pętla przez przenikanie (koniec przechodzi w początek), skalowanie,
   `hevc_videotoolbox` + `-tag:v hvc1`, `faststart`, bez dźwięku. Bitrate ok. 0,045 bpp.
5. Miniatura i klatka do tapety systemowej, potem zapis `scene.json` ze źródłem (URL, autor, zakres).
6. Transmisja live: `yt-dlp -g` daje adres HLS, który odtwarza AVPlayer. Adres jest
   odświeżany, bo wygasa po kilku godzinach.
7. Przeglądarka: bookmarklet otwiera `scenka://import?url=…&t=<bieżąca sekunda>`.

## Fazy

- [x] **Faza 1, silnik i Matrix** (2026-12-23): szkielet SwiftPM i budowanie `.app`, okna
  pulpitu na każdym monitorze, renderery metal/web/video, Matrix Metal (presety kolorów,
  zestawy glifów), Matrix WebGL (classic, 3D, Resurrections, Operator, Megacity…), pasek
  menu (scena, preset, monitor, pauza, energia), oszczędzanie energii, link `scenka://`,
  migawki do testów.
  - Pomiary na Apple M3 Max z monitorem 5120×2160: Metal 7–11% jednego rdzenia, WebGL 20–30%,
    pauza < 1%.
  - WebKit sam uznaje okno pod ikonami za zasłonięte (np. przy kurtynie pulpitu zdalnego)
    i przestaje rysować. Dlatego jego wykrywanie zasłonięcia jest wyłączone i o pauzie
    decyduje tylko silnik.
  - Migawka WebGL to `toDataURL` zaraz po klatce strony, bez kosztownego
    `preserveDrawingBuffer`.
- [ ] **Faza 2, YouTube i biblioteka:** okno importu (link, od–do, podgląd 21:9), pipeline
  yt-dlp + ffmpeg, transmisje live, bookmarklet, pliki lokalne (przeciągnij i upuść),
  okno biblioteki z miniaturami, klatka jako tapeta systemowa.
  - [x] Pipeline importu w `ScenkaCore/Import` i import z terminala (`Scenka --import`):
    metadane `yt-dlp -J`, cały film albo fragment wprost ze strumienia, usuwanie czarnych
    pasów (`cropdetect`), pętla przez przenikanie, HEVC sprzętowo, miniatura. Pierwszy
    import: film 19 s (4K VP9 → HEVC 3840×1564, 24 kl./s, ok. 10 s pracy).
  - [x] Dopasowanie obrazu w menu (wypełnij/cały kadr, kadr góra/środek/dół), usuwanie
    własnej sceny do Kosza.
  - [x] Okno importu (⌘I, SwiftUI): link ze schowka, sprawdzenie przez yt-dlp, od–do,
    tytuł, dwa podglądy dopasowania w proporcjach ekranu (pasy wycięte jak przy imporcie,
    suwak kadru), pętla, pasy, postęp i anulowanie. Miniatura przez yt-dlp, gdy zapora
    blokuje aplikację.
  - [x] Zakładka do przeglądarki i `scenka://import?url=…&t=…` (okno wypełnione, import
    wymaga kliknięcia; samo sprawdzenie tylko dla znanych serwisów wideo).
  - [x] Transmisje na żywo: `StreamRenderer` + `StreamResolver` (yt-dlp → manifest HLS),
    odświeżanie adresu co 4 h i po zerwaniu, powrót do „teraz” po pauzie, link kanału `/live`.
    Sprawdzone (2026-12-23, po zgodzie zapory LuLu dla Scenki): NASA ISS gra, jakość rośnie
    adaptacyjnie 256×144 → 640×360 → 1280×720, migawka z wyjścia wideo działa.
  - [x] Menu pogrupowane według źródła (`SceneCategory`): animacje i filmy Apple na
    górze, własne filmy w podmenu „YouTube (N)”, „Na żywo (N)”, „Moje filmy (N)” z
    miniaturami.
  - [x] Okno biblioteki (⌘L, SwiftUI): karty z podglądem, źródła z licznikami,
    wyszukiwanie, wybór monitora, menu kontekstowe (dopasowanie, pobieranie, Finder,
    usuwanie), plik upuszczony na okno otwiera import z dysku (te same podglądy 21:9).
  - [x] Cały film z sieci w pętli, bez przycinania (decyzja 2026-12-23: strumień + cache).
    Scena `kind: stream` ze `stream: {live: false, cache: true}`, id `yt-full-…`. Pierwsza
    pętla gra główną listę HLS przez AVPlayer (adaptacyjnie, 240p → 1080p w ok. 11 s),
    a `StreamCache` w tle pobiera yt-dlp do `Cache/Streams/<id>.mp4`: AV1 do 4K, gdy Mac
    dekoduje AV1 sprzętowo, inaczej H.264 do 1080p. Na końcu pętli scena przełącza się na
    plik, a przy kolejnym starcie gra od razu z dysku (AVPlayerLooper). Kopia trafia do
    tapet systemowych i „Jak na pulpicie”. Limit 20 GB (`streamCacheGB`), usuwane najdawniej
    oglądane, pojedynczy film najwyżej połowa limitu; usunięcie sceny usuwa jej kopię.
    Sprawdzone: NASA 6:46 → AV1 3840×2160, 198 MB w ok. 14 s; film 84 s przełączył się
    na dysk po pierwszej pętli. Import: okno („Sposób: Cały film z sieci”) i `--stream`.
  - [x] Podglądy scen rysowanych w kodzie (`SceneThumbnails`): Metal renderuje dowolną
    chwilę poza ekranem (5–20 ms), WebGL gra 6 s w ukrytym oknie pod tapetą. Nazwa pliku
    zależy od treści sceny, nie od daty, więc instalacja nowej wersji ich nie unieważnia.
- [ ] **Faza 3, źródła:** Apple Aerials (156 pozycji z katalogu systemu, pobieranie z CDN
  Apple na żądanie, 240 → 60 fps), Pexels/Pixabay (klucz API), strony z tapetami
  (wykrywanie wideo na stronie), Shadertoy (harness WebGL2: iTime, iResolution,
  iMouse, iChannel).
  - [x] Cały katalog Apple w bibliotece: 156 filmów z polskimi nazwami z
    `TVIdleScreenStrings.bundle` (własne nazwy kategorii zamiast systemowego „Poziome”),
    wybór dowolnego filmu przez `overrides` sceny, każdy pobrany film w Ustawieniach.
  - [x] Na początek „top 5” z otwartych projektów: scena Filmy Apple (5 ujęć z katalogu
    systemu, pobieranie przy pierwszym wyborze, obraz zastępczy do czasu pobrania) i Soft
    Motion (port z Wallnetic w Metal). Oryginały 240 kl./s grają bez transkodowania:
    AVPlayer dekoduje tylko pokazywane klatki.
- [ ] **Faza 4, ekran blokady i wygaszacz:** rozszerzenie `com.apple.wallpaper`
  (wzorem MIT-owego Aerial 4.1), sceny web/metal „wypalane” do pętli wideo.
  - [x] `ScenkaWallpaper.appex` (2026-12-23): sceny wideo z plikiem na dysku pojawiają się
    w Ustawieniach › Tapeta (sekcja „Scenka”, pulpit i wygaszacz). Aplikacja zapisuje
    `wallpapers.json` i daje znać powiadomieniem Darwin, rozszerzenie (piaskownica, wyjątek
    tylko do odczytu na folder Scenki i filmy Apple) czyta listę i gra wideo przez
    `AVSampleBufferDisplayLayer` w zdalnym `CAContext`.
  - Lekcje: bez `-e _NSExtensionMain` ExtensionFoundation pada na `ExtensionMain.shared`;
    zawartość `CALayer.contents` jest w zdalnym kontekście czarna, więc obraz zastępczy idzie
    jako próbka wideo; warstwa dodana po podłączeniu kontekstu się nie wyświetla.
  - Filmy Apple 240 kl./s mają 5 warstw czasowych HEVC: rozszerzenie pomija dwie najwyższe
    i dekoduje ok. 60 kl./s (10 s filmu: 635 zamiast 2399 klatek, 4,4× szybciej, bez błędów).
  - Gdy okno Scenki zakrywa pulpit (stan powiadomienia = pid aplikacji), rozszerzenie
    wstrzymuje kopię na pulpicie, a gra na ekranie blokady i w wygaszaczu.
  - [x] Sprawdzone na żywo (2026-12-23): wybór w Ustawieniach działa (zorza, import).
  - [x] Lista w Ustawieniach bywała nieaktualna: WallpaperAgent trzyma listę z poprzedniego
    uruchomienia rozszerzenia, a zmiany w Scence pchane są tylko do działającego
    rozszerzenia. Teraz rozszerzenie wysyła świeżą listę zaraz po połączeniu z agentem.
  - [x] „Nagraj wszystkie animacje” (menu „Ekran blokady i wygaszacz”): 8 Matrixów
    i 3 Soft Motion, 11 nagrań, 529 MB, 11 s każde; limit nagrań 24 (jedno na preset).
    Potwierdzone na żywo: Matrixy widać w Ustawieniach › Wygaszacz ekranu (sekcja „Scenka”).
    Matrix WebGL nadal bez nagrania (potrzebny zapis klatek z WKWebView).
  - [x] Obrazek na ekranie logowania przed odblokowaniem dysku (2026-12-24): macOS trzyma go
    na woluminie Preboot i odświeżał tylko po zmianie wyboru w Ustawieniach, a „Jak na
    pulpicie” to ciągle ten sam wybór. `SnapshotRefresh` woła `invalidateSnapshots` 3 s po
    zmianie sceny; agent oznacza obrazek jako nieaktualny i zapisuje nowy przy następnym
    porównaniu (wygaszenie ekranu, blokada, zamknięcie Ustawień). Scena jest odnotowana
    dopiero, gdy agent pobierze klatkę. Sprawdzone: zapisany plik zmienił się na Matrixa;
    potwierdzone na żywo po restarcie Maca. Animacja jest tam niemożliwa.
  - [x] Ekran blokady po aktualizacji Scenki (2026-12-24): podmiana aplikacji potrafi
    zakończyć proces rozszerzenia, a WallpaperAgent trzyma wtedy martwą powierzchnię (błąd
    4099) do ponownego zalogowania. `ExtensionUpdate`: 5 s po starcie Scenka porównuje
    start agenta z datą pliku rozszerzenia; starszego agenta kończy zwykłym sygnałem
    (macOS sam go wznawia), o ile tapeta systemowa jest ze Scenki. Najwyżej raz na
    aktualizację. Sprawdzone przy instalacji: jedno odświeżenie, nowa powierzchnia, drugi
    start bez odświeżania. (`launchctl kickstart -k` blokuje SIP.)
  - [x] Sceny Metal nagrywane do pętli (`SceneBaker`): klatki renderowane poza ekranem
    w dowolnej chwili czasu sceny (od 60 s, za ewentualnym wstępem) prosto do
    `CVPixelBuffer` z puli `AVAssetWriter`, HEVC sprzętowo, 30 s i 30 kl./s w natywnej
    rozdzielczości ekranu (5120×2160, ok. 14,9 Mb/s, 55 MB, 11 s pracy). Ostatnie 2 s
    przenikają w pierwsze (przebieg Metal `CrossfadePass`); szew ma PSNR 32,2 dB, tyle
    samo co sąsiednie klatki.
  - [x] Pozycja „Jak na pulpicie” w Ustawieniach: aplikacja podmienia w niej film na scenę
    z pulpitu (import, film Apple, nagrana animacja), a rozszerzenie po powiadomieniu
    przeładowuje otwarte powierzchnie z tą pozycją. Nagrane presety są też osobnymi
    pozycjami (`baked/<scena>/<preset>`).
  - [ ] Strony WebGL do pętli: czas wirtualny w stronie (podmiana `performance.now` i
    znaczników `requestAnimationFrame`) i zrzut płótna klatka po klatce.
- [ ] **Faza 6, dystrybucja** (2026-12-23):
  - [x] Ikona: litera S z deszczu kodu (`scripts/make-icon.swift`, każdy rozmiar rysowany
    osobno, najmniejsze jako pełne S).
  - [x] DMG do pobrania z GitHuba (`scripts/package.sh`, podpis ad hoc) i instalacja ze
    źródeł jednym poleceniem (`scripts/install.sh`: Command Line Tools, yt-dlp, ffmpeg,
    build, `~/Applications`).
  - [x] README ze zrzutami. Zrzuty okien robi sama Scenka (`scenka://debug`, domyślnie
    wyłączone), bo od macOS 15 nawet własne okna wymagają zgody na nagrywanie ekranu.
  - [ ] Podpis Developer ID i notaryzacja (wymaga konta Apple Developer), Homebrew cask.
- [ ] **Faza 5, dodatki.** Kolejność ustalona 2026-12-23: 1) nakładki, 2) efekty obrazu,
  3) nowe źródła (Shadertoy, strony z tapetami, sceny interaktywne), 4) Pexels/Pixabay
  (klucz API użytkownika), 5) wersja na Linuksa (Debian i pochodne, Wayland; szczegóły
  później), 6) nagrywanie Matrixa WebGL do pętli (użytkownik woli wygląd Metal).
  - [x] Nakładki (2026-12-23): zegar i data, pogoda z Open-Meteo (lokalizacja Maca,
    współrzędne zaokrąglone do 2 miejsc, nazwa miejscowości z `MKReverseGeocodingRequest`,
    odświeżanie co 30 min). Widok nad rendererem w oknie tapety, `hitTest` zwraca nil.
    Styl „według sceny”: Matrix = kolor presetu, czcionka o stałej szerokości, poświata
    i ciemne radialne tło pod tekstem; filmy = biały tekst systemowy z cieniem. Domyślnie
    lewy dolny róg, do wyboru 5 położeń. Hardened runtime wymaga uprawnienia
    `com.apple.security.personal-information.location`.
  - [x] Okno Ustawienia (⌘,): nakładki, energia, płynność, ekran blokady (nagrania),
    miejsce na kopie filmów z sieci, autostart.
  - [ ] Nakładki na ekranie blokady i w wygaszaczu (rozszerzenie rysuje je samo).
  - [ ] „Teraz odtwarzane” i nazwy miejsc w filmach Apple.
  - [x] Efekty obrazu (2026-12-23): przyciemnienie (0–80%) i rozmycie, osobno dla każdej
    karty biblioteki (klucz `scena/preset` albo `apple-aerials/<film>`), bez automatyki,
    tylko na pulpicie. Menu › Efekty obrazu, suwaki w Ustawieniach, znaczek ◐ i „Efekty
    obrazu…” w bibliotece, `scenka://effects?dim=&blur=`. Scena leży w `SceneHost`
    (czarna warstwa do przyciemnienia); przy rozmyciu wystaje poza ekran o dwa promienie,
    żeby brzegi nie ciemniały. Promień dla 100%: 2,5% wysokości ekranu (ok. 40 pt).
    - Metal: `CIGaussianBlur` w `contentFilters` hosta, rysuje go WindowServer.
      Sprawdzone zrzutem okna: rozmyty Matrix, ostry zegar.
    - Wideo: filtr nad `AVPlayerLayer` na warstwie nadrzędnej sprawia, że WindowServer
      nie rysuje nic w całym oknie (zrzut przezroczysty, także zegar). Dlatego filmy
      rozmywają własne warstwy odtwarzacza (`SceneRenderer.setBlur`), tak jak rozmyte
      boki w trybie „cały kadr + rozmyte tło”, które działają.
    - WebGL: filtr CSS `blur()` na elemencie `html` (WebKit rysuje w swoim procesie).
    - [x] Potwierdzone na żywo przez użytkownika (2026-12-23): rozmycie i przyciemnienie
      działają.
  - [ ] Tint, winieta, nasycenie (na później).
  - [x] Sceny interaktywne, kursor (2026-12-23; użytkownik wybrał tylko kursor, dla
    wszystkich animacji Metal). `CursorTracker`: `NSEvent.mouseLocation`, a okno pod
    kursorem z `NSWindow.windowNumber(at:)` i jego poziom z `CGWindowListCopyWindowInfo`
    (bez zgód); pulpit = okno poniżej poziomu zwykłych okien (biurko Findera, tapeta).
    Po 4 s bez ruchu kursor przestaje się liczyć. Renderer wygładza pozycję i obecność
    (`Uniforms.mouse`, `Uniforms.pointer.x`); nagrania, miniatury i migawki rysują bez
    kursora. Matrix: ciemniej pod kursorem, wokół jaśniejsze, szybciej zmieniające się
    znaki (odległość liczona od środka komórki: liczona na piksel mieszała w jednej
    komórce kilka znaków). Zginanie kolumn odrzucone: rozciągało znaki. Soft Motion:
    trzecie, jaśniejsze światło za kursorem. Test: `scenka://pointer-shot?x=&y=`.
  - [ ] Dźwięk z Maca i kliknięcia (na razie niewybrane).
  - [x] Shadertoy (2026-12-23, wybór użytkownika: link + kod). Oficjalne API
    (`/api/v1/shaders/<id>?key=`) z kluczem użytkownika w pęku kluczy; curl dostaje od
    Cloudflare stronę „Just a moment”, URLSession dostaje JSON. Shadery bez „Public + API”:
    wklejony kod (nie obchodzimy wyboru autora). Scena = `kind: web`, `source.type:
    shadertoy`, kategoria „Shadery”; folder: `shader.json`, `textures/`, `thumb.jpg`,
    `index.html` z `/__scenka/shadertoy.js` (wspólny odtwarzacz z paczki aplikacji, serwowany
    przez `SceneSchemeHandler`). Odtwarzacz: WebGL2, bufory A–D w podwójnych teksturach
    RGBA32F (RGBA16F bez filtrowania float), samplery WebGL2 według ustawień wejść,
    klawiatura 256×3 z zerami, cubemap/3D/media czarne, czas bez skoków po pauzie,
    `iMouse` z `scenka:pointer` (`web.pointer`), rozdzielczość 3/4 CSS malejąca do 1/3.
    Okno z podglądem na żywo i błędami kompilacji. Sprawdzone: wklejony kod, odpowiedź API
    z buforem (ślad przez sprzężenie zwrotne), tekstura z powtarzaniem i mipmapą.
    - [ ] Sprawdzić z prawdziwym kluczem API użytkownika.
    - [ ] Shadery na ekranie blokady (razem z nagrywaniem scen WebGL).
  - [x] Strony z tapetami (2026-12-23): MoeWalls i MotionBGs we wbudowanej przeglądarce
    (okno „Tapety ze stron”), bez przeszukiwania stron przez Scenkę. MoeWalls szyfruje
    adres pliku w `data-url` i pobiera go skryptem (`go.moewalls.com/download.php?video=`),
    więc pobieranie idzie tylko przez kliknięcie na stronie. MotionBGs: `/dl/4k/<id>/`
    z `Content-Disposition: attachment`. Oba otwierają pobieranie w nowej karcie, a Scenka
    ładuje takie karty (tylko z tych dwóch domen) w swoim oknie, gdzie zamieniają się
    w `WKDownload`. Przejście głównej ramki na obcą stronę zatrzymuje się przy odpowiedzi
    (przekierowania do serwera plików przechodzą), z przyciskiem „Otwórz w przeglądarce”.
    `WKWebsiteDataStore.nonPersistent()`, bez mostka JS. Pobiera tylko wideo (mp4, m4v,
    mov, webm, mkv) do 3 GB, do `Cache/Downloads/<UUID>/`, potem zwykły import pliku
    (`ImportOptions.source`): scena `motionbgs-<tytuł>`, kategoria „Tapety ze stron”,
    licencja „nieznana”. Sprawdzone: oba pobierania, import, zatrzymanie linku do WhatsApp.
    - [ ] Wallpaper Engine (Steam Workshop) pominięty: wymaga konta Steam i steamcmd.
  - [x] Wydanie 0.5.0 (2026-12-23): nakładki, Ustawienia, efekty, kursor, Shadertoy,
    strony z tapetami.
  - [x] Wydanie 0.6.0 (2026-12-24): Pixabay, menu Edycja, jedna Scenka naraz, obrazek na
    ekranie logowania, ekran blokady po aktualizacji.
  - [ ] Pexels: wydawanie nowych kluczy API wstrzymane (2026-12-23), więc zamiast niego
    Pixabay.
  - [x] Pixabay (2026-12-23; wybory użytkownika: osobne okno z wyszukiwarką, 4K albo
    1080p, potem okno dodawania). `GET https://pixabay.com/api/videos/` z kluczem
    użytkownika (pęk kluczy, `pixabay-api-key`), `lang=pl`, `safesearch=true`,
    `min_width=1920`, 48 na stronę, `editors_choice` bez słów i kategorii, najwyżej 500
    wyników na pytanie. Zasady Pixabay: wyniki w pamięci podręcznej 24 h
    (`Cache/Pixabay/<hash pytania bez klucza>.json`), widać, skąd są filmy (stopka, autor
    na karcie), żadnych masowych pobrań, limit 100 zapytań na minutę (429 → komunikat).
    `large` (zwykle 3840×2160) bywa pusty, wtedy `medium`. Pobieranie przez
    `FileDownload` (https, przekierowania tylko na *.pixabay.com, limit 2 GB) do
    `Cache/Downloads/<UUID>/<id>.mp4`, scena `pixabay-<id>`, kategoria „Pixabay”, autor
    i licencja w `scene.json`. Podgląd po najechaniu: wersja `tiny` w `AVPlayerLooper`.
    - [x] Sprawdzone z kluczem użytkownika (2026-12-23): wybór redakcji, pobranie 4K
      (3840×2160, 65 MB, 21 s), import z polskim tytułem z tagów i autorem, sprzątanie
      pobranego pliku. Użytkownik dodał dwa filmy.
  - [x] Menu główne z „Edycją” (2026-12-23): Scenka działa z paska menu (`.accessory`),
    a bez menu głównego pola tekstowe nie dostawały ⌘V/⌘C/⌘A/⌘Z (użytkownik nie mógł
    wkleić klucza). Menu nie jest widoczne, ale jego skróty działają.
  - [x] Jedna Scenka naraz (2026-12-24): `flock` na `.scenka.lock` w folderze Scenki
    (`O_CLOEXEC`, żeby yt-dlp i ffmpeg nie przejęły blokady; system zwalnia ją także po
    awarii). Druga kopia, także z innego folderu, czeka do 2 s na zamykającą się Scenkę,
    prosi działającą o pokazanie biblioteki i się zamyka. `--import` działa obok.

## Przegląd bezpieczeństwa i prywatności (2026-12-23)

Poprawione:
- Wersja do pobrania bez symboli debugowania (linker zapisywał w nich ścieżkę katalogu
  domowego); DMG 0.3.0 z taką ścieżką usunięty z GitHuba.
- yt-dlp: wszystkie adresy po `--` i tylko `http(s)://` (`WebLink`), także adresy ze
  `scene.json` i z metadanych filmu (miniatura, `webpage_url`, adres strumienia), więc
  wartość typu `--exec=…` nie może stać się opcją.
- Sceny WebGL: ścieżki porównywane po rozwinięciu dowiązań symbolicznych; scena użytkownika
  bez skompilowanych reguł offline się nie wczytuje.
- `scenka://set?shot=`: tylko identyfikatory w rodzaju `HK_B005_C011` (wcześniej `../`
  w identyfikatorze trafiało do ścieżek pamięci podręcznej).
- Polecenia testowe: nazwy plików zrzutów bez `/` i `..`; `snapshot-import`,
  `snapshot-library` i `dump-menu` tylko z przełącznikiem `debugCommands`.
- Schowek czytany tylko wtedy, gdy system wykryje w nim adres (macOS 15.4+).
- Logi: tytuły, adresy i ścieżki jako prywatne; identyfikatory scen zostają jawne
  do diagnostyki.
- Hardened runtime w podpisie ad hoc (aplikacja i rozszerzenie).

Zostaje (świadomie albo na później):
- [ ] Podpis Developer ID i notaryzacja (bez nich DMG wymaga `xattr`).
- [ ] `install.sh` buduje z gałęzi `main`; można przypiąć do najnowszego wydania.
- [ ] Sceny od innych osób (Shadertoy, strony z tapetami): przed pierwszym uruchomieniem
  sceny WebGL z `allowNetwork` pytać użytkownika.
- yt-dlp czyta treści z sieci, więc trzeba go aktualizować (`brew upgrade yt-dlp`).
- `scenka://import` z linkiem do YouTube czy Vimeo od razu sprawdza film (same metadane,
  bez pobierania); import i tak wymaga kliknięcia.

## Wersja na Linuksa (`linux/`)

Osobny program w Rust dla COSMIC (Pop!_OS) i innych pulpitów Wayland z `wlr-layer-shell`.
GNOME nie daje tego protokołu, więc tam nie zadziała. Sceny mają wspólny `scene.json`
z wersją na Maca, shadery są przepisane z Metala na GLSL.

- [x] Etap 1 (2026-12-25): Matrix (8 wariantów) i Soft Motion (3) na żywo przez OpenGL ES,
  na każdym monitorze, pod oknami; `scenka run|list|render|doctor`. Klatka porównana z Makiem.
  Sprawdzone na prawdziwym COSMIC 1.12, 3840×1600: tapeta działa, na razie rysowana
  procesorem (10 kl./s), bo sterownik karty czekał na restart komputera.
- [ ] Płynność i zużycie energii na karcie graficznej; kolejność względem ikon pulpitu.
- [x] Etap 2 (2026-12-25): filmy w pętli (GStreamer `playbin3`, NV12 do OpenGL, pętla przez
  segment seek; czas klatek odmierza Scenka, bo GStreamer zaczynał rundę o 1–3 klatki za
  wcześnie; test: 270 klatek w 9 s i zwykły odstęp na łączeniu), wypełnienie albo cały
  kadr na rozmytym tle. Biblioteka w `~/.local/share/scenka/Scenes`, format jak na Macu.
- [x] `scenka add LINK|PLIK`: yt-dlp i deno pobierane z GitHuba z kontrolą SHA-256, usuwanie
  czarnych pasów, przenikanie, H.264 przez NVENC albo libx264.
- [x] Tapeta w tle: `set`, `stop`, `status`, `autostart`; jedno gniazdo
  w `$XDG_RUNTIME_DIR`, więc druga kopia się nie uruchomi.
- Na COSMIC nowsze okno warstwy tła zasłania starsze, więc po podłączeniu monitora Scenka
  czeka sekundę, aż cosmic-bg pokaże swoje. Sway układa je odwrotnie.
- Zmiana sceny zostawia 0,6–1,6 MB pamięci przy rysowaniu procesorem (llvmpipe);
  sprawdzić na karcie graficznej.
- [x] Okno biblioteki (`linux/window/`, libcosmic): karty z miniaturami, dodawanie filmu
  z linku lub pliku z postępem i przerwaniem, usuwanie, przełączniki tapety i autostartu.
  Okno tylko wywołuje program `scenka` (`state`, `info`, `add`…), więc proces tapety jest mały.
- [ ] Reakcja na kursor. Pauza, gdy tapetę zakrywa okno na pełnym ekranie.
- [x] Paczka `.deb` (`linux/package.sh`), sprawdzona instalacją w Ubuntu 24.04.
- [ ] Transmisje na żywo i filmy z sieci bez pobierania, efekty obrazu, nakładki.
- Ekran blokady COSMIC pokazuje zwykły obrazek z ustawień tapety, więc najwyżej klatka.

## Co bierzemy z którego projektu

| Pomysł | Skąd |
|---|---|
| Okno o poziom niżej niż ikony pulpitu, wszystkie Spaces | Muro, Wallnetic, LiveWallpaper |
| Sprzętowe HEVC, heurystyka bitrate, tryb 30 fps | Muro |
| Pauza: pełny ekran, blokada, uśpienie, Low Power, bateria, temperatura | Muro, Wallnetic, LiveWallpaper |
| Przenikanie przy zmianie sceny, bez czarnego błysku | Muro |
| Sceny HTML z zdarzeniami kursora i dźwięku, bez dostępu do sieci | Muro |
| Link `scenka://` do sterowania z innych aplikacji | Muro (`muro://`) |
| Pętla z fragmentu, kopie zoptymalizowane | Wallnetic |
| Cały kadr z rozmytym tłem, efekty obrazu | Wallnetic |
| Klatka z filmu jako tapeta systemowa (ekran blokady bez rozszerzenia) | LiveWallpaper, Wallnetic |
| Katalog Apple Aerials, pora dnia według słońca, nakładki, transmisje live | Aerial |
| Ekran blokady i wygaszacz przez `com.apple.wallpaper` | Aerial 4.1 (MIT), Muro |
| Deszcz kodu WebGL z wariantami | Rezmason/matrix (MIT) |

## Uwagi

- Import z YouTube jest do użytku prywatnego. Pobieranie zależy od praw do danego filmu.
- Sceny z obcych źródeł (HTML, Shadertoy) działają domyślnie offline.
- Licencje shaderów ze Shadertoy bywają różne (często CC BY-NC-SA), dlatego zapisujemy je w `scene.json`.
