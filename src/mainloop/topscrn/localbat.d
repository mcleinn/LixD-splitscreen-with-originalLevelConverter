module mainloop.topscrn.localbat;

/*
 * The local battle: Several mice on one computer, split screen.
 *
 * Main menu -> BrowserLocalBattleScreen -> LocalBattleClaimScreen
 *     -> LocalBattleGameScreen -> LocalBattleOutcomeScreen
 *     -> (play again) LocalBattleGameScreen, or back to the browser.
 *
 * The claim screen switches the mouse into multi-mouse mode. The browser
 * switches it off again: All ways out of the local battle lead through the
 * browser, and the browser itself needs only the usual single mouse.
 */

import optional;

import file.filename;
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
import menu.localbat.outcome;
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
            return new LocalBattleGameScreen(_args);
        }
        return new BrowserLocalBattleScreen();
    }

    inout(LocalBattleClaim) claim() inout { return _claim; }
}

final class LocalBattleGameScreen : GameScreen {
private:
    ArgsToCreateGame _args;

public:
    this(ArgsToCreateGame args)
    {
        _args = args;
        super(new Game(args));
        logf("Local battle: game starts with %d mouse players",
            hardware.mouse.numMousePlayers);
    }

protected:
    override TopLevelScreen onNextTopLevelScreen()
    {
        return new LocalBattleOutcomeScreen(_args, game.replay.iClone,
            game.scoresOfAllTribes);
    }
}

class LocalBattleOutcomeScreen : GuiElderTopLevelScreen {
private:
    LocalBattleOutcome _outcome;
    ArgsToCreateGame _args;

public:
    this(ArgsToCreateGame args, immutable(Replay) justPlayed,
        in Score[] scores
    ) {
        _args = args;
        string replayFile = "";
        // As the network lobby saves after each game, if the user wants it.
        if (opt.replayAutoMulti.value) {
            justPlayed.saveAsAutoReplay(args.level);
            replayFile = justPlayed.autoSaveFilename.rootless;
        }
        _outcome = new LocalBattleOutcome(args.level, justPlayed, scores,
            replayFile);
        super(_outcome);
        foreach (res; _outcome.results) {
            logf("Local battle: result rank %d, %s (%s), %s lix saved",
                res.rank, res.name, res.style, res.saved.asText);
        }
        logf("Local battle: %s, replay %s", _outcome.headline,
            replayFile == "" ? "not saved" : replayFile);
    }

    bool done() const pure nothrow @safe @nogc
    {
        return _outcome.exitWith != LocalBattleOutcome.ExitWith.notYet;
    }

    TopLevelScreen nextTopLevelScreen()
    {
        if (_outcome.exitWith == LocalBattleOutcome.ExitWith.playAgain) {
            // Same players, same devices: Multi-mouse mode is still on.
            return new LocalBattleGameScreen(ArgsToCreateGame(
                _args.level, _args.levelFilename, no!(immutable Replay)));
        }
        return new BrowserLocalBattleScreen();
    }

    inout(LocalBattleOutcome) outcome() inout { return _outcome; }
}
