Importing from your own copies of the original Lemmings games
=============================================================

lix-originals.py reads the disk images or game folders of Lemmings games
that you own and makes local Lix content from them:

    local/themes/<game>/           a menu theme: background, logo, signs,
                                   colors, menu font, menu and game sounds
                                   (choose it in Options -> Graphics)
    local/levels/single/orig-<game>/
                                   the one-player levels, converted to Lix
    local/levels/network/2p/orig-<game>/
                                   the two-player levels (Lemmings, Oh No!),
                                   converted to Lix, for Local Battle
    local/images/orig/<game>/      the tiles and gadgets of these levels
    local/music/orig-<game>/       the games' tunes as modules (.it), named
                                   as the levels' $MUSIC lines name them
    local/originals/<game>/files/  the game's files, as read from the disks
    local/originals/<game>/levels/ the game's levels as raw 2048-byte records
                                   (DOS .LVL layout)

Lix contains no original data, and this tool contains only code and file
format knowledge. Everything it writes goes into the folder local/, which
git ignores. Lix finds the files there as if they were in its own levels/,
images/ and music/ folders. Keep them there: Don't commit, share, or upload
anything that this tool writes, nor screenshots of it. The games are
copyrighted.

Supported inputs
----------------

    Amiga Lemmings, both disks         IPF images (best), or ADF copies
    Amiga Oh No! More Lemmings         IPF image, or ADF copy
    Amiga Xmas Lemmings 1991 and 1992  ADF images of the demo disks
    DOS Lemmings, DOS Xmas Lemmings    the game folder (with MAIN.DAT),
                                       or a .zip of it

You may pass files, .zip archives with disk images inside, or folders that
contain any of these. Pass all disks of a game in the same run: Lemmings has
the menu picture and the levels on disk 2 and the menu font and the music
rules on disk 1.

Levels and tunes are converted from the Amiga versions only. The DOS Xmas Lemmings
1991 demo has two levels that the Amiga demo lacks; they are converted as
well if you pass the DOS demo together with the Amiga demo of the same year
(they use its graphics). The DOS games' other levels stay raw records.

Requirements
------------

Python 3.8 or newer. The Amiga import needs nothing else.

The DOS import needs modlem, a free tool by David Gow that unpacks the DOS
games' data files: https://davidgow.net/hacks/modlem.html
If modlem isn't installed, lix-originals.py explains what to do. With
--modlem-source, it offers to build modlem with Rust's cargo and install it
into local/originals/tools/ (it asks first; --yes agrees). It never installs
anything system-wide and never downloads anything by itself. Rust is
available from https://rustup.rs

Check what your computer can import:

    python tools/originals/lix-originals.py doctor

Usage
-----

Run from the Lix folder (or pass --lix <Lix folder>). On systems where
`python' is Python 2 or missing, type `python3' instead.

    python tools/originals/lix-originals.py import Lemmings_Disk1.ipf Lemmings_Disk2.ipf
    python tools/originals/lix-originals.py import OhNo.ipf Xmas1991.adf Xmas1992.adf
    python tools/originals/lix-originals.py --modlem-source modlem-src.tar.gz import C:/Games/XMASLEM

The tool prints what it made, e.g. "Lemmings: 120 one-player, 20 two-player",
and checks every level it wrote: each tile that a level names must exist,
every level must have a hatch and a goal, every two-player level two goals.
Every module it writes is checked for a consistent file structure. If a
check fails, it says so and exits with status 1. The whole import takes
about half a minute.

Then start Lix:

    Menu theme      Options -> Graphics -> Menu theme, or try it once with:
                    lix --theme=lemmings
    One-player      Single Player -> the folders orig-lemmings, orig-ohno,
    levels          orig-xmas1991, orig-xmas1992
    Two-player      Local Battle (Windows, two mice or touchpads)
    levels          -> 2p -> orig-lemmings, orig-ohno

The level files are named after their place on the disk and their title,
e.g. lem-s080-there-can-be-only-one.txt: s = level slot, o = a level of
Lemmings' second table that reuses the map of the same slot with other
skills and title, a = Amiga and d = DOS record of a Christmas demo. The
browser sorts them by that name, not by the games' rating order.

Options of `import':

    --lix DIR             the Lix folder; default: two folders above this
                          script (this option goes before `import')
    --yes                 agree to all questions, e.g., in scripts
    --modlem PATH         use this modlem program
    --modlem-source SRC   build modlem from this source folder or archive
                          if no modlem is found (also: $LIX_MODLEM, PATH)
    --no-levels           make the menu themes only
    --overtime SECONDS    overtime of the two-player levels (default 60)
    --count-2p MODE       lix per player in two-player levels:
                            original  40, and with "Next level" 40 plus
                                      the lix saved in the previous level,
                                      at most 80 (default, as the original)
                            level     the level's own count, carried over
                                      the same way
                            total     half the level's count, no carry-over
                            per-player  the level's count, no carry-over
    --release-2p MODE     turns: the players take turns, one lix per
                          interval in total (default, as the original);
                          shared-only: only where both share one hatch;
                          simultaneous: Lix's usual release
    --nuke-2p MODE        all: the nuke starts when both players have pressed
                          it (default, as the original); lix: Lix's own nuke
    --oneway MODE         drop: one-way walls are left out (default);
                          overlay: their arrows are drawn, without effect
    --no-level-music      don't write the original tune into the levels
    --no-music            don't convert the tunes into modules

Running it again replaces the themes, levels and tunes with fresh ones; the
output is the same for the same input. A run with fewer games keeps the
levels and tunes of the other games. The tool never replaces a file in
local/music/ that it didn't write itself: it warns and keeps yours. To remove
all converted levels, their tiles, and the converted tunes (themes, your own
music files, and local/originals/ stay):

    python tools/originals/lix-originals.py clean

This removes exactly the files listed in local/images/orig/_manifest.X.txt.

Converted levels
----------------

What you get: 260 levels from the four Amiga games: Lemmings 120 one-player
and 20 two-player, Oh No! More Lemmings 100 and 10, Xmas Lemmings 1991 4
(6 with the DOS demo), Xmas Lemmings 1992 4. The conversion knows these
releases by a checksum of their level and graphics files; other versions are
reported and not converted. Each level folder has a _conversion-report.X.txt
that lists, per level, what was converted how and what is approximate.

Terrain, steel, hatches, goals, traps, water, fire, and decorations come from
the game's own files. The terrain of every level was checked pixel by pixel
against a renderer of the original's drawing rules, in Lix itself as well.

Two-player levels follow the rules of the original's two-player mode, with
level keys that this fork of Lix adds (see doc/formats/level.txt):

  - Player 1 plays blue on the left half, player 2 green on the right half.
    Each goal belongs to the player of its flag's colour; green gets the
    first hatch of the level. Green's lix start facing left, blue's facing
    right; a hatch that both players share is written twice for that.
  - Each player has 40 lix. In a Local Battle match, "Next level" gives each
    player 40 plus the lix that player saved in the previous level, at most
    80 (#INITIAL 40, #CARRY_OVER_MAX 80).
  - The players take turns: one lix per spawn interval in total, green
    first (#SPAWN_IN_TURNS 1).
  - The nuke starts only when both players have pressed it
    (#NUKE_NEEDS_ALL 1).
  - 60 seconds of overtime.

Known differences from the original games:

  - Lix's physics, not the original's: lix walk, climb, build and fall like
    lix. Many one-player levels play differently; some may be easier,
    harder, or not solvable the intended way.
  - No time limits in one-player levels.
  - The release rate is fixed at the level's value; Lix can't raise it
    during play.
  - One-way walls are left out (Lix has none).
  - The bomber becomes Lix's imploder.
  - Objects that the original draws in front of terrain, or only over
    terrain, are drawn behind terrain.
  - Steel is per pixel: terrain added later inside a steel area isn't steel.
  - The start of the view isn't kept; Lix starts at the hatch.
  - Lemmings' four levels with a pre-drawn picture: the picture's position
    is an assumption that fits the levels, not proven.
  - The original level order isn't kept; see the file names above.

Music
-----

Each converted level names the tune that the original plays in it, e.g.
$MUSIC orig-lemmings/cancan. In that level, Lix plays a file
local/music/orig-lemmings/cancan.<ext> if there is one, else random music.

Converted tunes: `import' converts the tunes of the Amiga games into Impulse
Tracker modules under exactly these names: 22 of Lemmings (21 level tunes and
the intro tune, intro.it, which no level uses), 6 of Oh No! More Lemmings, and
rudi, jb, kw of the Christmas demos (orig-xmas/; the 1991 demo has rudi only).
The notes, instruments, pitches and tempo come from the games' own files and
the original player's rules. The samples are stored four times oversampled,
so that Lix's module player sounds like the linear interpolation of PC players
of Amiga music; this makes each file about 1 MB (0.5-1.7 MB). Each module's
volume is set from the peak of a model of the original player, so that all
tunes play about equally loud.

Modules play with an Amiga-style stereo mix by default, like recordings of
Amiga music: each side gets part of the other side. To hear the hard
left/right panning of the Amiga's four voices instead, set
musicAmigaStereo false in user/options.sdl (see doc/cmdargs.txt).

Known limits: tim4, beastI and tenlemmings differ in places from reference
recordings made with an Amiga music player; the cause isn't known. The intro
tune and the Christmas tunes haven't been compared with any reference.

Your own recordings: the soundtrack isn't included, and local/ is
git-ignored. If you have recordings of the soundtrack (e.g. MP3s), give each
the name of its tune and put it next to the modules, e.g.
local/music/orig-lemmings/cancan.mp3. Lix plays .ogg, .opus, .flac, .wav,
.mp3 and the modules .it, .xm, .s3m, .mod. If several files have the same
name, Lix prefers .ogg, .opus, .flac, .wav, .mp3, then .it, .xm, .s3m, .mod
(doc/formats/level.txt): a recording beats the converted module of the same
name. The files in local/music/ also take part in Lix's random choice of
music for other levels. Don't share these files either.

The tunes and the first level that plays each one. Lemmings cycles through
its 17 level tunes from Fun 1 on (Fun 18 plays cancan again, and so on);
four levels with a pre-drawn picture have their own tune. Oh No! More
Lemmings cycles through 6 tunes from Tame 1. The two-player levels follow
the same cycle from their own first level.

    orig-lemmings/cancan      Fun 1  (the can-can from Offenbach's
                                      Orpheus in the Underworld)
    orig-lemmings/lemming1    Fun 2
    orig-lemmings/tim2        Fun 3
    orig-lemmings/lemming2    Fun 4
    orig-lemmings/tim8        Fun 5
    orig-lemmings/tim3        Fun 6
    orig-lemmings/tim5        Fun 7
    orig-lemmings/doggie      Fun 8
    orig-lemmings/tim6        Fun 9
    orig-lemmings/lemming3    Fun 10
    orig-lemmings/tim7        Fun 11
    orig-lemmings/tim9        Fun 12
    orig-lemmings/tim1        Fun 13
    orig-lemmings/tim10       Fun 14
    orig-lemmings/tim4        Fun 15
    orig-lemmings/tenlemmings Fun 16
    orig-lemmings/mountain    Fun 17
    orig-lemmings/beastI      Fun 22     (pre-drawn picture)
    orig-lemmings/menace      Tricky 14  (pre-drawn picture)
    orig-lemmings/awesome     Taxing 15  (pre-drawn picture)
    orig-lemmings/beastII     Mayhem 22  (pre-drawn picture)
    orig-ohno/tune1           Tame 1
    orig-ohno/tune2           Tame 2
    orig-ohno/tune3           Tame 3
    orig-ohno/tune5           Tame 4
    orig-ohno/tune6           Tame 5
    orig-ohno/tune4           Tame 6
    orig-xmas/rudi            Xmas 1991 and 1992, level 1 (1991: every level)
    orig-xmas/jb              Xmas 1992, level 2
    orig-xmas/kw              Xmas 1992, level 3

Each _conversion-report.X.txt lists the tune of every level ([music]). The
two levels that only the DOS version of the 1991 demo has get no tune.

What comes from where
---------------------

Themes, Amiga: the main-menu picture `Icons' gives the logo, the dirt texture
(Lix synthesizes a seamlessly repeating tile from clean patches of it), the
lemming holding the blank yellow sign, and the colors of the signs. The game
program `Code' gives the menu font (Lemmings and Oh No! only). The sample
banks `BasicFX' and `FullFX' give sounds for menu clicks, skill buttons,
assignments, "Let's go", the hatch, the nuke ("Oh no!"), splat, steel, the
last bricks, explosions, lix in the goal, lix falling out of the level,
water, and fire; see SOUNDS in lixoriginals/sfx.py. The choice follows the
game program: each event gets the sample the original plays for it, at the
pitch the original plays it at (not the rate in the sample's header), and
only the part the original plays. Each sample is scaled to the loudness of
Lix's own sound for that event. Other events keep Lix's own sounds; so do
water and fire for the Xmas demos, whose disks have no `FullFX'.

Themes, DOS: main.dat's menu graphics give background, logo, the blank sign
(the sound sign), and the menu font. DOS pixels are not square; the tool
stretches the art to 4:3. The DOS games have no sampled sounds for this.

Levels: the level records `LevelNNN' (and Lemmings' `oddtable'), the
graphics sets `GroundN' and `ObjectsN' with their descriptions in
`leveldata', Lemmings' pictures `special0-3', and, for the tune of each
level, the play order in `leveldata' and the music routine in the game
program (`Code', or the Christmas demos' `demo', which is unpacked from its
Imploder compression on the fly). Code: lixoriginals/levels.py,
levelsrc.py, levelconv.py, imploder.py.

Tunes: the tune files named in the tune table of `leveldata', their
instruments (8SVX files named in its instrument table, unpacked where the
games packed them), the table's position from the music routine in the game
program, and for Lemmings' intro the tune inside disk 1's `main' with the
sample bank `noises'. Code: lixoriginals/music.py, tunefmt.py, tuneconv.py,
tunepeak.py, itfile.py.

The theme format is documented in doc/formats/theme.txt.

Troubleshooting
---------------

The tool reports problems per input and continues with the others. Typical:

    "neither an IPF nor an ADF image"   wrong file, or a different format
    "checksum errors in ..."            damaged disk image; the files that
                                        are listed may be broken
    "Python can't unpack this old zip"  unpack the zip with another program
                                        and pass the folder
    "not a disk of a game that this tool knows"   e.g., a data disk
    "files missing ... pass all disks"  a game's disks came in separate runs
    "unknown version of the level files"
                                        a release that the level conversion
                                        doesn't know; themes still work

In Lix, user/log.txt shows how the theme loaded (lines starting with "Theme"),
which tiles a level couldn't find, and which music file plays ("Music:").
