# Third-party notices

This file lists upstream notices for code adapted or linked in this repository.

`.github/scripts/release-plan.cjs` and `.github/workflows/release.yml` adapt release-planning and workflow structure from `lar-awake`, `lar-factory`, and `pingdotgg/t3code`.

## pingdotgg/t3code

https://github.com/pingdotgg/t3code

```
MIT License

Copyright (c) 2026 T3 Tools Inc.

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

## sparkle-project/Sparkle

https://github.com/sparkle-project/Sparkle

Sparkle 2 is linked as a Swift Package Manager dependency and embedded in `Lar Games.app`.

```
Copyright (c) 2006-2013 Andy Matuschak.
Copyright (c) 2009-2013 Elgato Systems GmbH.
Copyright (c) 2011-2014 Kornel Lesiński.
Copyright (c) 2015-2017 Mayur Pawashe.
Copyright (c) 2014 C.W. Betts.
Copyright (c) 2014 Petroules Corporation.
Copyright (c) 2014 Big Nerd Ranch.
All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

=================
EXTERNAL LICENSES
=================

This project uses bspatch.c from bsdiff, which is copyrighted by Colin Percival
and distributed under the BSD 2-Clause License.

This project uses sxml.c from SXML, which is copyrighted by
Mikael Ståldal and distributed under the MIT License.

This project uses Ed25519 (orlp/ed25519), which is distributed under the zlib
License.
```

## Upstream ecosystem & runtime projects

Lar Games orchestrates and interoperates with open-source projects distributed separately or fetched on demand from their upstream releases, including:
- SteamRE / DepotDownloader (GPL-2.0, invoked as a separate standalone CLI tool)
- Ludusavi Manifest (MIT)
- Valve Proton / Wine / FEX / DXMT / mtld3d / Mesa KosmicKrisp / vkd3d-proton / Protium
- RetroArch / libretro cores, PPSSPP, Dolphin, and RetroAchievements
