Importing from your own copies of the original Lemmings games
=============================================================

lix-originals.py reads the disk images or game folders of Lemmings games
that you own and makes local Lix content from them:

    local/themes/<game>/          a menu theme: background, logo, signs,
                                  colors, menu font, menu and game sounds
                                  (choose it in Options -> Graphics)
    local/originals/<game>/files/ the game's files, as read from the disks
    local/originals/<game>/levels/ the game's levels as raw 2048-byte records
                                  (DOS .LVL layout). Lix can't play these yet;
                                  a converter to Lix levels is future work.

Lix contains no original data, and this tool contains only code and file
format knowledge. Everything it writes goes into the folder local/, which
git ignores. Keep it there: Don't commit, share, or upload anything that
this tool writes, nor screenshots of it. The games are copyrighted.

Supported inputs
----------------

    Amiga Lemmings, both disks         IPF images (best), or ADF copies
    Amiga Oh No! More Lemmings         IPF image, or ADF copy
    Amiga Xmas Lemmings 1991 and 1992  ADF images of the demo disks
    DOS Lemmings, DOS Xmas Lemmings    the game folder (with MAIN.DAT),
                                       or a .zip of it

You may pass files, .zip archives with disk images inside, or folders that
contain any of these. Pass all disks of a game in the same run: Lemmings has
the menu picture on disk 2 and the menu font on disk 1.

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

Run from the Lix folder (or pass --lix <Lix folder>):

    python tools/originals/lix-originals.py import Lemmings_Disk1.ipf Lemmings_Disk2.ipf
    python tools/originals/lix-originals.py import OhNo.ipf Xmas1991.adf Xmas1992.adf
    python tools/originals/lix-originals.py --modlem-source modlem-src.tar.gz import C:/Games/XMASLEM

Then start Lix and choose the theme in Options -> Graphics -> Menu theme,
or try it once with: lix --theme=lemmings

Options:

    --lix DIR             the Lix folder; default: two folders above this script
    --yes                 agree to all questions, e.g., in scripts
    --modlem PATH         use this modlem program
    --modlem-source SRC   build modlem from this source folder or archive
                          if no modlem is found (also: $LIX_MODLEM, PATH)

Running it again replaces the themes with fresh ones; the output is the same
for the same input.

What comes from where
---------------------

Amiga: the main-menu picture `Icons' gives the logo, the dirt texture (Lix
synthesizes a seamlessly repeating tile from clean patches of it), the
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

DOS: main.dat's menu graphics give background, logo, the blank sign
(the sound sign), and the menu font. DOS pixels are not square; the tool
stretches the art to 4:3. The DOS games have no sampled sounds for this.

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

In Lix, user/log.txt shows how the theme loaded (lines starting with "Theme").
