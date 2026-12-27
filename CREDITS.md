# Credits

lunette is MIT, except for the two crates that incorporate WayVR's GPL-3.0-only code. [LICENSE](LICENSE) states the split. Fork patches and bundled assets retain their upstream licences.

## WayVR

<https://github.com/wayvr-org/wayvr>, GPL-3.0-only, by galister and oo8dev. Previously WlxOverlay-S.

The Wayland compositor in `crates/lunette-compositor` is ported from WayVR's `backend/wayvr`. [PROVENANCE.md](crates/lunette-compositor/PROVENANCE.md) records its source revision and relocated fragments. In `crates/lunette-host-backends`, the host input providers are ported from WayVR's `subsystem/hid`, and the direct capture exporter is adapted from its `overlays/screen/capture.rs`; each file names its source and revision.

## wlx-capture

<https://github.com/galister/wlx-capture>, GPL-3.0-only, by galister.

Host monitor capture on Linux uses `wlx-capture` as a git-pinned dependency of `crates/lunette-host-backends`, the only crate that links it. Its maintained source and lunette's pin are in the WayVR monorepo, not the standalone repository.

## LÖVR

<https://github.com/bjornbytes/lovr>, MIT, by Bjorn Swenson and LÖVR contributors.

lunette dynamically links its LÖVR fork for XR, rendering, audio, and Lua. Patches under `vendor/lovr` remain MIT so they can be contributed upstream. [LÖVR integration](docs/development/native/lovr-integration.md) records the integration constraints.

## msdfgen

msdfgen is copyright 2016-2023 Viktor Chlumsky and licensed under the MIT licence, carried in `vendor/lovr/deps/msdfgen` with its licence in `LICENSE.txt`. LÖVR builds it as `libmsdfgen.so`, and lunette links the same library directly to generate the UI toolkit's distance field glyphs. Installation copies it beside `liblovr.so`.

## IBM Plex Sans

IBM Plex Sans is copyright 2017 IBM Corp., with Reserved Font Name "Plex", and licensed under the SIL Open Font License, Version 1.1. The UI toolkit's standard kinds bundle the Regular, Medium, and SemiBold weights unmodified, as Google Fonts serves them, in `lua/lunette-plugins/ui/standard/fonts/`, with the licence from [IBM/plex](https://github.com/IBM/plex/blob/master/LICENSE.txt) as `OFL-IBMPlex.txt`.

## Iosevka

Iosevka is copyright 2015-2026 Renzhi Li (Belleve Invis) and licensed under the SIL Open Font License, Version 1.1, with no Reserved Font Name. The UI toolkit's standard kinds bundle the Regular weight from the `@fontsource/iosevka` 5.2.5 package, converted from WOFF2 to TrueType and subset to Latin, Greek, Cyrillic, punctuation, arrows, mathematical operators, box drawing, and geometric shapes, in `lua/lunette-plugins/ui/standard/fonts/`, with the licence from [be5invis/Iosevka](https://github.com/be5invis/Iosevka/blob/main/LICENSE.md) as `OFL-Iosevka.md`.

## OpenVR SDK

Valve's OpenVR SDK is carried in `vendor/lovr/deps/openvr` under Valve's three-clause BSD licence. The optional Linux Vulkan backend compiles its loader from source. Binary distributions that include the loader must reproduce its copyright, redistribution conditions, and disclaimer from `vendor/lovr/deps/openvr/LICENSE`; installation copies them to `$PREFIX/share/lunette/licenses/OpenVR.txt`. SteamVR is a separate runtime and is not redistributed.

## Monado

The public libmonado header and Boost Software License 1.0 text are carried unmodified in `vendor/lovr/deps/monado` from Monado revision `3acbda6b7dacbe014749020e8543fded54ef076b`, API 1.8.0. The header's SHA-256 is `6322a5570dd958686e69ead1faaba2e714cdcb860adddc4664cec814ef7a6107`. LÖVR optionally loads the runtime's matching control library; neither Monado nor its IPC implementation is bundled. Installation copies the licence to `$PREFIX/share/lunette/licenses/Monado.txt`.

## awesome

<https://github.com/awesomeWM/awesome>, GPL-2.0.

lunette's executable Lua configuration and Lua-evaluating control socket follow awesome's design. No awesome code is incorporated.

## xkeyboard-config

<https://gitlab.freedesktop.org/xkeyboard-config/xkeyboard-config>, MIT/X11-style, by the xkeyboard-config contributors.

`crates/lunette-capture/tests/fixtures/evdev-us.xkb` contains the `us` layout compiled from xkeyboard-config 2.48's `evdev` rules. The fixture is checked in to avoid depending on the distribution's version.
