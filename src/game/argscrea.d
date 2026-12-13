module game.argscrea;

import optional;

import file.filename;
import file.replay;
import file.trophy;
import level.level;
import net.handicap;
import net.style;

/*
 * Args to create a local singleplayer game.
 * Networking games are created differently.
 */
/*
 * The handicap that turns (initial) lix into (wanted) lix, or Fraction.init
 * (no handicap) if they're equal or if Fraction can't express it exactly.
 */
Fraction initialLixHandicap(in int initial, in int wanted) pure nothrow @safe @nogc
{
    if (initial == wanted || initial <= 0 || wanted <= 0
        || initial > byte.max || wanted > byte.max
    ) {
        return Fraction.init;
    }
    immutable ret = Fraction(cast(byte) wanted, cast(byte) initial);
    return ret.scale(initial) == wanted ? ret : Fraction.init;
}

unittest {
    assert (initialLixHandicap(40, 40) == Fraction.init);
    foreach (int wanted; 1 .. 81) {
        immutable f = initialLixHandicap(40, wanted);
        assert (f.scale(40) == wanted);
    }
    assert (initialLixHandicap(20, 33).scale(20) == 33);
    assert (initialLixHandicap(40, 200) == Fraction.init); // can't express
}

struct ArgsToCreateGame {
    const(Level) level;
    Filename levelFilename;
    Optional!(immutable Replay) loadedReplay;

    /*
     * Local battle only: Initial lix per player that differ from the level's
     * #INITIAL, see menu.localbat.match. Empty: everybody gets #INITIAL.
     * The game records them in the replay as each player's LixInHatch
     * handicap, thus the replay doesn't depend on this field.
     */
    int[Style] startLix;

    TrophyKey trophyKey() const pure nothrow
    {
        return TrophyKey(
            levelFilename.fileNoExtNoPre,
            level.md.nameEnglish,
            level.author);
    }
}

