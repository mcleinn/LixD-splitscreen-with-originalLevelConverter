module menu.localbat.outcome;

/*
 * After a local battle: The ranking of all teams, the winner or a draw.
 * Ranks by lix saved, as the network game's console line after a game.
 * Offers to play the same level again or to choose another level.
 */

import std.algorithm;
import std.array;
import std.format;
import std.range;

import file.language;
import file.replay;
import opt = file.option.allopts;
import graphic.color;
import graphic.internal;
import gui;
import gui.score.board;
import level.level;
import net.style;
import physics.fracint;
import physics.score;

struct LocalResult {
    Style style;
    string name;
    FracInt saved;
    int rank; // 1 for the best. Equal saved lix share their rank.
}

// Best first. Ties in saved lix share a rank, then sort by team.
LocalResult[] rankLocalBattle(
    in Score[] scores,
    scope string delegate(Style) nameOf
) {
    Score[] sorted = scores.dup;
    sorted.sort!((a, b) => a.lixSaved > b.lixSaved
        || a.lixSaved == b.lixSaved && a.style < b.style);
    LocalResult[] ret;
    foreach (i, sc; sorted) {
        immutable int rank = i > 0 && sc.lixSaved == sorted[i - 1].lixSaved
            ? ret[$-1].rank : cast(int) i + 1;
        ret ~= LocalResult(sc.style, nameOf(sc.style), sc.lixSaved, rank);
    }
    return ret;
}

// Exactly one team on rank 1.
bool hasWinner(in LocalResult[] results) pure nothrow @safe @nogc
{
    return results.length >= 1
        && (results.length == 1 || results[1].rank != 1);
}

unittest {
    string nameOf(Style st) { return st == Style.red ? "A" : "B"; }
    auto win = rankLocalBattle([Score(Style.red, FracInt(3), 0),
        Score(Style.blue, FracInt(7), 0)], &nameOf);
    assert (win.map!(r => r.style).equal([Style.blue, Style.red]));
    assert (win.map!(r => r.rank).equal([1, 2]));
    assert (win[0].name == "B");
    assert (win.hasWinner);

    auto draw = rankLocalBattle([Score(Style.blue, FracInt(0), 5),
        Score(Style.red, FracInt(0), 0)], &nameOf);
    assert (draw.map!(r => r.style).equal([Style.red, Style.blue]));
    assert (draw.map!(r => r.rank).equal([1, 1]));
    assert (! draw.hasWinner);

    auto three = rankLocalBattle([Score(Style.red, FracInt(2), 0),
        Score(Style.blue, FracInt(5), 0), Score(Style.yellow, FracInt(2), 0)],
        &nameOf);
    assert (three.map!(r => r.style).equal(
        [Style.blue, Style.red, Style.yellow]));
    assert (three.map!(r => r.rank).equal([1, 2, 2]));
    assert (three.hasWinner);
}

class LocalBattleOutcome : Window {
private:
    LocalResult[] _results;
    float _matchLinesY;
    Label _headline;
    Label[] _rankingLines;
    ScoreBoard _board;
    TextButton _playAgain;
    TextButton _gotoBrowser;
    TextButton _nextLevel; // hidden if there is no next level
    Label[] _matchLines;

public:
    enum ExitWith {
        notYet,
        playAgain,
        gotoBrowser,
        nextLevel,
    }

    // Like the network game, we don't show where we saved the replay.
    // The local battle screen logs the path.
    this(in Level level, in Replay justPlayed, in Score[] scores)
    {
        super(new Geom(0, 0, gui.screenXlg, gui.screenYlg), level.name);
        _results = rankLocalBattle(scores,
            (Style st) => justPlayed.styleToNames(st));

        _headline = new Label(new Geom(0, 40, xlg - 40, 30, From.TOP),
            _results.hasWinner
            ? Lang.localBattleWins.translf(_results[0].name)
            : Lang.localBattleDraw.transl);
        _headline.font = djvuL;
        _headline.color = _results.hasWinner
            ? getAlcol3DforStyle(_results[0].style).textColor : color.white;
        addChild(_headline);

        enum float lineYlg = 25;
        foreach (i, res; _results) {
            auto line = new Label(new Geom(0, 90 + i * lineYlg, 400, 20,
                From.TOP), format!"%d.   %s:   %s %s"(res.rank, res.name,
                res.saved.asText, Lang.outcomeTrophyLixSaved.transl));
            line.color = getAlcol3DforStyle(res.style).textColor;
            _rankingLines ~= line;
            addChild(line);
        }

        _board = new ScoreBoardOn3DBackground(new Geom(0,
            110 + _results.length * lineYlg, min(500f, xlg - 40), 100,
            From.TOP));
        foreach (prof; justPlayed.players) {
            _board.add(prof.style, prof.name);
        }
        foreach (sc; scores) {
            _board.update(sc);
        }
        if (_results.length) {
            _board.ourStyle = _results[0].style;
        }
        addChild(_board);


        _playAgain = new TextButton(new Geom(-160, 40, 300, 30,
            From.BOTTOM), Lang.localBattlePlayAgain.transl);
        _playAgain.hotkey = opt.keyMenuOkay.value;
        _gotoBrowser = new TextButton(new Geom(160, 40, 300, 30,
            From.BOTTOM), Lang.localBattleExitToBrowser.transl);
        _gotoBrowser.hotkey = opt.keyMenuExit.value;
        _nextLevel = new TextButton(new Geom(0, 80, 300, 30, From.BOTTOM),
            Lang.localBattleNextLevel.transl);
        _nextLevel.hotkey = opt.keyOutcomeNextLevel.value;
        _nextLevel.hide();
        addChildren(_playAgain, _gotoBrowser, _nextLevel);
        _matchLinesY = 120 + _results.length * lineYlg + 100;
    }

    /*
     * The local battle's match, see menu.localbat.match. Call once.
     * (next) is null if there is no next level to offer.
     * (lines) are the texts to show, each in the style's color, or
     * Style.garden for neutral lines.
     */
    void showMatch(in string[] texts, in Style[] colors, in bool offerNext)
    in { assert (texts.length == colors.length); }
    do {
        foreach (i, text; texts) {
            auto line = new Label(new Geom(0, _matchLinesY + i * 20,
                xlg - 40, 20, From.TOP), text);
            line.color = colors[i] == Style.garden ? color.white
                : getAlcol3DforStyle(colors[i]).textColor;
            _matchLines ~= line;
            addChild(line);
        }
        _nextLevel.shown = offerNext;
    }

    ExitWith exitWith() const pure nothrow @safe @nogc
    {
        return _playAgain.execute ? ExitWith.playAgain
            : _gotoBrowser.execute ? ExitWith.gotoBrowser
            : _nextLevel.shown && _nextLevel.execute ? ExitWith.nextLevel
            : ExitWith.notYet;
    }

    // For the self-test
    const(LocalResult)[] results() const { return _results; }
    string headline() const { return _headline.text; }
    const(TextButton) playAgainButton() const { return _playAgain; }
    const(TextButton) gotoBrowserButton() const { return _gotoBrowser; }
    const(TextButton) nextLevelButton() const { return _nextLevel; }
    string[] matchLines() const { return _matchLines.map!(l => l.text).array; }
}
