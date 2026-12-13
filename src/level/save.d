module level.save;

import std.algorithm;
import std.conv;
import std.stdio;
import std.string;

import glo = basics.globals;
import file.filename;
import file.io;
import file.log;
import graphic.color;
import level.level;
import tile.group;
import tile.occur;
import tile.abstile;

package void implSaveToFile(const(Level) level, in Filename fn)
{
    try {
        std.stdio.File file = fn.openForWriting();
        saveToFile(level, file);
        file.close();
    }
    catch (Exception e) {
        log(e.msg);
    }
}

public void saveToFile(const(Level) l, std.stdio.File file)
in { assert (l); }
do {
    file.writeln(IoLine.Dollar(glo.levelBuilt, l.built));
    file.writeln(IoLine.Dollar(glo.levelAuthor, l.author));
    if (l.md.nameGerman.length > 0)
        file.writeln(IoLine.Dollar(glo.levelNameGerman, l.md.nameGerman));
    file.writeln(IoLine.Dollar(glo.levelNameEnglish, l.md.nameEnglish));
    if (l.music.length > 0)
        file.writeln(IoLine.Dollar(glo.levelMusic, l.music));
    file.writeln();

    file.writeln(IoLine.Hash(glo.levelIntendedNumberOfPlayers,
                                    l.intendedNumberOfPlayers));
    foreach (const string tag; l.tags) {
        file.writeln(IoLine.Dollar(glo.levelTag, tag));
    }
    if (l.tags.length > 0) {
        file.writeln();
    }

    file.writeln(IoLine.Hash(glo.levelSizeX, l.topology.xl));
    file.writeln(IoLine.Hash(glo.levelSizeY, l.topology.yl));
    if (l.topology.torusX || l.topology.torusY) {
        file.writeln(IoLine.Hash(glo.levelTorusX, l.topology.torusX));
        file.writeln(IoLine.Hash(glo.levelTorusY, l.topology.torusY));
    }
    if (l.bgColor != color.black) {
        ubyte r, g, b;
        al_unmap_rgb(l.bgColor, &r, &g, &b);
        file.writeln(IoLine.Hash(glo.levelBackgroundRed,   r));
        file.writeln(IoLine.Hash(glo.levelBackgroundGreen, g));
        file.writeln(IoLine.Hash(glo.levelBackgroundBlue,  b));
    }

    file.writeln();
    if (l.intendedNumberOfPlayers > 1 && l.overtimeSeconds != 0)
        file.writeln(IoLine.Hash(glo.levelSeconds, l.overtimeSeconds));
    file.writeln(IoLine.Hash(glo.levelInitial,  l.initial ));
    if (l.intendedNumberOfPlayers <= 1)
        file.writeln(IoLine.Hash(glo.levelRequired, l.required));
    file.writeln(IoLine.Hash(glo.levelSpawnint, l.spawnint));
    if (l.spawnInTurns)
        file.writeln(IoLine.Hash(glo.levelSpawnInTurns, 1));
    if (l.nukeNeedsAll)
        file.writeln(IoLine.Hash(glo.levelNukeNeedsAll, 1));
    if (l.carryOverMax > 0)
        file.writeln(IoLine.Hash(glo.levelCarryOverMax, l.carryOverMax));

    file.writeln();
    foreach (Ac sk, const int nr; l.skills.byKeyValue)
        if (nr != 0)
            file.writeln(IoLine.Hash(acToString(sk), nr));
    // Always write at least ex- or imploder, to determine ploder in panel.
    if (l.skills[Ac.imploder] == 0 && l.skills[Ac.exploder] == 0)
        file.writeln(IoLine.Hash(l.ploder.acToString, 0));

    // I assume that gadgets have no dependencies and generate valid IoLines
    // all by themselves. Write all gadget vectors to file.
    foreach (vec; l.gadgets) {
        if (vec != null)
            file.writeln();
        vec.map!(occ => occ.toIoLine).each!(line => file.writeln(line));
    }

    if (l.terrain != null)
        file.writeln();
    const(TileGroup)[] writtenGroups;
    foreach (ref const(TerOcc) occ; l.terrain) {
        file.writeDependencies(occ.tile, &writtenGroups);
        auto line = groupOrRegularTileLine(occ, writtenGroups);
        assert (line);
        file.writeln(line);
    }
}



// The optional $MUSIC line survives saving and loading, e.g., in the editor.
unittest {
    import std.array : join;
    Level roundTrip(Level src)
    {
        auto f = std.stdio.File.tmpfile();
        saveToFile(src, f);
        f.flush();
        f.rewind();
        ubyte[] bytes = f.byChunk(4096).join;
        return new Level(cast (immutable(void)[]) bytes.idup);
    }
    Level a = new Level();
    a.md.nameEnglish = "Music test";
    a.music = "orig-lemmings/cancan";
    Level b = roundTrip(a);
    assert (b.music == "orig-lemmings/cancan", b.music);
    assert (b == a);
    a.music = "";
    assert (b != a);
    assert (roundTrip(a).music == "");

    // Likewise #SPAWN_IN_TURNS. Without it, levels don't get the line.
    import std.string : indexOf;
    auto lines(Level l)
    {
        auto f = std.stdio.File.tmpfile();
        saveToFile(l, f);
        f.flush();
        f.rewind();
        return cast (string) f.byChunk(4096).join.idup;
    }
    assert (! a.spawnInTurns);
    assert (lines(a).indexOf("SPAWN_IN_TURNS") < 0);
    a.intendedNumberOfPlayers = 2;
    a.spawnInTurns = true;
    assert (lines(a).indexOf("#SPAWN_IN_TURNS 1") >= 0);
    b = roundTrip(a);
    assert (b.spawnInTurns);
    assert (b == a);
    b.spawnInTurns = false;
    assert (b != a);
    assert (! roundTrip(b).spawnInTurns);

    // Likewise #NUKE_NEEDS_ALL and #CARRY_OVER_MAX.
    assert (lines(a).indexOf("NUKE_NEEDS_ALL") < 0);
    assert (lines(a).indexOf("CARRY_OVER_MAX") < 0);
    a.nukeNeedsAll = true;
    a.carryOverMax = 80;
    assert (lines(a).indexOf("#NUKE_NEEDS_ALL 1") >= 0);
    assert (lines(a).indexOf("#CARRY_OVER_MAX 80") >= 0);
    b = roundTrip(a);
    assert (b.nukeNeedsAll && b.carryOverMax == 80);
    assert (b == a);
    b.carryOverMax = 0;
    assert (b != a);
    b.carryOverMax = 80;
    b.nukeNeedsAll = false;
    assert (b != a);
}

///////////////////////////////////////////////////////////////////////////////
private: ///////////////////////////////////////////////////////////// :private
///////////////////////////////////////////////////////////////////////////////



// Returns null if we can't resolve the occurrence back to key.
// Returns an IoLine with non-null text1 otherwise.
private IoLine groupOrRegularTileLine(
    in TerOcc occ,
    in const(TileGroup)[] writtenGroups)
out (ret) {
    assert (ret is null || ret.text1 != null);
}
do {
    auto ret = occ.toIoLine();
    if (ret.text1 == null) {
        auto id = writtenGroups.countUntil(occ.tile);
        if (id >= 0)
            ret.text1 = "%s%d".format(glo.levelUseGroup, id);
    }
    return (ret.text1 != null) ? ret : null;
}

private void writeDependencies(
    std.stdio.File file,
    in AbstractTile tile,
    const(TileGroup)[]* written
) {
    if (canFind(*written, tile))
        return;
    // Recursive traversal of the dependencies
    foreach (dep; tile.dependencies)
        if (! canFind(*written, dep))
            file.writeDependencies(dep, written);
    assert (tile.dependencies.all!(dep => canFind(*written, dep)
        || dep.dependencies.empty), "I don't write non-groups (that have no "
        ~ "dependencies) to the list, but everything else should be there.");
    // The workload of this recursive function
    if (! canFind(*written, tile)
        && tile.dependencies.length != 0 // This is a group, can be dependency.
    ) {
        auto group = cast (const(TileGroup)) tile;
        assert (group);
        assert (! group.dependencies.canFind(group));
        scope (exit)
            *written ~= group;
        file.writeln(IoLine.Dollar(glo.levelBeginGroup,
                                   written.length.to!string));
        scope (exit)
            file.writeln(IoLine.Dollar(glo.levelEndGroup, ""));
        foreach (elem; group.key.elements) {
            auto line = groupOrRegularTileLine(elem, *written);
            assert (line, "We should only write groups when all elements "
                ~ "are either already-written groups or plain tiles!");
            file.writeln(line);
        }
    }
}
