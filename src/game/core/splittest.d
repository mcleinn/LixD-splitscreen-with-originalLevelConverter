module game.core.splittest;

/*
 * Developer-only self-test for the local split-screen battle, see
 * doc/cmdargs.txt, --splitscreen-selftest. hardware.mouse and
 * hardware.keyboard ignore the real devices then. We feed synthetic input
 * to the mouse players, log what the game does, take screenshots into
 * ./export/, and exit the program after a few seconds.
 *
 * Scenarios:
 *  play: Both players choose skills with their mouse in the same tick,
 *        the keyboard chooses a skill (player 1 only), player 1 edge-scrolls,
 *        then both players click their own lixes in the same tick, then
 *        player 2 clicks an opponent's lix (must not assign).
 *  end:  Both players double-click their nuke buttons. The game should end
 *        and show the outcome screen.
 *  flow: Start without --multimouse, go through the local battle's menus,
 *        see mainloop.flowtest. That module drives the menus, this module
 *        drives the games of the flow, see scriptFlowGame.
 */

import std.algorithm;
import std.conv;
import std.format;
import std.range;

import basics.help : len;
import basics.rect;
import file.key.key;
import file.language;
import file.log;
import opt = file.option.allopts;
import game.core.assignee;
import game.core.game;
import game.core.seat;
import game.core.view;
import game.panel.nuke;
import gui;
import net.phyu;
import physics.tribe;

static import hardware.display;
static import hardware.keyboard;
static import hardware.mouse;
static import hardware.scrshot;

public:

void enableSplitScreenSelfTest(in string scenario)
{
    _scenario = scenario;
    logf("Selftest: scenario `%s' enabled", scenario);
}

bool splitScreenSelfTestIsOn() nothrow @safe @nogc { return _scenario != ""; }
bool splitScreenSelfTestWantsExit() nothrow @safe @nogc { return _exit; }
string splitScreenSelfTestScenario() nothrow @safe @nogc { return _scenario; }

// For mainloop.flowtest: Feed the next injection, see InjectInput below.
int selfTestTick() nothrow @safe @nogc { return _tick; }
void selfTestMousePos(in int player, in Point pos) { _ins[player].pos = pos; }
void selfTestMouseLeft(in int player, in bool held)
{
    _ins[player].left = held;
}
void selfTestKey(in int a5KeyId, in bool down)
{
    _keys ~= SyntheticKey(a5KeyId, down);
}
void selfTestScreenshot(in string label) { _screenshotLabel = label; }
void selfTestExitSoon() { _exitAtTick = _tick + 3; }

Point selfTestCenterOf(in Element e) { return centerOf(e); }

// Call from the main loop once per tick after drawing, before flipping.
void splitScreenSelfTestAfterDraw()
{
    if (! splitScreenSelfTestIsOn) {
        return;
    }
    ++_tick;
    if (_screenshotLabel != "") {
        immutable prefix = format!"splitselftest-%dx%d-%s%s"(
            hardware.display.displayXl, hardware.display.displayYl,
            _scenario == "flow" ? "flow-" : "", _screenshotLabel);
        hardware.scrshot.takeScreenshot(prefix);
        logf("Selftest: screenshot %s at tick %d", prefix, _tick);
        _screenshotLabel = "";
    }
    if (_scenario == "end" && _gameTicks > 0
        && _tick - _lastGameTick == 90
    ) {
        logf("Selftest: no game for 1.5 seconds, game has ended");
        _screenshotLabel = "9-after-game";
    }
    if (_tick == _exitAtTick
        || _tick > (_scenario == "flow" ? watchdogTicksFlow : watchdogTicks)
    ) {
        logf("Selftest: exit at tick %d (%s)", _tick,
            _tick == _exitAtTick ? "script done" : "watchdog");
        _exit = true;
    }
    if (_scenario == "end" && _gameTicks > 0
        && _tick - _lastGameTick == 150
    ) {
        _exitAtTick = _tick + 1;
    }
}

/*
 * Call from the main loop after hardware.mouse.calc() and
 * hardware.keyboard.calc(), before the GUI and the game read the input.
 * This feeds what the script decided during the previous tick.
 */
void splitScreenSelfTestInjectInput()
{
    if (! splitScreenSelfTestIsOn) {
        return;
    }
    foreach (int i; 0 .. hardware.mouse.numMousePlayers) {
        if (_gameTicks == 0 && _scenario != "flow") {
            _ins[i].pos = hardware.mouse.mousePlayerOnScreen(i);
        }
        hardware.mouse.injectSyntheticMouse(i, _ins[i].pos,
            _ins[i].left, _ins[i].right);
    }
    foreach (k; _keys) {
        hardware.keyboard.injectSyntheticKey(k.a5KeyId, k.down);
    }
    _keys = null;
}

// Call at the end of Game.work(). The game may end during work().
void splitScreenSelfTestAfterGameCalc(Game game)
{
    if (! splitScreenSelfTestIsOn) {
        return;
    }
    logNewPlies(game);
    if (game.gotoMainMenu) {
        say("game ends after phyu %d, view %s, trophy of local tribe %s",
            game.nurse.now, game.view, game.halfTrophyOfLocalTribe);
        foreach (sc; game.nurse.scores) {
            say("score %s", sc);
        }
    }
}

// Call at the start of Game.work(). This runs the script for this tick.
void splitScreenSelfTestBeforeGameCalc(Game game)
{
    if (! splitScreenSelfTestIsOn) {
        return;
    }
    if (game !is _lastGame) {
        // The flow test plays several games in one run.
        _lastGame = game;
        _gameTicks = 0;
        _pliesLogged = 0;
        ++_gamesSeen;
    }
    ++_gameTicks;
    _lastGameTick = _tick;
    logNewPlies(game);
    if (_scenario == "end") {
        scriptEnd(game, _gameTicks);
    }
    else if (_scenario == "flow") {
        scriptFlowGame(game, _gamesSeen, _gameTicks);
    }
    else {
        scriptPlay(game, _gameTicks);
    }
}

///////////////////////////////////////////////////////////////////////////////
private: //////////////////////////////////////////////////////////////////////
///////////////////////////////////////////////////////////////////////////////

enum watchdogTicks = 60 * 10 + 30;
enum watchdogTicksFlow = 60 * 12;

struct SyntheticMouse {
    Point pos;
    bool left;
    bool right;
}

string _scenario; // "" means: test is off
bool _exit;
int _tick; // main loop ticks
int _gameTicks; // calls to Game.work
int _lastGameTick;
int _exitAtTick = -1;
string _screenshotLabel; // "" means: don't take a screenshot
SyntheticMouse[hardware.mouse.maxMousePlayers] _ins;
struct SyntheticKey { int a5KeyId; bool down; }
SyntheticKey[] _keys; // to inject during the next tick
size_t _pliesLogged;
Game _lastGame; // to tell games apart, never dereferenced
int _gamesSeen;

// play scenario
Ac[] _wantedSkill; // per seat, chosen with the mouse
Ac _keyboardSkill = Ac.nothing;
bool[] _assigned; // per seat
int _assignAttempts;
int _firstAssignTick = -1;
bool _crossClickDone;
int _crossClickTick = -1;
int _pliesBeforeCrossClick;

void say(Args...)(string fmt, Args args)
{
    // logf is @safe, but Point.toString isn't.
    logf("Selftest: %s", format(fmt, args));
}

Rect mapRectOf(in Seat seat)
{
    return Rect(seat.viewport.x, seat.viewport.y, seat.viewport.xl,
        gui.mapYls.to!int);
}

Point centerOf(in Element e)
{
    return Point((e.xs + e.xls / 2).to!int, (e.ys + e.yls / 2).to!int);
}

void collect(T)(Element root, ref T[] found)
{
    if (auto t = cast(T) root) {
        found ~= t;
    }
    foreach (ch; root.children) {
        collect!T(ch, found);
    }
}

SkillButton[] availableSkillButtons(Seat seat)
{
    SkillButton[] all;
    collect!SkillButton(seat.pan, all);
    return all.filter!(b => b.skill != Ac.nothing && b.number != 0).array;
}

void logSeats(Game game, in string when)
{
    foreach (i, seat; game._seats.enumerate!int) {
        say("%s: seat %d, mouse player %d, style %s, viewport %s,"
            ~ " camera focus %s, zoom %s, chosen skill %s, cursor %s", when,
            i, seat.mousePlayer, seat.style, seat.viewport,
            seat.map.focus, seat.map.zoom, seat.pan.chosenSkill,
            hardware.mouse.mousePlayerOnScreen(seat.mousePlayer));
    }
}

void logNewPlies(Game game)
{
    const plies = game.replay.allPlies;
    foreach (ply; plies[min(_pliesLogged, plies.length) .. $]) {
        const owner = ply.by in game.replay.players;
        say("ply in replay: by PlNr %d (%s, style %s), phyu %d, %s",
            ply.by, owner ? owner.name : "?",
            owner ? owner.style.to!string : "?", ply.when,
            ply.isNuke ? "NUKE" : format!"skill %s to lix %d of style %s"(
                ply.skill, ply.toWhom.id, ply.toWhom.owner));
    }
    _pliesLogged = plies.length;
}

void moveToMapCenter(Game game, int seatNr)
{
    const seat = game._seats[seatNr];
    _ins[seat.mousePlayer].pos = mapRectOf(seat).center;
}

// Press at t, release at t + 1, for all mouse players in (who).
void clickAt(int[] who, int tick, int now)
{
    foreach (pl; who) {
        if (now == tick) _ins[pl].left = true;
        if (now == tick + 1) _ins[pl].left = false;
    }
}

/*
 * Screen point to aim at a lix of (tribe) inside (seat)'s map, or
 * Point(-1, -1) if none is visible there. Uses the game's own conversion
 * from mouse to land: Read the land under the seat's current cursor, then
 * go from there by the zoomed distance.
 */
Point findLixOnScreen(Game game, in int seatNr, in Style ofTribe,
    out int lixId)
{
    Point ret = Point(-1, -1);
    lixId = -1;
    game.forEachSeat(() {
        if (game._seatNr != seatNr) {
            return;
        }
        const Rect area = mapRectOf(game.seat);
        immutable Point cur = hardware.mouse.mouseOnScreen;
        immutable Point mol = game.map.mouseOnLand;
        immutable float zoom = game.map.zoom;
        const tribe = game.cs.tribes[ofTribe];
        foreach (int id, lix; tribe.lixvec.enumerate!int) {
            // Walkers accept all skills that we choose, fallers don't.
            if (! lix.healthy || lix.ac != Ac.walker) {
                continue;
            }
            immutable Point land = Point(lix.ex, lix.ey - 6);
            immutable Point scr = cur + Point(
                (game.map.topology.distanceX(mol.x, land.x) * zoom).to!int,
                (game.map.topology.distanceY(mol.y, land.y) * zoom).to!int);
            if (scr.x >= area.x + 20 && scr.x < area.x + area.xl - 20
                && scr.y >= area.y + 20 && scr.y < area.y + area.yl - 20
            ) {
                ret = scr;
                lixId = id;
                return;
            }
        }
    });
    return ret;
}

void scriptPlay(Game game, in int t)
{
    immutable int n = game._seats.len;
    if (t == 1) {
        say("game view %s, split screen %s, %d seats, %d mouse players,"
            ~ " %d players in replay", game.view, game.isSplitScreen, n,
            hardware.mouse.numMousePlayers, game.replay.numPlayers);
        foreach (int i; 0 .. n) {
            moveToMapCenter(game, i);
        }
        _wantedSkill.length = n;
        _assigned.length = n;
    }
    if (t == 2) {
        logSeats(game, "start");
    }
    // Each player chooses a different skill with the mouse, same tick.
    if (t == 10) {
        foreach (i, seat; game._seats.enumerate!int) {
            auto avail = availableSkillButtons(seat);
            if (avail.empty) {
                say("seat %d has no skills", i);
                continue;
            }
            auto b = avail[(i + 1) % avail.length];
            _wantedSkill[i] = b.skill;
            _ins[seat.mousePlayer].pos = centerOf(b);
            say("seat %d: mouse to own skill button %s at %s", i,
                b.skill, centerOf(b));
        }
    }
    clickAt(iota(n).array, 12, t);
    if (t == 15) {
        logSeats(game, "after mouse skill choice");
        foreach (i, seat; game._seats.enumerate!int) {
            say("CHECK seat %d chose %s with the mouse: %s", i,
                _wantedSkill[i],
                seat.pan.chosenSkill == _wantedSkill[i] ? "PASS" : "FAIL");
        }
    }
    if (t == 16) {
        _screenshotLabel = "1-skills";
    }
    // Keyboard hotkey for a skill: Only player 1 may react.
    if (t == 20) {
        auto avail = availableSkillButtons(game._seats[0]);
        foreach (b; avail) {
            const keys = opt.keySkill[b.skill].value;
            if (b.skill == _wantedSkill[0] || (n > 1
                && b.skill == _wantedSkill[1]) || keys.empty
                || keys[0].type != Key.Type.keyboardKey
            ) {
                continue;
            }
            _keyboardSkill = b.skill;
            say("keyboard: press hotkey for %s (A5 key %d)",
                b.skill, keys[0].keyboardKey);
            _keys ~= SyntheticKey(keys[0].keyboardKey, true);
            break;
        }
    }
    if (t == 21 && _keyboardSkill != Ac.nothing) {
        const keys = opt.keySkill[_keyboardSkill].value;
        _keys ~= SyntheticKey(keys[0].keyboardKey, false);
    }
    if (t == 24) {
        logSeats(game, "after keyboard hotkey");
        if (_keyboardSkill == Ac.nothing) {
            say("CHECK keyboard: no suitable keyboard hotkey, SKIPPED");
        }
        else {
            say("CHECK keyboard chose %s for seat 0: %s", _keyboardSkill,
                game._seats[0].pan.chosenSkill == _keyboardSkill
                ? "PASS" : "FAIL");
            foreach (i, seat; game._seats[1 .. $].enumerate!int) {
                say("CHECK keyboard left seat %d at %s: %s", i + 1,
                    _wantedSkill[i + 1],
                    seat.pan.chosenSkill == _wantedSkill[i + 1]
                    ? "PASS" : "FAIL");
            }
        }
        foreach (int i; 0 .. n) {
            moveToMapCenter(game, i);
        }
    }
    // Player 1 scrolls at the right edge of its own map. Others hold still.
    static Point[] focusBefore;
    if (t == 30) {
        focusBefore = game._seats.map!(s => s.map.focus).array;
        const r = mapRectOf(game._seats[0]);
        // Toward the middle of the level, there's more room to scroll.
        immutable bool right = game._seats[0].map.focus.x
            < game._seats[0].map.topology.xl / 2;
        _ins[game._seats[0].mousePlayer].pos = Point(right
            ? r.x + r.xl + 50 : r.x - 50, r.y + r.yl / 2); // clamps to edge
        say("seat 0: cursor to %s edge of own viewport",
            right ? "right" : "left");
    }
    if (t == 31) {
        say("seat 0: cursor is at %s, own area is %s",
            hardware.mouse.mousePlayerOnScreen(game._seats[0].mousePlayer),
            game._seats[0].viewport);
    }
    if (t == 50) {
        logSeats(game, "after edge scrolling");
        foreach (i, seat; game._seats.enumerate!int) {
            immutable moved = seat.map.focus != focusBefore[i];
            immutable bool fitsX = ! seat.map.topology.torusX
                && seat.map.topology.xl * seat.map.zoom <= seat.viewport.xl;
            say("CHECK seat %d camera %s -> %s: %s", i, focusBefore[i],
                seat.map.focus, (i == 0) == moved ? "PASS"
                : i == 0 && fitsX ? "SKIPPED (level fits, can't scroll)"
                : "FAIL");
        }
        _screenshotLabel = "2-scrolled";
        moveToMapCenter(game, 0);
    }
    // Both players click one of their own lixes in the same tick.
    if (t >= 60 && t % 15 == 0 && _clickTick < 0
        && _assigned.canFind(false)
        && _assignAttempts < 25
    ) {
        ++_assignAttempts;
        int[] who;
        Point[] aims;
        string[] msgs;
        foreach (i, seat; game._seats.enumerate!int) {
            if (_assigned[i]) {
                continue;
            }
            int id;
            immutable p = findLixOnScreen(game, i, seat.style, id);
            if (p.x < 0) {
                scrollSeatToward(game, i, seat.style);
                continue;
            }
            // Still edge-scrolling would move the lix away from (p).
            immutable cur = hardware.mouse.mousePlayerOnScreen(
                seat.mousePlayer);
            if (cur.x == seat.viewport.x
                || cur.x == seat.viewport.x + seat.viewport.xl - 1
            ) {
                moveToMapCenter(game, i);
                continue;
            }
            who ~= seat.mousePlayer;
            aims ~= p;
            msgs ~= format!"seat %d: aim at own lix %d (%s) at %s, skill %s"(
                i, id, seat.style, p, seat.pan.chosenSkill);
        }
        // Prefer that all players click in the same tick. Wait for lixes.
        if (who.length > 0 && (who.length == _assigned.count(false)
            || _assignAttempts > 12)
        ) {
            foreach (j, pl; who) {
                _ins[pl].pos = aims[j];
                say("%s", msgs[j]);
            }
            _clickWho = who;
            _clickTick = t + 2;
            _pliesBeforeClick = game.replay.allPlies.length.to!int;
        }
    }
    if (_clickTick > 0) {
        clickAt(_clickWho, _clickTick, t);
        if (t == _clickTick + 1) {
            logUnderCursor(game, _clickWho);
        }
        // Physics may update only a few ticks later, then the replay has it.
        if (t == _clickTick + 8) {
            judgeOwnClicks(game);
            _clickTick = -1;
        }
    }
    if (_firstAssignTick > 0 && t == _firstAssignTick + 1) {
        _screenshotLabel = "3-assigned";
    }
    // Player 2 clicks an opponent's lix: No assignment may happen.
    if (n >= 2 && ! _crossClickDone && ! _assigned.canFind(false)
        && t > _firstAssignTick + 10
    ) {
        int id;
        immutable p = findLixOnScreen(game, 1, game._seats[0].style, id);
        if (p.x < 0) {
            scrollSeatToward(game, 1, game._seats[0].style);
        }
        else {
            _crossClickDone = true;
            _crossClickTick = t + 2;
            _ins[game._seats[1].mousePlayer].pos = p;
            _pliesBeforeCrossClick = game.replay.allPlies.length.to!int;
            say("seat 1: aim at opponent's lix %d (%s) at %s",
                id, game._seats[0].style, p);
        }
    }
    if (_crossClickTick > 0) {
        clickAt([game._seats[1].mousePlayer], _crossClickTick, t);
        if (t == _crossClickTick + 1) {
            _screenshotLabel = "4-cross-click";
        }
        if (t == _crossClickTick + 8) {
            immutable added = game.replay.allPlies.length.to!int
                - _pliesBeforeCrossClick;
            say("CHECK seat 1 clicked opponent's lix, new plies %d: %s",
                added, added == 0 ? "PASS" : "FAIL");
            _crossClickTick = -1;
        }
    }
    // Esc opens the dialog once, Esc again resumes. Physics run meanwhile.
    static Phyu phyuAtEsc;
    immutable escKey = opt.keyGameExit.value[0];
    if (escKey.type == Key.Type.keyboardKey) {
        if (t == 400 || t == 420) {
            _keys ~= SyntheticKey(escKey.keyboardKey, true);
        }
        if (t == 401 || t == 421) {
            _keys ~= SyntheticKey(escKey.keyboardKey, false);
        }
    }
    if (t == 403) {
        phyuAtEsc = game.nurse.now;
        say("CHECK Esc opened the exit dialog: %s",
            game.modalWindow !is null ? "PASS" : "FAIL");
        _screenshotLabel = "4b-esc-dialog";
    }
    if (t == 418) {
        say("CHECK physics continue during the dialog, phyu %d -> %d: %s",
            phyuAtEsc, game.nurse.now,
            game.nurse.now > phyuAtEsc ? "PASS" : "FAIL");
    }
    if (t == 424) {
        say("CHECK Esc again resumed: %s, game continues: %s",
            game.modalWindow is null ? "PASS" : "FAIL",
            game.gotoMainMenu ? "FAIL" : "PASS");
    }
    // Hovering the score graph pops up the board above the own panel.
    if (t == 440) {
        foreach (seat; game._seats) {
            ScoreGraph[] graphs;
            collect!ScoreGraph(seat.pan, graphs);
            if (graphs.length == 1) {
                _ins[seat.mousePlayer].pos = centerOf(graphs[0]);
            }
        }
    }
    if (t == 450) {
        _screenshotLabel = "4c-score-boards";
    }
    if (t == 480) {
        logSeats(game, "end");
        say("summary: assigned per seat %s, attempts %d, cross-click %s",
            _assigned, _assignAttempts, _crossClickDone);
        _screenshotLabel = "5-final";
        _exitAtTick = _tick + 3;
    }
}

// Put the seat's cursor at its left/right map edge to edge-scroll toward
// the first healthy lix of (ofTribe).
void scrollSeatToward(Game game, in int seatNr, in Style ofTribe)
{
    const seat = game._seats[seatNr];
    const tribe = game.cs.tribes[ofTribe];
    auto lixes = tribe.lixvec.filter!(l => l.healthy);
    if (lixes.empty) {
        return;
    }
    immutable dx = seat.map.topology.distanceX(
        seat.map.focus.x, lixes.front.ex);
    const r = mapRectOf(seat);
    _ins[seat.mousePlayer].pos
        = Point(dx > 0 ? r.x + r.xl - 1 : r.x, r.y + r.yl / 2);
}

// What the game sees under each of these mouse players' cursors now.
void logUnderCursor(Game game, in int[] mousePlayers)
{
    game.forEachSeat(() {
        if (! mousePlayers.canFind(game.seat.mousePlayer)) {
            return;
        }
        const uc = game.findUnderCursor(game.pan.chosenSkill);
        say("mouse player %d at %s, land %s, click %s: %d lix under cursor%s",
            game.seat.mousePlayer, hardware.mouse.mouseOnScreen,
            game.map.mouseOnLand, hardware.mouse.mouseClickLeft, uc.numLix,
            uc.best.empty ? "" : format!", best %s %d, %s, assignable %s"(
                uc.best.front.name.owner, uc.best.front.name.id,
                uc.best.front.lixxie.ac, game.canAssignTo(uc.best.front)));
    });
}

int[] _clickWho;
int _clickTick = -1;
int _pliesBeforeClick;

void judgeOwnClicks(Game game)
{
    const plies = game.replay.allPlies[_pliesBeforeClick .. $];
    say("clicks by mouse players %s produced %d plies", _clickWho,
        plies.length);
    foreach (i, seat; game._seats.enumerate!int) {
        if (! _clickWho.canFind(seat.mousePlayer)) {
            continue;
        }
        auto mine = plies.filter!(p => p.toWhom.owner == seat.style).array;
        if (mine.length == 0) {
            say("seat %d: no assignment yet (lix not assignable?)", i);
            continue;
        }
        const prof = mine[0].by in game.replay.players;
        immutable good = mine.length == 1 && ! mine[0].isNuke
            && prof && prof.style == seat.style;
        say("CHECK seat %d assigned %s to own lix %d with PlNr %d"
            ~ " (style %s), %d ply: %s", i, mine[0].skill,
            mine[0].toWhom.id, mine[0].by,
            prof ? prof.style.to!string : "?", mine.length,
            good ? "PASS" : "FAIL");
        _assigned[i] = true;
        if (_firstAssignTick < 0) {
            _firstAssignTick = _gameTicks;
        }
    }
    if (plies.any!(p => ! game._seats.canFind!(s => s.style
        == p.toWhom.owner))
    ) {
        say("CHECK plies to lixes of no seat: FAIL");
    }
}

void scriptEnd(Game game, in int t)
{
    immutable int n = game._seats.len;
    if (t == 1) {
        say("game view %s, split screen %s, %d seats", game.view,
            game.isSplitScreen, n);
        logSeats(game, "start");
        foreach (seat; game._seats) {
            NukeButton[] nukes;
            collect!NukeButton(seat.pan, nukes);
            assert (nukes.length == 1);
            _ins[seat.mousePlayer].pos = centerOf(nukes[0]);
            say("mouse player %d: to own nuke button at %s",
                seat.mousePlayer, centerOf(nukes[0]));
        }
    }
    clickAt(iota(n).array, 10, t);
    clickAt(iota(n).array, 14, t);
    if (t == 18) {
        _screenshotLabel = "1-nuked";
    }
    if (t == 30) {
        foreach (int i; 0 .. n) {
            moveToMapCenter(game, i);
        }
        immutable nukes = game.replay.allPlies.count!(p => p.isNuke);
        say("CHECK %d nukes in replay for %d seats: %s", nukes, n,
            nukes == n ? "PASS" : "FAIL");
    }
}

/*
 * Games of the flow test. Game 1: Both players choose skills with their
 * mice as in the play scenario, then both nuke as in the end scenario.
 * Game 2 (play again): Player 1 ends the game via the exit dialog.
 * Game 3 (after leaving and entering the local battle again): Both nuke.
 */
void scriptFlowGame(Game game, in int gameNr, in int t)
{
    immutable int n = game._seats.len;
    if (t == 1) {
        say("flow game %d: view %s, %d seats, styles %s, names %s", gameNr,
            game.view, n, game._seats.map!(s => s.style).array,
            game.replay.players.byValue.map!(p => p.name).array);
        say("CHECK flow game %d is a local battle with 2 seats: %s", gameNr,
            game.view == View.localBattle && n == 2 ? "PASS" : "FAIL");
    }
    if (gameNr == 1) {
        if (t <= 16) {
            scriptPlay(game, t);
        }
        else if (t > 20) {
            scriptEnd(game, t - 20);
        }
        return;
    }
    if (gameNr >= 3) {
        scriptEnd(game, t);
        return;
    }
    // Game 2
    if (t == 1) {
        foreach (int i; 0 .. n) {
            moveToMapCenter(game, i);
        }
    }
    immutable escKey = opt.keyGameExit.value[0];
    if (escKey.type == Key.Type.keyboardKey) {
        if (t == 20) _keys ~= SyntheticKey(escKey.keyboardKey, true);
        if (t == 21) _keys ~= SyntheticKey(escKey.keyboardKey, false);
    }
    TextButton findButton(in Lang text)
    {
        if (! game.modalWindow) {
            return null;
        }
        TextButton[] all;
        collect!TextButton(game.modalWindow, all);
        auto found = all.find!(b => b.text == text.transl);
        return found.empty ? null : found.front;
    }
    if (t == 24) {
        say("CHECK Esc opened the exit dialog: %s",
            game.modalWindow !is null ? "PASS" : "FAIL");
        if (game.modalWindow) {
            const w = game.modalWindow;
            const vp = game._seats[0].viewport;
            immutable inside = w.xs >= vp.x && w.xs + w.xls <= vp.x + vp.xl;
            say("exit dialog at x %s..%s, title `%s'", w.xs, w.xs + w.xls,
                w.windowTitle);
            say("CHECK exit dialog lies within player 1's viewport %s: %s",
                vp, inside ? "PASS" : "FAIL");
        }
        auto endButton = findButton(Lang.localBattleEndGame);
        say("CHECK exit dialog offers `%s': %s",
            Lang.localBattleEndGame.transl, endButton ? "PASS" : "FAIL");
        _screenshotLabel = "7-exit-dialog";
        // Player 2 tries to resume. Its cursor stays in its own viewport.
        if (auto resume = findButton(Lang.winAbortNetgameContinuePlaying)) {
            _ins[game._seats[1].mousePlayer].pos = centerOf(resume);
        }
    }
    clickAt([game._seats[1].mousePlayer], 26, t);
    if (t == 29) {
        say("CHECK player 2 can't close the dialog: %s",
            game.modalWindow !is null ? "PASS" : "FAIL");
        if (auto endButton = findButton(Lang.localBattleEndGame)) {
            _ins[game._seats[0].mousePlayer].pos = centerOf(endButton);
        }
    }
    clickAt([game._seats[0].mousePlayer], 31, t);
}
