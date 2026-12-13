Lix with split screen and original-level converter
===================================================

![Local Battle: two players at one computer, blue on the left, green on the right](doc/img/splitscreen.png)

This is an unofficial fork of [Lix](https://github.com/SimonN/LixD), based on
Lix 0.10.36. It is not affiliated with the Lix project; please report problems
with this fork here, not upstream. It is experimental.

It adds three things to Lix:

* **Local split-screen battles** in the manner of the two-player mode of Amiga
  Lemmings (1991): two players at one computer, the screen split in halves,
  one mouse or touchpad for each player. This part needs Windows.
* **An importer for the original games that you own:** it converts the levels
  of Amiga Lemmings, Oh No! More Lemmings and the Xmas Lemmings demos into
  Lix levels, two-player levels included, converts their tunes into modules,
  and builds menu themes from the games' menu art and sounds. The fork
  contains no data from these games; the importer reads your own disk images.
* **Support original soundtrack (not included):** every converted level plays
  the tune that the original plays in it, either the converted module or
  your own recording of the soundtrack, placed under the tune's name.

Apart from that, Lix is unchanged: levels without the new keys below play
exactly as in Lix, and the editor, replays and network game are upstream's.

What this fork adds
-------------------

* **Local Battle** in the main menu: choose a multiplayer level, each player
  claims a pointing device by clicking with it, then play with one view,
  one skill panel and one cursor per player. Player 1 is blue on the left,
  player 2 green on the right. After a game, "Next level" continues the
  match and counts the games won.
  See "Local Battle" and `--multimouse` in [doc/cmdargs.txt](doc/cmdargs.txt).
* **Original levels from your own copy:** the 258 levels of the four Amiga
  games (plus 2 that only the DOS version of the 1991 demo has), with their
  tiles and gadgets, written into the git-ignored `local/` folder.
  See [tools/originals/README.txt](tools/originals/README.txt).
* **Original tunes from your own copy:** the games' 31 tunes as Impulse
  Tracker modules, with the notes, instruments and tempo of the original
  player, and an option for your own recordings instead.
  See [Original soundtrack](#original-soundtrack) below.
* **Original two-player rules** as optional level keys: players take turns at
  the hatches (`#SPAWN_IN_TURNS`), the nuke needs every player
  (`#NUKE_NEEDS_ALL`), saved lix carry over to the next level of a match
  (`#CARRY_OVER_MAX`). See [doc/formats/level.txt](doc/formats/level.txt).
* **Menu themes:** a theme restyles the menus (background, frames, buttons,
  font, colors) and can replace sounds and the menu music. The importer
  builds themes from your own copy of the games. Options → Graphics → Menu
  theme, or `--theme=<name>`. See
  [doc/formats/theme.txt](doc/formats/theme.txt).
* **The `local/` overlay:** files below the git-ignored `local/` are found as
  if they were in Lix's own `data/`, `images/`, `levels/` and `music/`.
  Lix never writes there. See section 3 of
  [doc/build/package.txt](doc/build/package.txt).
* **Music per level:** an optional level line `$MUSIC <name>`; without it, or
  without the file, a level gets random music as before.
* **Monitor choice and a fullscreen fix:** `--monitor=<n>` or
  `--monitor=largest`; the borderless fullscreen window now covers its
  monitor exactly when monitors use different scaling.
* **Touchpads:** a precision touchpad scrolls the map with two fingers and
  zooms by pinching.
* **Amiga stereo for tracker modules:** modules play with the stereo mix of
  Amiga recordings (option `musicAmigaStereo`, on by default).

The version that Lix displays carries the suffix `-splitscreen`.

Build and start
---------------

Get the source:

    git clone https://github.com/mcleinn/LixD-splitscreen-with-originalLevelConverter.git
    cd LixD-splitscreen-with-originalLevelConverter

Build it like Lix: you need a D compiler, dub, Allegro 5.2 and enet 1.3.
Step-by-step instructions are in [doc/build/win64.txt](doc/build/win64.txt)
(Windows) and [doc/build/linux.md](doc/build/linux.md) (Linux, macOS). In
short, from the repository root:

    dub build -b release

Lix's own music is not in version control; see the build instructions for the
download. Then start Lix in fullscreen on your largest monitor:

    bin/lix --fullscreen --monitor=largest

(In the Windows command prompt, type `bin\lix --fullscreen --monitor=largest`.)

For a battle, plug in a second mouse (or use a mouse and the touchpad),
choose Local Battle in the main menu, pick a level for two players, and let
each player click with their own device.

Using your own copy of Lemmings
-------------------------------

This fork contains no data from the original games. The importer reads disk
images or game folders that you own and writes everything into the folder
`local/`, which git ignores; do not share what it writes, nor screenshots of
it.

The importer needs Python 3.8 or newer and nothing else for the Amiga games.
It accepts IPF images (best) or ADF copies of Amiga Lemmings (both disks) and
Oh No! More Lemmings, and ADF images of the Xmas Lemmings 1991 and 1992 demos.
Run it from the repository root, with all disks of a game in one run:

    python tools/originals/lix-originals.py import Lemmings_Disk1.ipf Lemmings_Disk2.ipf OhNo.ipf

(Use `python3` where `python` is Python 2 or missing. Paths of your images
may point anywhere, e.g. `C:/Games/Lemmings_Disk1.ipf`.)

This installs, for each game, the menu theme, the converted levels with
their tiles, and the tunes as modules. It prints what it made and checks
everything it wrote; it takes about half a minute. Then:

* **Menu theme:** Options → Graphics → Menu theme, or try one with
  `bin/lix --theme=lemmings` (Windows command prompt:
  `bin\lix --theme=lemmings`; also `ohno`, `xmas1991`, `xmas1992`).
* **One-player levels:** Single Player → `orig-lemmings`, `orig-ohno`,
  `orig-xmas1991`, `orig-xmas1992`.
* **Two-player levels:** Local Battle → `2p` → `orig-lemmings`, `orig-ohno`.
  They follow the original's two-player rules: 40 lix each, the players take
  turns at the hatches, the nuke needs both players, and "Next level" carries
  the saved lix over, up to 80.

To skip the levels or the tunes, add `--no-levels` or `--no-music`. To
remove the converted levels and tunes (your own files stay):

    python tools/originals/lix-originals.py clean

The importer writes into `local/` in the Lix folder. A packaged Lix that
keeps its data in the standard user folders (an XDG build, see
[doc/build/package.txt](doc/build/package.txt)) reads `local/` from
`~/.local/share/lix/local/` instead; move the folders that the importer
wrote there.

The levels play with Lix's physics, not the original's, and some features of
the originals have no Lix equivalent (time limits in one-player levels,
one-way walls, a changeable release rate; the bomber becomes Lix's imploder).
Details, options and all known differences:
[tools/originals/README.txt](tools/originals/README.txt).

Original soundtrack
-------------------

The soundtrack is not included. Each converted level names the tune that the
original plays in it, e.g. `$MUSIC orig-lemmings/cancan`, and Lix plays the
file `local/music/orig-lemmings/cancan.<ext>` in that level. Without such a
file, the level gets random music.

* **Converted tunes:** `import` writes the games' tunes as modules under
  these names, e.g. `local/music/orig-lemmings/cancan.it` (about 1 MB each).
  They play with an Amiga-style stereo mix; set `musicAmigaStereo false` in
  `user/options.sdl` for the Amiga's hard left/right panning. Three tunes
  (tim4, beastI, tenlemmings) differ in places from recordings made with an
  Amiga music player, for reasons not yet known; the intro and the Christmas
  tunes have not been compared with any recording.
* **Your own recordings,** e.g. MP3s of the soundtrack: name each file after
  its tune and put it into the same folder, e.g.
  `local/music/orig-lemmings/cancan.mp3`. Lix plays .ogg, .opus, .flac, .wav
  and .mp3, and the modules .it, .xm, .s3m and .mod. A recording takes
  precedence over a module of the same name (order in
  [doc/formats/level.txt](doc/formats/level.txt), `$MUSIC`), so your
  recording replaces the converted tune; the importer never overwrites your
  files. Files in `local/music/` also take part in Lix's random choice of
  music. The folder is git-ignored; do not share these files.

The tunes and the first level that plays each one. Lemmings cycles through
its 17 level tunes from Fun 1 (Fun 18 plays cancan again); the four levels
with a pre-drawn picture have their own tunes. Oh No! More Lemmings cycles
through 6 tunes from Tame 1. Two-player levels follow the same cycle from
their own first level. Lemmings' intro tune, `intro`, plays in no level.

| Tune | First level | Tune | First level |
|---|---|---|---|
| `orig-lemmings/cancan` (the can-can) | Fun 1 | `orig-lemmings/tenlemmings` | Fun 16 |
| `orig-lemmings/lemming1` | Fun 2 | `orig-lemmings/mountain` | Fun 17 |
| `orig-lemmings/tim2` | Fun 3 | `orig-lemmings/beastI` | Fun 22 |
| `orig-lemmings/lemming2` | Fun 4 | `orig-lemmings/menace` | Tricky 14 |
| `orig-lemmings/tim8` | Fun 5 | `orig-lemmings/awesome` | Taxing 15 |
| `orig-lemmings/tim3` | Fun 6 | `orig-lemmings/beastII` | Mayhem 22 |
| `orig-lemmings/tim5` | Fun 7 | `orig-ohno/tune1` | Tame 1 |
| `orig-lemmings/doggie` | Fun 8 | `orig-ohno/tune2` | Tame 2 |
| `orig-lemmings/tim6` | Fun 9 | `orig-ohno/tune3` | Tame 3 |
| `orig-lemmings/lemming3` | Fun 10 | `orig-ohno/tune5` | Tame 4 |
| `orig-lemmings/tim7` | Fun 11 | `orig-ohno/tune6` | Tame 5 |
| `orig-lemmings/tim9` | Fun 12 | `orig-ohno/tune4` | Tame 6 |
| `orig-lemmings/tim1` | Fun 13 | `orig-xmas/rudi` | Xmas 1991 and 1992, level 1 |
| `orig-lemmings/tim10` | Fun 14 | `orig-xmas/jb` | Xmas 1992, level 2 |
| `orig-lemmings/tim4` | Fun 15 | `orig-xmas/kw` | Xmas 1992, level 3 |

Compatibility
-------------

Replays and network games use the upstream version number, so this fork can
play online with Lix 0.10.36. Levels that use the new keys (`#SPAWN_IN_TURNS`,
`#NUKE_NEEDS_ALL`, `#CARRY_OVER_MAX`) behave differently in unmodified Lix,
which does not know these keys; don't use them in network games with players
of unmodified Lix.

* * *

The rest of this file is the README of upstream Lix.

Lix
===

Lix is a puzzle game inspired by *Lemmings* (DMA Design, 1991).
Lix is free and open source.

Assign skills to guide the lix through over 700 singleplayer puzzles.
Design your own levels with the included editor.

Attack and defend in real-time multiplayer for 2 to 8 players:
Who can save the most lix?

Get Lix
-------

* Windows:
    [![Download icon](https://lixgame.com/img/download-icon.png)](https://github.com/SimonN/LixD/releases)
    [Download Lix for Windows](https://github.com/SimonN/LixD/releases)
* Arch Linux: [Lix AUR
    package](https://aur.archlinux.org/packages/lix/),
    maintained by Lucki
* Debian: [Lix Debian
    package](https://packages.debian.org/stable/source/lix),
    maintained by Gürkan
* openSUSE: [Lix openSUSE Build Service
    package](https://build.opensuse.org/package/show/games/lix),
    maintained by Martin
* Flatpak: [Lix Flathub
    package](https://flathub.org/apps/details/com.lixgame.Lix),
    maintained by Matthias Mailänder
* Fedora: [Unofficial COPR package](https://copr.fedorainfracloud.org/coprs/szpak/lix/),
    maintained by Marcin Zajączkowski
* macOS, other Linuxes, other OSes: Build from source, see below.

Thanks to our awesome package maintainers!

License/Copying/Public Domain
-----------------------------

Lix's code, graphic sets, sprites, levels, sound effects, and some music
tracks (but not all music tracks) are released into the public domain
via the CC0 public domain dedication.

The text font DejaVu Sans and some music tracks have their own licenses.
[Full license/copying
text](https://raw.githubusercontent.com/SimonN/LixD/master/doc/copying.txt)

Networked Multiplayer
---------------------

Lix has competitive multiplayer: Route as many lix as possible into your exit,
even if they're your opponents' lix.

The easiest way to play networked games is on our central server: From
Lix's main menu, go to Network Game and check “Play on the central server”.

Alternatively, you can host private games independently from the central
server. Check “Host a game yourself” in the Network Game menu, then tell
your friends to connect to your machine via “Connect to somebody else”.
To host, UDP port 22934 must be forwarded to your machine, or you can agree
on a different UDP port with your players.

It's possible to run your own standalone server outside of Lix.
To build this server program, `$ cd src/server/`, then `$ dub build`,
switch back to Lix's base directory with `$ cd ../../` and run the server
with `$ bin/lixserv`. The server will listen on UDP port 22934; you can choose
a different port by `$ bin/lixserv --port=<number>`.

Build Instructions
------------------

Instructions are in the directory `./doc/build/` or online:

* [Build instructions for Windows](
https://raw.githubusercontent.com/SimonN/LixD/master/doc/build/win64.txt)
* [Build instructions for Linux or macOS](
https://github.com/SimonN/LixD/blob/master/doc/build/linux.md)
* [Notes for Linux package maintainers](
https://raw.githubusercontent.com/SimonN/LixD/master/doc/build/package.txt)

Quick instructions: You need a D compiler, dub, Allegro 5.2, and enet 1.3.
Build Lix with `$ dub build -b release`, then
[download the game music](https://www.lixgame.com/dow/lix-music.zip)
and extract it in Lix's directory.

Command-Line Switches
---------------------

To play, run `$ lix` without switches.

To force a graphics mode, overriding what you've chosen in the options menu:

    $ lix -w                     run windowed at 640x480
    $ lix --resol=800x600        run windowed at the given resolution
    $ lix --fullscreen           use software fullscreen mode (good Alt+Tab)
    $ lix --hardfull=1600x900    use hardware fullscreen at given resolution
    $ lix --help                 list all supported switches (there are more)

There are more switches. Read the [command-line switch reference](
https://raw.githubusercontent.com/SimonN/LixD/master/doc/cmdargs.txt)
in `.doc/cmdargs.txt`.

Level designers may be interested in
[batch replay verification](
https://raw.githubusercontent.com/SimonN/LixD/master/doc/levmaint.txt)
in `./doc/levmaint.txt`.

Contact
-------

* [Lix Homepage](https://www.lixgame.com)
* [Bugs & Suggestions](https://github.com/SimonN/LixD/issues)
* [Lemmings Forums](https://www.lemmingsforums.net/index.php?board=8.0),
    I'm Simon
* E-Mail: `s.naarmann@gmail.com`
* IRC: `#lix` on QuakeNet, for Lix development and finding players.
    [Web IRC client](https://webchat.quakenet.org/?channels=lix)
* IRC: `#lix` on FreeGameDev, a community of libre game players.
    [Web IRC client](https://freegamedev.net/irc/#lix)
