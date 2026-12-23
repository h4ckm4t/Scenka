Scenka – animowane tapety dla macOS
https://github.com/h4ckm4t/Scenka

1. Przeciągnij Scenka.app do folderu Aplikacje.

2. Scenka nie jest podpisana kontem Apple Developer, więc za pierwszym razem
   macOS jej nie otworzy. Najprościej wpisać w Terminalu:

       xattr -dr com.apple.quarantine /Applications/Scenka.app

   i uruchomić Scenkę zwyczajnie. Można też spróbować ją otworzyć, a potem
   w Ustawieniach systemowych › Prywatność i ochrona kliknąć „Otwórz mimo to”
   (wtedy rozszerzenie ekranu blokady może jeszcze wymagać polecenia powyżej).

3. Scenka to ikona w pasku menu. Import z YouTube i z plików potrzebuje
   yt-dlp i ffmpeg:   brew install yt-dlp ffmpeg   (https://brew.sh)

Wymagania: Mac z procesorem Apple (M1 lub nowszy), macOS 15 lub nowszy.
Ekran blokady i wygaszacz: macOS 26 lub nowszy.

Autor: s3ga <s3ga@cyber7.eu> · licencja MIT
