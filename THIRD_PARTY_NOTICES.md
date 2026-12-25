# Third-party code

## Rezmason/matrix

`Resources/Scenes/matrix-webgl/web/`: <https://github.com/Rezmason/matrix>,
commit 5ba90490453ceceb6812d6b1bc658a99a92411d0 (2024-10-31). Only the files needed at runtime
were copied: `index.html`, `js/`, `lib/`, `shaders/`, `assets/*.png`.

```
MIT License

Copyright (c) 2018 Rezmason

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Phosphene

`Extension/`: the wallpaper extension that puts Scenka's videos on the lock
screen and the screen saver follows <https://github.com/kageroumado/phosphene>.
`CodableShims.swift` and `RuntimeHelpers.swift` are copied from it; the XPC
protocols in `Bridging.h`, the class allowlist in `XPCConfig.swift`, the
settings push and the approach of `LoopingVideo.swift` (one display layer per
surface, gapless loop with growing timestamps, still frame as a sample buffer)
are based on it.

```
MIT License

Copyright (c) 2026 kageroumado

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Aerial

`Extension/Snapshot.swift`: the `WallpaperSnapshotXPC` encoder patch that
writes the snapshot surface directly follows
<https://github.com/AerialScreensaver/Aerial> (`Aerial4WallpaperExtension.swift`).
The idea of offering Apple's aerial videos from the system manifest also comes
from Aerial.

```
MIT License

Copyright (c) 2015–present Guillaume Louel, and contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Wallnetic

`Resources/Scenes/soft-motion/`: Metal port of the "Soft Motion" pack from
<https://github.com/fatihkan/wallnetic> (two radial lights on an ellipse).
The "whole frame on a blurred background" fit follows Wallnetic's idea.

```
MIT License

Copyright (c) 2024-2026 Fatih Kan

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Inspiration (ideas only, no code)

- Muro (PolyForm Shield 1.0.0): <https://github.com/MrRockySL/Muro>
- LiveWallpaperMacOS (GPL-3.0): <https://github.com/thusvill/LiveWallpaperMacOS>

## Noto Sans CJK JP, Noto Sans Runic

`linux/assets/glyphs.otf` and `linux/assets/runes.ttf`: small subsets (only the
glyphs of the code rain) of Noto Sans CJK JP Medium, © 2014-2021 Adobe, and Noto
Sans Runic Regular, Copyright 2017 Google Inc. Licensed under the SIL Open Font
License 1.1; the full text is in `linux/assets/OFL.txt`.

## Linux version: Rust packages

The Linux programs are built with packages from crates.io and with
[libcosmic](https://github.com/pop-os/libcosmic) (System76, MPL-2.0, used
unchanged). `linux/packaging/licenses.py` collects the licences of all of them;
the `.deb` carries the list as `/usr/share/doc/scenka/THIRD_PARTY.txt.gz`.
