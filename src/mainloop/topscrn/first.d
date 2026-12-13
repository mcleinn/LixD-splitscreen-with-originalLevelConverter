module mainloop.topscrn.first;

/*
 * The first screen that is produced for the main loop.
 *
 * All subsequent screens will be created from the previous screen.
 */

import optional;

import basics.cmdargs;
static import file.option.allopts;
import file.replay;
import game.argscrea;
import mainloop.topscrn.other;
import mainloop.topscrn.game;
import mainloop.topscrn.localbat;
import mainloop.topscrn.base;
import menu.repmatch;

TopLevelScreen createFirstScreen()
{
    return (file.option.userName.length > 0)
        ? new MainMenuScreen()
        : new AskNameScreen();
}

TopLevelScreen createGameFromCmdargs(in Cmdargs cmdargs)
{
    assert (cmdargs.fileArgs.length > 0,
        "Call createFirstScreen instead");
    auto matcher = new ReplayToLevelMatcher(cmdargs.fileArgs[$-1]);
    if (cmdargs.preferPointedTo) {
        matcher.forcePointedTo();
    }
    else if (cmdargs.fileArgs.length == 2) {
        matcher.forceLevel(cmdargs.fileArgs[0]);
    }

    if (! matcher.mayCreateGame) {
        throw new Exception("Level or replay isn't playable.");
    }
    auto args = cmdargs.multiMouse && cmdargs.fileArgs.length == 1
        && matcher.replay.empty
        /*
         * The argument is a level, or a replay without plies. Start the
         * game with a fresh replay as from the level browser: That has
         * all players of a multiplayer level and allows a local battle.
         */
        ? ArgsToCreateGame(matcher.argsToCreateGame.level,
            matcher.argsToCreateGame.levelFilename, no!(immutable Replay))
        : matcher.argsToCreateGame;
    if (cmdargs.multiMouse && args.loadedReplay.empty
        && args.level.intendedNumberOfPlayers >= 2
    ) {
        // A local battle: Afterwards, show its outcome, then its browser.
        return new LocalBattleGameScreen(args);
    }
    return new SingleplayerGameScreen(args, args.loadedReplay.empty
        ? AfterGameGoTo.singleBrowser : AfterGameGoTo.replayBrowser);
}
