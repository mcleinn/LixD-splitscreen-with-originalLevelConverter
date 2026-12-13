module game.core.seat;

/*
 * A Seat is what one local player sees and controls: a part of the screen
 * with an own map view on top and an own panel below it.
 *
 * Usually, the Game has exactly one Seat that covers the entire screen.
 * In a local split-screen battle (View.localBattle, --multimouse), the Game
 * has one Seat per local mouse player, and each Seat controls its own team.
 * The Game selects one Seat at a time (and that Seat's mouse player), then
 * runs the existing input and drawing code for it.
 */

import std.algorithm;
import std.range;

import basics.rect;
import file.language;
import opt = file.option.allopts;
import game.core.chatarea;
import game.panel.base;
import graphic.camera.mapncam;
import net.style;

class Seat {
    int mousePlayer; // for hardware.mouse.selectMousePlayer
    Style style; // the team that this seat controls, unused without split
    Rect viewport; // in screen pixels, map on top, panel below

    MapAndCamera map; // see comment at Game.map
    Panel pan;
    ChatArea chat; // only in split screen, then never null
    long altickHighlightGoalsUntil; // 0 means: don't highlight goals
}

/*
 * Teams for playtesting a multiplayer level alone:
 * There, team (playtestStyles[i]) belongs to local player i.
 */
enum playtestStyles = [
    Style.red, Style.blue, Style.yellow, Style.green,
    Style.purple, Style.orange, Style.black, Style.grey ];

/*
 * Teams for the local battle: Local player i, who plays in the i-th view
 * from the left, controls team (localBattleStyles[i]).
 * The two-player mode of the original Lemmings has a blue player in the
 * left half (mouse in port 1) and a green player in the right half (mouse
 * in port 2), see the conversion notes. Green sorts before blue, thus green
 * gets slot 0: the first hatch, the first goal, the first turn to spawn,
 * which the converted levels give to the original's green player.
 * More players get Lix's usual colors.
 */
enum localBattleStyles = [
    Style.blue, Style.green, Style.red, Style.yellow,
    Style.purple, Style.orange, Style.black, Style.grey ];

/*
 * How we call local player (i), counting from 0, in the replay, on the
 * score boards, on the device-claiming screen, and after the game.
 * Player 1 is the user who started Lix, but the others need names, too.
 */
string localBattlePlayerName(in int i)
{
    return i == 0 && opt.userName != "" ? opt.userName
        : Lang.localBattlePlayer.translf(i + 1);
}

/*
 * The parts of the screen for (numSeats) split-screen players, left to right.
 * Each Rect is in screen pixels and spans the full height (map and panel).
 * For 3 or 4 players, or for viewports on several monitors inside one large
 * window, change this list. The rest of the game only reads these Rects.
 */
Rect[] splitScreenViewports(in int numSeats, in int screenXl, in int screenYl)
in { assert (numSeats >= 1); }
do {
    return iota(numSeats).map!(i => Rect(
        i * screenXl / numSeats, 0,
        (i + 1) * screenXl / numSeats - i * screenXl / numSeats, screenYl)
    ).array;
}

unittest {
    const r = splitScreenViewports(2, 1921, 800);
    assert (r.length == 2);
    assert (r[0] == Rect(0, 0, 960, 800));
    assert (r[1] == Rect(960, 0, 961, 800));
}
