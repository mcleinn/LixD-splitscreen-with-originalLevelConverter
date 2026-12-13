module physics.tribe;

/* A Tribe is a colored team. It can have multiple players, when a multiplayer
 * team game is played. Each tribe has a color, number of lixes, etc.
 * In singleplayer, there is one tribe with one master.
 *
 * Tribe (as physics in general) doesn't know about players.
 * If player info is needed, the game must fetch it from the replay.
 */

import std.algorithm;

import core.stdc.string : memcpy; // To clone LixxieImpl structs.
// We want to treat LixxieImpl like a POD, but it holds pointers.

import enumap;
import optional;

import basics.globals;
import basics.help;
import basics.rect;
import net.handicap;
import net.ply;
import physics.fracint;
import physics.handimrg;
import physics.lixxie.fields;
import physics.lixxie.lixxie;
import physics.score;

final class Tribe {
private:
    int _lixSpawned; // 0 at start
    int _lixOut;
    int _lixLeaving; // these have been scored, but keep game running
    int _lixSaved; // query with score()

    Optional!Phyu _previousSpawn = none;
    Optional!Phyu _firstScoring = none;
    Optional!Phyu _recentScoring = none;
    Optional!Phyu _outOfLixSince = none;
    Optional!Phyu _nukePressedAt = none;
    Optional!Phyu _nukeVotedAt = none; // only with #NUKE_NEEDS_ALL

public:
    immutable RuleSet rules;

    LixxieImpl[] lixvecImpl;
    Enumap!(Ac, int) skillsUsed;
    int nextHatch; // Initialized by the state initalizer with the permu.
                   // We don't need the permu afterwards for spawns.

public:
    struct RuleSet {
        enum MustNukeWhen : ubyte {
            normalOvertime,
            raceToFirstSave,
        }

        Style style;
        int initialLixInHatchWithoutHandicap;
        int lixRequired; // Singleplayer save requirement. 0 in multiplayer.
        int spawnInterval; // Number of physics updates between two spawns.
        Enumap!(Ac, int) initialSkillsWithoutHandicap; // may be skillInfinity
        MustNukeWhen mustNukeWhen;
        MergedHandicap handicap;
    }

    enum Phyu firstSpawnWithoutHandicap = Phyu(60);

    this(in RuleSet r) { rules = r; }

    this(in Tribe rhs)
    {
        assert (rhs, "don't copy-construct from a null Tribe");
        _lixSpawned = rhs._lixSpawned;
        _lixOut = rhs._lixOut;
        _lixLeaving = rhs._lixLeaving;
        _lixSaved = rhs._lixSaved;
        _previousSpawn = rhs._previousSpawn;
        _firstScoring = rhs._firstScoring;
        _outOfLixSince = rhs._outOfLixSince;
        _nukePressedAt = rhs._nukePressedAt;
        _nukeVotedAt = rhs._nukeVotedAt;
        rules = rhs.rules;
        skillsUsed = rhs.skillsUsed;
        nextHatch = rhs.nextHatch;

        lixvecImpl.length = rhs.lixvecImpl.length;
        if (lixvecImpl.length > 0) {
            memcpy(&lixvecImpl[0], &rhs.lixvecImpl[0],
                lixvecImpl.length * LixxieImpl.sizeof);
        }
    }

    Tribe clone() const { return new Tribe(this); }

    auto lixvec() @nogc // mutable. For const, see 5 lines below
    {
        Lixxie f(ref LixxieImpl value) { return &value; }
        return lixvecImpl.map!f;
    }

    auto lixvec() const @nogc
    {
        ConstLix f(ref const(LixxieImpl) value) { return &value; }
        return lixvecImpl[].map!f;
    }

    const pure nothrow @safe @nogc {
        Style style() { return rules.style; }

        int lixlen() { return lixvecImpl.len; }

        bool outOfLix() { return _lixOut == 0 && lixInHatch == 0; }
        bool doneAnimating() { return outOfLix() && ! _lixLeaving; }

        int lixOut() { return _lixOut; }
        int lixInHatch() {
            return rules.handicap.initialLix.scale(
                rules.initialLixInHatchWithoutHandicap) - _lixSpawned;
        }

        Phyu firstSpawnIncludingHandicap()
        {
            return Phyu(firstSpawnWithoutHandicap
                + rules.handicap.delayInPhyus);
        }

        Optional!Phyu previousSpawn() { return _previousSpawn; }

        Optional!Phyu phyuOfNextSpawn()
        {
            if (lixInHatch == 0) {
                return no!Phyu;
            }
            return some(_previousSpawn.match!(
                () => firstSpawnIncludingHandicap,
                (prev) => Phyu(prev + rules.spawnInterval),
            ));
        }

        bool canStillUse(in Ac ac)
        {
            immutable int left = usesLeft(ac);
            return left > 0 || left == skillInfinity;
        }

        int usesLeft(in Ac ac)
        {
            if (rules.initialSkillsWithoutHandicap[ac] == skillInfinity) {
                return skillInfinity;
            }
            immutable int atStart = rules.handicap.initialSkills.scale(
                rules.initialSkillsWithoutHandicap[ac])
                + rules.handicap.extraSkills;
            return atStart - skillsUsed[ac];
        }

        Score score()
        {
            Score ret;
            ret.style = style;
            ret.lixSaved = FracInt(_lixSaved, rules.handicap.score);
            ret.lixYetUnsavedRaw = _lixOut + lixInHatch;
            ret.prefersGameToEnd = prefersGameToEnd;
            return ret;
        }

        bool hasScored()
        {
            immutable ret = _lixSaved > 0;
            assert (ret != _firstScoring.empty);
            return ret;
        }

        bool hasSolvedThePuzzle()
        {
            assert (rules.handicap.score == Fraction(1, 1),
                "Handicap in singleplayer isn't well-defined.");
            return _lixSaved >= rules.lixRequired;
        }
    }

    ///////////////////////////////////////////////////////////////////////////
    // Mutation
    ///////////////////////////////////////////////////////////////////////////

    void recordSpawnedFromHatch()
    in { assert (this.lixInHatch > 0); }
    out { assert (this.lixInHatch >= 0 && this._lixOut >= 0); }
    do {
        ++_lixSpawned;
        ++_lixOut;
    }

    void recordOutToLeaver(in Phyu now)
    in {
        assert (this._lixOut > 0);
        assert (this._outOfLixSince.empty);
    }
    out {
        assert (this._lixOut >= 0 && this._lixLeaving >= 0);
    }
    do {
        --_lixOut;
        ++_lixLeaving;
        if (outOfLix)
            _outOfLixSince = now;
    }

    void recordLeaverDone()
    in { assert (this._lixLeaving > 0); }
    out { assert (this._lixOut >= 0 && this._lixLeaving >= 0); }
    do { --_lixLeaving; }

    void stopSpawningAnyMoreLixBecauseWeAreNuking()
    {
        _lixSpawned = rules.handicap.initialLix.scale(
            rules.initialLixInHatchWithoutHandicap);
    }

    void addSaved(in Style fromWho, in Phyu now)
    {
        _recentScoring = now;
        if (_lixSaved == 0)
            _firstScoring = now;
        ++_lixSaved;
    }

    void returnSkills(in Ac ac, in int amount)
    {
        skillsUsed[ac] -= amount;
    }

    void spawnLixxie(OutsideWorld* ow)
    in {
        import std.string;
        assert (ow.state.hatches[this.nextHatch].hasOwner(this.style),
            format("Style %s spawns from wrong hatch #%d.",
                this.style, this.nextHatch));
    }
    do {
        const hatch = ow.state.hatches[nextHatch];
        LixxieImpl newLix = LixxieImpl(ow, Point(
            hatch.loc.x + hatch.tile.trigger.x - 2 * hatch.spawnFacingLeft,
            hatch.loc.y + hatch.tile.trigger.y));
        if (hatch.spawnFacingLeft)
            newLix.turn();
        lixvecImpl ~= newLix;
        recordSpawnedFromHatch();
        _previousSpawn = ow.state.age;
        do {
            nextHatch = (nextHatch + 1) % ow.state.hatches.len;
        }
        while (! ow.state.hatches[nextHatch].hasOwner(this.style));
    }


    ///////////////////////////////////////////////////////////////////////////
    // Nuke
    ///////////////////////////////////////////////////////////////////////////

    void recordNukePressedAt(Phyu u) @nogc { _nukePressedAt = u; }

    /*
     * Levels with #NUKE_NEEDS_ALL: A nuke press is only a vote. It doesn't
     * nuke, doesn't stop our assignments, and can't be withdrawn. GameModel
     * calls recordNukePressedAt for every tribe when the last vote arrives.
     */
    void recordNukeVoteAt(Phyu u) @nogc { _nukeVotedAt = u; }

    const pure nothrow @safe @nogc {
        bool hasNuked() { return ! _nukePressedAt.empty; }
        bool hasVotedForNuke() { return ! _nukeVotedAt.empty; }
        bool prefersGameToEnd() { return ! prefersGameToEndSince.empty; }
        bool triggersOvertime()
        {
            immutable ret = prefersGameToEnd && hasScored;
            assert (ret == ! triggersOvertimeSince.empty);
            return ret;
        }

        private Optional!Phyu finishedRaceAt()
        {
            return rules.mustNukeWhen == RuleSet.MustNukeWhen.raceToFirstSave
                ? _firstScoring : no!Phyu;
        }

        Optional!Phyu prefersGameToEndSince()
        {
            return optmin(_nukePressedAt, _outOfLixSince, finishedRaceAt);
        }

        Optional!Phyu triggersOvertimeSince()
        out (ret) {
            assert (ret.empty != (prefersGameToEnd && hasScored));
        }
        do {
            if (! hasScored) {
                return no!Phyu;
            }
            return optmin(
                hasNuked ? optmax(_nukePressedAt, _firstScoring) : no!Phyu,
                outOfLix ? optmax(_outOfLixSince, _firstScoring) : no!Phyu,
                finishedRaceAt);
        }
    }
}

/*
 * Spawning in turns, for levels with #SPAWN_IN_TURNS 1 (and only these):
 * Only one lix spawns per spawn interval in total, not one per tribe.
 * The tribes take turns in the order of (inTurnOrder). A tribe without lix
 * left in its hatches, or whose handicap delays its first spawn beyond now,
 * loses its turn to the next tribe in that order. The first lix spawns at
 * Tribe.firstSpawnWithoutHandicap, like in levels without spawning in turns.
 *
 * Returns the tribe that should spawn a lix at (now), or null if nobody.
 * We derive everything from the tribes' previous spawns; there is no extra
 * state to keep in savestates.
 */
Tribe tribeToSpawnInTurns(Tribe[] inTurnOrder, in Phyu now)
    pure nothrow @safe @nogc
{
    immutable int numTribes = inTurnOrder.len;
    int latest = -1; // index of the tribe that spawned most recently
    foreach (int i; 0 .. numTribes) {
        const tribe = inTurnOrder[i];
        if (! tribe.previousSpawn.empty && (latest < 0
            || tribe.previousSpawn.front
            > inTurnOrder[latest].previousSpawn.front)
        ) {
            latest = i;
        }
    }
    immutable Phyu due = latest < 0 ? Tribe.firstSpawnWithoutHandicap
        : Phyu(inTurnOrder[latest].previousSpawn.front
            + inTurnOrder[latest].rules.spawnInterval);
    if (now < due) {
        return null;
    }
    foreach (int k; 0 .. numTribes) {
        Tribe candidate = inTurnOrder[(latest + 1 + k) % numTribes];
        if (candidate.lixInHatch > 0
            && now >= candidate.firstSpawnIncludingHandicap
        ) {
            return candidate;
        }
    }
    return null;
}

unittest {
    // Two tribes share a hatch, 3 lix each, spawn interval 10.
    Tribe[] makeTribes(int initialLix)
    {
        return [new Tribe(Tribe.RuleSet(Style.red, initialLix, 0, 10)),
            new Tribe(Tribe.RuleSet(Style.blue, initialLix, 0, 10))];
    }
    // Play spawns from now = 1 to 200, the way GameModel would.
    string spawnLog(Tribe[] trs)
    {
        import std.format;
        string ret;
        foreach (int u; 1 .. 200) {
            Tribe tr = tribeToSpawnInTurns(trs, Phyu(u));
            if (tr is null) {
                continue;
            }
            tr.recordSpawnedFromHatch();
            tr._previousSpawn = Phyu(u);
            ret ~= format!"%s@%d "(tr.style, u);
        }
        return ret;
    }
    // Red goes first, then they alternate, one lix per interval in total.
    assert (spawnLog(makeTribes(3))
        == "red@60 blue@70 red@80 blue@90 red@100 blue@110 ");

    // Blue runs out first: red continues alone at the full rate.
    auto uneven = makeTribes(3);
    uneven[1].stopSpawningAnyMoreLixBecauseWeAreNuking();
    assert (spawnLog(uneven) == "red@60 red@70 red@80 ");

    // The order of the array is the order of the turns, not the style.
    auto blueFirst = makeTribes(2);
    blueFirst = [blueFirst[1], blueFirst[0]];
    assert (spawnLog(blueFirst) == "blue@60 red@70 blue@80 red@90 ");

    // Three tribes take turns cyclically.
    auto three = makeTribes(2)
        ~ new Tribe(Tribe.RuleSet(Style.yellow, 2, 0, 10));
    assert (spawnLog(three)
        == "red@60 blue@70 yellow@80 red@90 blue@100 yellow@110 ");

    // Without spawning in turns, each tribe has its own clock,
    // and two tribes that share a hatch spawn at the same time.
    auto own = makeTribes(2);
    foreach (tr; own) {
        assert (tr.phyuOfNextSpawn == some(Phyu(60)));
    }
}

/*
 * Nuke by vote, for battles in levels with #NUKE_NEEDS_ALL (and only these):
 * Record (voter)'s vote at (now). If now every tribe in (allPlayerTribes)
 * has voted, the nuke starts for all of them at (now), and we return true.
 * Repeated votes change nothing; there is no way to withdraw a vote.
 * Tribes that are out of lix must vote, too, as in the original Lemmings;
 * but such a tribe prefers the game to end anyway, and if it has scored,
 * it starts the overtime, after which the game ends without votes.
 */
bool voteForNuke(Tribe voter, Tribe[] allPlayerTribes, in Phyu now)
in { assert (allPlayerTribes.canFind!(tr => tr is voter)); }
do {
    if (voter.hasVotedForNuke || voter.hasNuked) {
        return false;
    }
    voter.recordNukeVoteAt(now);
    if (! allPlayerTribes.all!(tr => tr.hasVotedForNuke)) {
        return false;
    }
    foreach (tr; allPlayerTribes) {
        tr.recordNukePressedAt(now);
    }
    return true;
}

unittest {
    auto red = new Tribe(Tribe.RuleSet(Style.red, 2, 0, 10));
    auto blue = new Tribe(Tribe.RuleSet(Style.blue, 2, 0, 10));
    Tribe[] both = [red, blue];

    // One vote: no nuke, red may still play, no overtime from the vote.
    assert (! voteForNuke(red, both, Phyu(100)));
    assert (red.hasVotedForNuke && ! red.hasNuked && ! blue.hasNuked);
    assert (! red.prefersGameToEnd);
    assert (! voteForNuke(red, both, Phyu(110))); // repeating changes nothing
    assert (red._nukeVotedAt == some(Phyu(100)));

    // The last vote nukes everybody at once.
    assert (voteForNuke(blue, both, Phyu(120)));
    assert (red.hasNuked && blue.hasNuked);
    assert (red.prefersGameToEndSince == some(Phyu(120)));
    assert (blue.prefersGameToEndSince == some(Phyu(120)));

    // A tribe that is out of lix must vote, too; but if it has scored,
    // it triggers the overtime on its own, as without the vote rule.
    auto yellow = new Tribe(Tribe.RuleSet(Style.yellow, 1, 0, 10));
    auto green = new Tribe(Tribe.RuleSet(Style.green, 1, 0, 10));
    yellow.recordSpawnedFromHatch();
    yellow.recordOutToLeaver(Phyu(200));
    yellow.addSaved(Style.yellow, Phyu(200));
    yellow.recordLeaverDone();
    assert (yellow.outOfLix && yellow.triggersOvertime);
    assert (! voteForNuke(green, [yellow, green], Phyu(210)));
    assert (! green.hasNuked && ! yellow.hasNuked);
    assert (voteForNuke(yellow, [yellow, green], Phyu(220)));
    assert (green.hasNuked && yellow.hasNuked);
}

private:

/*
 * optmin(x, y) == the usual min(x, y).
 * optmin(x, none) == x: We discard (none) before applying min to the rest.
 * optmin(none, none) == none.
 */
Optional!Phyu optreduce(alias pairingFunc)(Optional!Phyu[] nrs...)
    pure nothrow @safe @nogc
{
    auto usefuls = nrs[].joiner; // Range of Phyus: all nonempty optionals.
    if (usefuls.empty) {
        return no!Phyu;
    }
    Phyu accum = usefuls.front; // Avoid std.algorithm.reduce, it throws.
    usefuls.popFront();
    while (! usefuls.empty) {
        accum = pairingFunc(accum, usefuls.front);
        usefuls.popFront;
    }
    return accum.some;
}

alias optmin = optreduce!min;
alias optmax = optreduce!max;

unittest {
    immutable x = Optional!Phyu(Phyu(8));
    immutable y = Optional!Phyu(Phyu(7));
    immutable z = no!Phyu;
    assert (optmin(x, y) == y);
    assert (optmin(y, z) == y);
    assert (optmin(x, z) == x);
    assert (optmin(z, y, z) == y);
    assert (optmin(z, z, z) == no!Phyu);
    assert (optmin() == no!Phyu);
}
