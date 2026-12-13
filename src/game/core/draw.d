module game.core.draw;

import std.algorithm;
import std.array : array;
import std.conv; // replay sign
import std.math; // sin, for replay sign
import std.range : retro;
import std.string; // format
import std.typecons;

import basics.alleg5;
import basics.globals : dirDataMusic, ticksPerSecond;
import file.filename : VfsFilename;
import file.option : showFPS;
import game.core.assignee;
import game.core.game;
import game.panel.tooltip;
import graphic.camera.mapncam;
import graphic.color;
import graphic.cutbit; // replay sign
import physics.gadget;
import graphic.internal;
import graphic.torbit;
static import gui.context;
import hardware.display;
import hardware.music;
import hardware.tharsis;
import physics.tribe;
import physics.lixxie.fuse : drawAbilities; // onto opponents, behind our own
import tile.draw : drawAllTriggerAreas;

package void
implGameDraw(Game game) { with (game)
{
    version (tharsisprofiling)
        auto zo = Zone(profiler, "game entire implGameDraw()");
    nurse.applyChangesToLand();
    game.forEachSeat(() { game.drawOneSeat(); });
    assert (_effect);
    if (isSplitScreen) {
        _effect.announceTo(_seats.map!(s => s.chat.console).array);
    }
    _effect.calc(); // --timeToLive, moves. No physics, so OK to calc here.
    {
        auto drata = TargetBitmap(al_get_backbuffer(theA5display));
        game.drawSplitScreenSeams();
        game.drawReplaySign();
        game.drawTooltips();
    }
    game.ensureMusic();
}}
// end with(game), end implGameDraw()

private:

// Draw the currently selected seat's map view to its part of the screen.
void drawOneSeat(Game game) { with (game)
{
    {
        version (tharsisprofiling)
            auto zo2 = Zone(profiler, "game entire drawing to map");
        // speeding up drawing by setting the drawing target now.
        // This RAII struct is used in each innermost loop, too, but it does
        // nothing except comparing two pointers there if we've set stuff here.
        auto drata = TargetTorbit(map.torbit);
        map.clearSourceThatWouldBeBlitToTarget(level.bgColor);
        game.drawGadgets();

        if (modalWindow || ! pan.splatRulerIsOn || ! isMouseOnLand) {
            game.drawLand();
            game.pingOwnGadgets();
            game.drawGadgetExtrasOnTopOfPing();
        }
        else {
            _splatRuler.considerBackgroundColor(level.bgColor);
            _splatRuler.determineSnap(cs.lookup, map.mouseOnLand);
            _splatRuler.drawBelowLand(map.torbit);
            game.drawLand();
            game.pingOwnGadgets();
            game.drawGadgetExtrasOnTopOfPing();
            _splatRuler.drawAboveLand(map.torbit);
        }
        assert (_effect);
        if (isSplitScreen) {
            _effect.drawDebris(); // implGameDraw announces to all seats
        }
        else {
            _effect.draw(_chatArea.console);
        }
        game.drawAllLixes();

        if (pan.splatRulerIsOn) {
            drawAllTriggerAreas(level.gadgets, map.torbit);
        }
    }
    game.describeHoveredGadgetInPanel();
    game.drawMapToA5Display();
}}

void drawGadgets(Game game)
{
    version (tharsisprofiling)
        auto zone = Zone(profiler, "game draws gadgets");
    foreach (g; game.cs.allConstGadgets) {
        g.draw(game.cs.age, game.localTribe.style);
    }
}

void drawLand(Game game)
{
    version (tharsisproftsriling)
        auto zone = Zone(profiler, "game draws land to map");
    game.map.loadCameraRect(game.cs.land);
}

void pingOwnGadgets(Game game)
{
    if (game.cs.isPuzzle)
        return;
    immutable remains = game.seat.altickHighlightGoalsUntil - timerTicks;
    if (remains < 0) {
        return;
    }
    // Draw the glaring black-and-white rectangles.
    immutable int period = ticksPerSecond / 4;
    assert (period > 0);
    if (remains % period < period / 2)
        return;
    immutable sty = game.localTribe.style;
    foreach (g; game.nurse.gadgetsOfTeam(sty)) {
        enum th = 5; // thickness of the border
        immutable Rect inner = g.occ.selboxOnMap;
        immutable Rect outer = Rect(inner.topLeft - Point(th, th),
            inner.xl + 2*th, inner.yl + 2*th);
        game.map.torbit.drawFilledRectangle(outer, color.white);
        game.map.torbit.drawFilledRectangle(inner, color.black);
        g.draw(game.cs.age, sty);
    }
}

void drawGadgetExtrasOnTopOfPing(Game game)
{
    immutable sty = game.localTribe.style;
    foreach (g; game.nurse.gadgetsOfTeam(sty)) {
        g.drawExtrasOnTopOfLand(sty);
    }
    if (game.cs.nukeIsAssigningExploders && ! game.nurse.everybodyOutOfLix) {
        foreach (g; game.cs.goals) {
            g.drawNoSign();
        }
    }
}

void drawAllLixes(Game game)
{
    version (tharsisprofiling)
        auto zone = Zone(profiler, "game draws lixes");
    void drawTribe(in Tribe tr)
    {
        tr.lixvec.retro.filter!(l => ! l.marked).each!(l => l.draw);
        tr.lixvec.retro.filter!(l => l.marked).each!(l => l.draw);
    }
    with (game) {
        foreach (otherTribe; cs.tribes.allTribesEvenNeutral)
            if (otherTribe !is game.localTribe)
                drawTribe(otherTribe);
        foreach (li; localTribe.lixvec.retro) {
            li.drawAbilities();
        }
        drawTribe(localTribe);
    }
    const underCursor = game.findUnderCursor(game.pan.chosenSkill);
    game.describeHoveredLixInPanel(underCursor);
    // We'll show these tooltips in _panelExplainer. Better semantically is
    // _mapClickExplainer, but that will be big and glaring. Good or annoying?
    game._panelExplainer.suggestTooltip(underCursor.goodTooltips);
    if (! underCursor.best.empty && underCursor.best.front.facingOkay) {
        underCursor.best.front.lixxie.drawAgainHighlit();
    }
    game.drawLixHighlitByTweakerHover();
}

void drawLixHighlitByTweakerHover(Game game)
{
    if (! game._tweaker.hoversPly) {
        return;
    }
    const name = game._tweaker.hoveredPly.toWhom;
    // We assume that the tweaker will only ever appear in single-tribe games.
    if (name.id < game.localTribe.lixvec.length) {
        game.localTribe.lixvec[name.id].drawAgainHighlit();
    }
}

void describeHoveredLixInPanel(Game game, in UnderCursor underCursor)
{
    if (underCursor.numLix == 0) {
        game.pan.describeNoLixxie();
        return;
    }
    assert (! underCursor.best.empty);
    assert (underCursor.best.front.lixxie !is null);
    game.pan.describeLixxie(
        underCursor.best.front.lixxie,
        underCursor.best.front.name,
        underCursor.numLix);
}

void describeHoveredGadgetInPanel(Game game)
{
    if (game.isMouseOnLand) {
        const(Gadget) best = game.bestGadgetToDescribeOrNull();
        if (best !is null) {
            game.pan.describeGadget(game.cs.age, game.localTribe, best);
            return;
        }
    }
    game.pan.describeNoGadget();
}

private const(Gadget) bestGadgetToDescribeOrNull(Game game)
{
    immutable mol = game.map.mouseOnLand;
    Rebindable!(const(Gadget)) mediocreResult = null;

    foreach (g; game.cs.allConstGadgets) {
        if (! game.map.torbit.isPointInRectangle(mol, g.occ.selboxOnMap)) {
            continue;
        }
        immutable Rect trigA = g.tile.triggerArea + g.loc;
        if (game.map.torbit.isPointInRectangle(mol, trigA)) {
            return g; // An ideal result.
        }
        mediocreResult = g;
    }
    return mediocreResult;
}

void drawMapToA5Display(Game game)
{
    auto drata = TargetBitmap(al_get_backbuffer(theA5display));
    version (tharsisprofiling)
        auto zo2 = Zone(profiler, "game draws map to screen");
    game.map.drawCamera();
}

// Without a seam, two neighboring maps would look like one wide map.
void drawSplitScreenSeams(Game game)
{
    if (! game.isSplitScreen) {
        return;
    }
    immutable float th = gui.context.thicks;
    foreach (seat; game._seats[1 .. $]) {
        al_draw_filled_rectangle(seat.viewport.x - th, 0,
            seat.viewport.x + th, gui.context.mapYls, color.gui.d);
    }
}

void drawReplaySign(Game game)
{
    if (! game.nurse.hasFuturePlies || ! game.view.showReplaySign) {
        return;
    }
    const(Cutbit) rep = InternalImage.gameReplay.toCutbit;
    rep.drawToCurrentAlbitNotTorbit(Point(0,
        (rep.yl/5 * (1 + sin(timerTicks * 0.08f))).to!int));
}

void drawTooltips(Game game)
{
    game._panelExplainer.move(game._tweaker.shown
        ? game._tweaker.xlg : 0, game._panelExplainer.geom.y);
    game._mapClickExplainer.move(game._panelExplainer.geom.x, 0);
    game._panelExplainer.suggestTooltip(game.pan.hoveredSkillOnlyForTooltip);
    if (game.pan.isSuggestingTooltip) {
        game._panelExplainer.suggestTooltip(game.pan.suggestedTooltip);
    }
}

void ensureMusic(const(Game) game)
{
    if (isMusicPlaying || game.cs.age < Tribe.firstSpawnWithoutHandicap)
        return;
    // The level may name its music ($MUSIC, doc/formats/level.txt). If no
    // file of that name exists, or if it doesn't play, play a random music.
    if (isMusicNameInsideMusicDir(game.level.music))
        playMusic(theMusicFor(new VfsFilename(
            dirDataMusic.rootless ~ game.level.music)));
    if (! isMusicPlaying)
        playMusic(someRandomMusic);
}

// Level files come from anywhere, e.g., over the network. Accept only
// relative names that stay in the music dir.
bool isMusicNameInsideMusicDir(in string name) pure @safe
{
    return name.length > 0 && ! name.canFind("..") && ! name.canFind('\\')
        && ! name.canFind(':') && name[0] != '/';
}

unittest {
    assert (isMusicNameInsideMusicDir("orig-lemmings/cancan"));
    assert (! isMusicNameInsideMusicDir(""));
    assert (! isMusicNameInsideMusicDir("../levels/a"));
    assert (! isMusicNameInsideMusicDir("/etc/a"));
    assert (! isMusicNameInsideMusicDir("C:/a"));
}
