module mainloop.topscrn.localbat;

/*
 * The local battle: Several mice on one computer, split screen.
 *
 * Main menu -> BrowserLocalBattleScreen -> LocalBattleClaimScreen
 *     -> LocalBattleGameScreen -> LocalBattleOutcomeScreen
 *     -> (play again) LocalBattleGameScreen, or back to the browser,
 *     or (next level) LocalBattleGameScreen with the next level of the
 *     browser's directory; that continues the match, see menu.localbat.match.
 *
 * The claim screen switches the mouse into multi-mouse mode. The browser
 * switches it off again: All ways out of the local battle lead through the
 * browser, and the browser itself needs only the usual single mouse.
 */

import optional;

import file.filename;
import file.language;
import file.log;
import opt = file.option.allopts;
import file.replay;
import game.argscrea;
import game.core.game;
import level.level;
import mainloop.topscrn.base;
import mainloop.topscrn.game;
import mainloop.topscrn.other;
import menu.localbat.browser;
import menu.localbat.claim;
import menu.localbat.match;
import menu.localbat.outcome;
import net.style;
import physics.score;

static import hardware.mouse;

class BrowserLocalBattleScreen : GuiElderTopLevelScreen {
private:
    BrowserLocalBattle _browser;

public:
    this()
    {
        hardware.mouse.stopMultiMouse();
        _browser = new BrowserLocalBattle();
        super(_browser);
    }

    bool done() const pure nothrow @safe @nogc
    {
        return _browser.gotoGame || _browser.gotoMainMenu;
    }

    TopLevelScreen nextTopLevelScreen()
    {
        if (_browser.gotoGame) {
            return new LocalBattleClaimScreen(ArgsToCreateGame(
                _browser.levelRecent, _browser.fileRecent,
                no!(immutable Replay)));
        }
        return new MainMenuScreen();
    }

    inout(BrowserLocalBattle) browser() inout { return _browser; }

protected:
    override void onDispose()
    {
        if (_browser) {
            _browser.dispose();
        }
    }
}

class LocalBattleClaimScreen : GuiElderTopLevelScreen {
private:
    LocalBattleClaim _claim;
    ArgsToCreateGame _args;

public:
    this(ArgsToCreateGame args)
    {
        _args = args;
        _claim = new LocalBattleClaim(args.level);
        super(_claim);
    }

    bool done() const pure nothrow @safe @nogc
    {
        return _claim.exitWith != LocalBattleClaim.ExitWith.notYet;
    }

    TopLevelScreen nextTopLevelScreen()
    {
        if (_claim.exitWith == LocalBattleClaim.ExitWith.startGame) {
            return new LocalBattleGameScreen(_args, LocalMatch.init);
        }
        return new BrowserLocalBattleScreen();
    }

    inout(LocalBattleClaim) claim() inout { return _claim; }
}

final class LocalBattleGameScreen : GameScreen {
private:
    ArgsToCreateGame _args;
    LocalMatch _match; // the games before this one

public:
    this(ArgsToCreateGame args, LocalMatch match = LocalMatch.init)
    {
        _args = args;
        _match = match;
        super(new Game(args));
        logf("Local battle: game starts with %d mouse players",
            hardware.mouse.numMousePlayers);
        foreach (style, n; args.startLix) {
            logf("Local battle: %s starts with %d lix (level: %d)",
                style, n, args.level.initial);
        }
    }

protected:
    override TopLevelScreen onNextTopLevelScreen()
    {
        return new LocalBattleOutcomeScreen(_args, game.replay.iClone,
            game.scoresOfAllTribes, _match);
    }
}

class LocalBattleOutcomeScreen : GuiElderTopLevelScreen {
private:
    LocalBattleOutcome _outcome;
    ArgsToCreateGame _args;
    LocalMatch _match; // including the game that just ended
    MutFilename _nextFn; // null if there is no next level
    Level _nextLevel;

public:
    this(ArgsToCreateGame args, immutable(Replay) justPlayed,
        in Score[] scores, LocalMatch match = LocalMatch.init
    ) {
        _args = args;
        string replayFile = "";
        // As the network lobby saves after each game, if the user wants it.
        if (opt.replayAutoMulti.value) {
            justPlayed.saveAsAutoReplay(args.level);
            replayFile = justPlayed.autoSaveFilename.rootless;
        }
        _outcome = new LocalBattleOutcome(args.level, justPlayed, scores);
        super(_outcome);
        foreach (res; _outcome.results) {
            logf("Local battle: result rank %d, %s (%s), %s lix saved",
                res.rank, res.name, res.style, res.saved.asText);
        }
        logf("Local battle: %s, replay %s", _outcome.headline,
            replayFile == "" ? "not saved" : replayFile);
        _match = match;
        _match.addGame(_outcome.results, args.level);
        if (! _match.over) {
            _nextFn = nextLocalBattleLevel(args.levelFilename, _nextLevel);
        }
        showMatch(justPlayed);
    }

    bool done() const pure nothrow @safe @nogc
    {
        return _outcome.exitWith != LocalBattleOutcome.ExitWith.notYet;
    }

    TopLevelScreen nextTopLevelScreen()
    {
        if (_outcome.exitWith == LocalBattleOutcome.ExitWith.playAgain) {
            // Same players, same devices: Multi-mouse mode is still on.
            // Playing the same level again starts a new match.
            return new LocalBattleGameScreen(ArgsToCreateGame(
                _args.level, _args.levelFilename, no!(immutable Replay)));
        }
        if (_outcome.exitWith == LocalBattleOutcome.ExitWith.nextLevel) {
            opt.localBattleLastLevel = _nextFn;
            return new LocalBattleGameScreen(ArgsToCreateGame(
                _nextLevel, _nextFn, no!(immutable Replay),
                _match.startLixIn(_nextLevel)), _match);
        }
        return new BrowserLocalBattleScreen();
    }

    inout(LocalBattleOutcome) outcome() inout { return _outcome; }
    const(LocalMatch) match() const { return _match; }
    const(Level) nextLevel() const { return _nextLevel; }

private:
    void showMatch(in Replay justPlayed)
    {
        string[] texts;
        Style[] colors;
        void line(in string text, in Style st)
        {
            texts ~= text;
            colors ~= st;
            logf("Local battle: %s", text);
        }
        import std.algorithm : filter, map, sort;
        import std.array : array, join;
        import std.format : format;
        // Player 1 first, as on the claim screen
        const(Style)[] styles = justPlayed.players.keys.sort
            .map!(plnr => justPlayed.players[plnr].style)
            .filter!(st => (st in _match.gamesWon) !is null).array;
        line(Lang.localBattleGamesWon.translf(styles.map!(st => format!"%s %d"(
            justPlayed.styleToNames(st), _match.gamesWon[st])).join(", ")),
            Style.garden);
        if (_match.over) {
            line(Lang.localBattleMatchOver.transl, Style.garden);
        }
        if (_nextLevel !is null) {
            line(Lang.localBattleNextLevelName.translf(_nextLevel.name),
                Style.garden);
            foreach (st; styles) {
                if (_nextLevel.carryOverMax <= 0) {
                    break;
                }
                line(Lang.localBattleStartsWith.translf(
                    justPlayed.styleToNames(st), _nextLevel.initial,
                    _match.savedInLastGame.get(st, 0),
                    _match.startLixIn(_nextLevel, st)), st);
            }
        }
        _outcome.showMatch(texts, colors, _nextLevel !is null);
    }
}
