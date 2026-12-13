module game.core.view;

/* The idea of View is to collect all possible behavioral differences of
 * the Game class in one place. Game behaves differently based on how many
 * players are there, whether we play, replay, or observe live, etc.
 */

import net.client.client;
import net.profile;

enum View {
    solveAlone, // one player solves/replays a puzzle
    solveTogether, // many players solve/replay via network a puzzle
    observeSolving, // observe via network other(s) solve/replay a puzzle

    battle, // many players compete against each other
    observeBattle, // observe via network others battling each other
    solotestBattle, // one player watches the replay of a a multiplayer battle
                    // or one player playtests all sides of a multiplayer map
    localBattle, // split screen, several mice on one computer, no network;
                 // each local player controls one team, rules as in battle
}

// netClient may be null.
// splitScreen: Several local mouse players want to battle each other.
View createView(
    in int numPlayers,
    in NetClient netClient,
    in bool splitScreen = false) pure nothrow @safe @nogc
{
    if (netClient && netClient.connected) {
        return netClient.ourProfile.feeling == Profile.Feeling.observing
            ? View.observeBattle : View.battle;
    }
    else if (numPlayers >= 2) {
        return splitScreen ? View.localBattle : View.solotestBattle;
    }
    else {
        return View.solveAlone;
    }
}

unittest {
    assert (createView(3, null) != createView(1, null));
    assert (createView(1, null, true) == View.solveAlone);
    assert (createView(2, null, true) == View.localBattle);
}

pure nothrow @safe @nogc:

bool canInterruptReplays(in View v)
{
    return v == View.solveAlone || v == View.solveTogether
        || v == View.solotestBattle;
}

bool canAssignSkills(in View v)
{
    return v.canInterruptReplays || v == View.battle
        || v == View.localBattle;
}

bool canSeeEverybodysSkillsets(in View v)
{
    return v == View.observeSolving
        || v == View.observeBattle
        || v == View.solotestBattle;
}

bool startZoomedOutToSeeEntireMap(in View v)
{
    return v == View.observeBattle || v == View.observeSolving;
}

bool showReplaySign(in View v)
{
    return v.canInterruptReplays;
}

bool showScoreGraph(in View v)
{
    return v == View.battle || v == View.observeBattle
        || v == View.solotestBattle || v == View.localBattle;
}

bool showTapeRecorderButtons(in View v)
{
    return v == View.solveAlone || v == View.solveTogether
        || v == View.solotestBattle;
}

bool showSkillsInPanelAfterNuking(in View v)
{
    return v == View.solveAlone || v == View.solveTogether
        || v == View.observeSolving;
}

bool askBeforeExitingGame(in View v)
{
    return v == View.battle || v == View.observeBattle
        || v == View.observeSolving || v == View.solveTogether
        || v == View.localBattle;
}

// localBattle hides the console, there's no lobby to print to afterwards.
bool printResultToConsole(in View v)
{
    return v == View.battle || v == View.observeBattle
        || v == View.solveTogether;
}

// Several local players, each with an own map view and panel side by side.
bool isSplitScreen(in View v)
{
    return v == View.localBattle;
}
