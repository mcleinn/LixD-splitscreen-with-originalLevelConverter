module menu.localbat.match;

/*
 * A match in the local battle: Games in a row, each started with "Next level"
 * from the outcome screen of the previous game. "Play again" and choosing a
 * level in the browser start a new match.
 *
 * Like the two-player mode of the original Lemmings, we count games won
 * (a draw counts for everybody on rank 1), and in levels with
 * #CARRY_OVER_MAX, every player starts with the level's #INITIAL plus
 * the lix that this player saved in the previous game, at most
 * #CARRY_OVER_MAX. Only the previous game counts; nothing accumulates.
 */

import std.algorithm;
import std.array;

import basics.globals : filenameExtLevel;
import file.filename;
import file.ls;
import level.level;
import menu.localbat.outcome;
import net.style;

struct LocalMatch {
    int gamesPlayed;
    int[Style] gamesWon;
    int[Style] savedInLastGame; // raw count of lix, without score handicap
    bool over; // #CARRY_OVER_MAX: Nobody saved anything, as in the original

    // Call once per finished game, with that game's level.
    void addGame(in LocalResult[] results, in Level level)
    {
        savedInLastGame = null;
        foreach (res; results) {
            savedInLastGame[res.style] = res.saved.raw;
            gamesWon.require(res.style, 0);
        }
        if (level.carryOverMax > 0 && results.all!(r => r.saved.raw == 0)) {
            over = true;
            return;
        }
        ++gamesPlayed;
        foreach (res; results) {
            if (res.rank == 1) {
                ++gamesWon[res.style];
            }
        }
    }

    // Initial lix of (style) in (next) when we continue the match there.
    int startLixIn(in Level next, in Style style) const
    {
        return carriedStartLix(next.initial,
            savedInLastGame.get(style, 0), next.carryOverMax);
    }

    // For ArgsToCreateGame.startLix. Empty if (next) doesn't carry over.
    int[Style] startLixIn(in Level next) const
    {
        int[Style] ret;
        if (next.carryOverMax <= 0) {
            return ret;
        }
        foreach (style; savedInLastGame.byKey) {
            ret[style] = startLixIn(next, style);
        }
        return ret;
    }
}

/*
 * The carry-over rule: initial + saved, at most carryOverMax, never less
 * than initial. Without carry-over (carryOverMax <= 0): initial.
 */
int carriedStartLix(in int initial, in int saved, in int carryOverMax)
    pure nothrow @safe @nogc
{
    if (carryOverMax <= 0) {
        return initial;
    }
    return max(initial, min(initial + max(0, saved), carryOverMax));
}

unittest {
    assert (carriedStartLix(40, 12, 80) == 52);
    assert (carriedStartLix(40, 0, 80) == 40);
    assert (carriedStartLix(40, 55, 80) == 80); // the cap
    assert (carriedStartLix(40, 40, 80) == 80);
    assert (carriedStartLix(40, 12, 0) == 40); // level without the key
    assert (carriedStartLix(90, 12, 80) == 90); // cap below initial
}

unittest {
    import physics.fracint;
    auto carry = new Level();
    carry.intendedNumberOfPlayers = 2;
    carry.md.initial = 40;
    carry.carryOverMax = 80;
    auto plain = new Level();
    plain.intendedNumberOfPlayers = 2;
    plain.md.initial = 40;

    LocalMatch m;
    m.addGame([LocalResult(Style.blue, "B", FracInt(12), 1),
        LocalResult(Style.red, "A", FracInt(3), 2)], carry);
    assert (m.gamesPlayed == 1 && ! m.over);
    assert (m.gamesWon[Style.blue] == 1 && m.gamesWon[Style.red] == 0);
    assert (m.startLixIn(carry) == [Style.blue: 52, Style.red: 43]);
    assert (m.startLixIn(plain).length == 0);

    // A draw counts for both. Only the last game carries over.
    m.addGame([LocalResult(Style.red, "A", FracInt(5), 1),
        LocalResult(Style.blue, "B", FracInt(5), 1)], carry);
    assert (m.gamesWon == [Style.blue: 2, Style.red: 1]);
    assert (m.startLixIn(carry) == [Style.blue: 45, Style.red: 45]);

    // Nobody saved anything: The match is over, no game is counted.
    m.addGame([LocalResult(Style.red, "A", FracInt(0), 1),
        LocalResult(Style.blue, "B", FracInt(0), 1)], carry);
    assert (m.over && m.gamesPlayed == 2);
}

/*
 * The level after (current) in the order of the level browser: The next
 * level file in the same directory (the directory's _order.X.txt first,
 * then alphabetically), after the last the first again, as the original's
 * two-player levels. Only levels for the same number of players count.
 * Returns null if there is none, not even (current) itself.
 */
Filename nextLocalBattleLevel(Filename current, out Level nextLevel)
{
    nextLevel = null;
    if (current is null) {
        return null;
    }
    auto ls = new OrderFileLs;
    try {
        ls.currentDir = new VfsFilename(current.dirRootless);
    }
    catch (Exception) {
        return null;
    }
    const(Filename)[] files = ls.files.filter!(fn => fn.extension == filenameExtLevel)
        .array;
    immutable ptrdiff_t here = files.countUntil!(fn => fn == current);
    if (files.empty || here < 0) {
        return null;
    }
    const Level cur = new Level(current);
    foreach (k; 1 .. files.length + 1) {
        Filename fn = files[(here + k) % files.length];
        auto lev = new Level(fn);
        if (lev.playable
            && lev.intendedNumberOfPlayers == cur.intendedNumberOfPlayers
        ) {
            nextLevel = lev;
            return fn;
        }
    }
    return null;
}
