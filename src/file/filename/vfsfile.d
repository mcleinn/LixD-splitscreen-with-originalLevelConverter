module file.filename.vfsfile;

/* A virtual file system, together with VfsFilename that points into this
 * virtual filesystem. Most Filenames in the application are VfsFilenames.
 *
 * When you want to read data from a VfsFilename, vfs scans multiple
 * directories in a fixed order, and returns the first found file.
 *
 * I haven't tested how this works for multiple read-only directories!
 * file.search should be incorporated in this module, that's one problem.
 *
 * When you want to write data to a VfsFilename, vfs gives you a set location,
 * typically the most important directory to read from.
 *
 * Local overlay: If the writing root has a directory local/, then paths
 * in data/, images/, levels/, and music/ (but not data/user/) are looked up
 * in local/ first, as if local/ were one more read-only root in front of
 * all others. Names stay rootless: local/levels/a.txt is levels/a.txt.
 * We never write into local/. Paths outside the four dirs, e.g. the menu
 * themes in local/themes/, are ordinary paths below the normal roots.
 */

import std.algorithm;
import std.array; // property empty
import std.conv; // to!long for string length
import std.file;
import std.string;
import std.stdio; // File
import std.utf;

import basics.help;
import file.filename.base;
import file.filename.fhs;

public alias VfsFilename = immutable(_VfsFilename);

// You should call this before you make calls to any other public function.
// This will decide whether we're FHS-installed or self-contained.
public void initialize()
{
    rootForWriting = getRootForWriting();
    rootsForReading = getRootsForReading();
    immutable local = rootForWriting ~ overlayDirName;
    overlayRoot = std.file.exists(local) && std.file.isDir(local) ? local : "";
    rootsWithOverlay = overlayRoot == "" ? rootsForReading
        : overlayRoot ~ rootsForReading;
}

/*
 * True if the file exists in the local overlay. Then writing to this name
 * would go to the normal tree, and the overlay file would hide the result.
 */
public bool isHiddenByOverlay(Filename fn) nothrow
{
    auto vfs = cast (VfsFilename) fn;
    if (vfs is null || overlayRoot == "" || ! isOverlaid(vfs.rootless))
        return false;
    try {
        immutable realFile = overlayRoot ~ vfs.rootless;
        return std.file.exists(realFile) && ! std.file.isDir(realFile);
    }
    catch (Exception)
        return false;
}

/*
 * A file named on the command line is relative to the working directory.
 * If it points into the Lix tree or into the local overlay, e.g.,
 * local/levels/a.txt, or if it doesn't exist there but is a game-relative
 * name like levels/a.txt that exists in the overlay, return the VfsFilename.
 * Then replays record levels/a.txt. Without an overlay, return arg as before.
 */
public Filename preferVfsForArgument(Filename arg) nothrow
{
    if (rootForWriting == "") {
        // Command-line arguments are parsed before the usual initialization.
        try
            initialize();
        catch (Exception)
            return arg; // Not in a Lix tree; we'll report that later.
    }
    if (arg is null || cast (VfsFilename) arg || overlayRoot == "")
        return arg;
    string s = arg.rootless;
    if (! s.startsWith("./") && ! s.startsWith("../") && ! s.startsWith("/")
        && ! (s.length >= 2 && s[1] == ':'))
        s = "./" ~ s;
    VfsFilename inTree = new VfsFilename(s);
    if (inTree.rootless != s && isOverlaid(inTree.rootless)
        && inTree.fileExists)
        return inTree;
    VfsFilename gameRelative = new VfsFilename(arg.rootless);
    if (! arg.fileExists && isOverlaid(gameRelative.rootless)
        && gameRelative.fileExists)
        return gameRelative;
    return arg;
}

private class _VfsFilename : IFilename {
private:
    immutable string _rootless;
    immutable string _extension;
    immutable string _rootlessNoExt;
    immutable string _file;
    immutable string _fileNoExts;
    immutable string _dirRootless;
    immutable string _dirInnermost;
    immutable char _preExtension;

public:
    @property nothrow immutable string rootless()       { return _rootless; }
    @property nothrow immutable string extension()      { return _extension; }
    @property nothrow immutable string file()           { return _file; }
    @property nothrow immutable string rootlessNoExt()  { return _rootlessNoExt; }
    @property nothrow immutable string fileNoExtNoPre() { return _fileNoExts; }
    @property nothrow immutable string dirRootless()    { return _dirRootless; }
    @property nothrow immutable string dirInnermost()   { return _dirInnermost; }
    @property nothrow immutable char   preExtension()   { return _preExtension; }

    // Throws Exception if file not found in any of the VFS trees.
    std.stdio.File openForReading(in string mode = "r") immutable
    {
        auto resolved = resolveForReading(this, LookFor.files);
        if (resolved == "")
            // FileException will add "file not found" to the message anyway?
            throw new FileException(format!"VFS file `%s'"(_rootless));
        return std.stdio.File(resolved, mode);
    }

    // I believe this throws if it can't open the file or mkdir -p its dir.
    std.stdio.File openForWriting(in string mode = "w") immutable
    {
        assert (rootForWriting != "", "call VFS initialize before this");
        this.mkdirRecurse();
        return std.stdio.File(rootForWriting ~ rootless, mode);
    }

    // Silently returns null if file not found
    string stringForReading() immutable nothrow
    {
        return resolveForReading(this, LookFor.filesAndDirs);
    }

    // throws on error
    const(void)[] readIntoVoidArray() immutable
    {
        return std.file.read(resolveForReading(this, LookFor.files));
    }

    string stringForWriting() immutable
    {
        assert (rootForWriting != "", "call VFS initialize before this");
        this.mkdirRecurse();
        return rootForWriting ~ rootless;
    }

    // Test if a file exists for reading in one of the trees.
    // VfsFilenames like a/b/ with trailing slash are considered dirs,
    // they won't even get tested by the file-system functions.
    // Maybe too slow because I rely on the internal throwing?
    bool fileExists() immutable nothrow
    {
        if (rootless.length && rootless[$-1] == '/')
            return false;
        return resolveForReading(this, LookFor.files) != "";
    }

    // dirExists(a/b/) checks if b exists.
    // dirExists(a/b/c) checks if b exists, no matter whether file c is inside.
    bool dirExists() immutable nothrow
    {
        return resolveForReading(guaranteedDirOnly, LookFor.dirs) != "";
    }

    // Throws if the dir doesn't exist after the system call.
    void mkdirRecurse() immutable
    {
        assert (rootForWriting != "", "call VFS initialize() first");
        std.file.mkdirRecurse(rootForWriting ~ dirRootless);
        if (! dirExists)
            throw new FileException("cannot mkdirRecurse(" ~ dirRootless ~ ")");
    }

    // Throws on error.
    // You can only delete files in the writing tree. The GUI will probably
    // offer you to delete many files, even if they are in read-only trees,
    // and this function will then have no effect. Design hole, I have to
    // find a good solution.
    void deleteFile() immutable
    {
        assert (rootForWriting != "", "call VFS initialize() first");
        if (isHiddenByOverlay(this))
            // Deleting in the writing tree would delete the wrong file.
            throw new FileException(format!"VFS file `%s'"(_rootless),
                "is in " ~ overlayDirName ~ ", Lix doesn't delete there");
        immutable realFile = rootForWriting ~ rootless;
        if (std.file.exists(realFile))
            std.file.remove(realFile);
    }

    this(in string s) immutable nothrow
    {
        try
            s.validate();
        catch (Exception)
            return; // We are nothrow. Probably bad design

        assert (s.length < int.max);
        _rootless = pruneRoots(s);

        // Determine the extension by finding the last '.'
        int lastDot = _rootless.len - 1;
        int extensionLength = 0;
        while (lastDot >= 0 && _rootless[lastDot] != '.') {
            // Dots that precede the final slash don't count as an extension
            // separator, because they're in directory names.
            if (_rootless[lastDot] == '/') {
                lastDot = -1;
                extensionLength = 0;
            }
            else {
                --lastDot;
                ++extensionLength;
            }
        }
        // Now, (lastDot == -1) holds iff there is no dot in the filename.
        // Don't mistake a pre-extension (1 uppercase letter) for an extension.
        if (lastDot >= 0 && (extensionLength >= 2
            || (extensionLength >= 1 &&
                ! (_rootless[lastDot + 1] >= 'A'
                && _rootless[lastDot + 1] <= 'Z')
            ))) {
            _extension     = _rootless[lastDot .. $];
            _rootlessNoExt = _rootless[0 .. lastDot];
        }
        else {
            // extension stays empty
            _rootlessNoExt = _rootless;
        }
        // Determine the pre-extension or leave it at '\0'.
        if (lastDot >= 2 && _rootless[lastDot - 2] == '.'
            && (_rootless[lastDot - 1] >= 'A'
            &&  _rootless[lastDot - 1] <= 'Z')
        ) {
            _preExtension = _rootless[lastDot - 1];
        }
        else
            _preExtension = 0;

        // Determine the file.
        int lastSlash = _rootless.len - 1;
        while (lastSlash >= 0 && _rootless[lastSlash] != '/')
            --lastSlash;
        if (lastSlash >= 0) {
            _file        = _rootless[lastSlash + 1 .. $];
            _dirRootless = _rootless[0 .. lastSlash + 1];
        }
        else {
            _file = _rootless;
            _dirRootless = "";
        }
        // _fileNoExts is _file chopped off at the dot before the pre-ext.
        // If there is no pre-ext, it's _file chopped off at dot before ext.
        int fp = _file.len - _extension.len - (_preExtension == 0 ? 0 : 2);
        _fileNoExts = fp > 0 ? _file[0 .. fp] : _file;

        // find the innermost dir, based on the now-set dirRootless.
        // sls = "second-last slash"
        int sls = _dirRootless.len - 1;
        // don't treat the final slash as the second-to-last slash
        if (sls >= 0 && _dirRootless[sls] == '/')
            --sls;
        while (sls >= 0 && _dirRootless[sls] != '/')
            --sls;
        // sls can be -1, or somewhere in the file. Start behind this.
        // Contain the trailing slash of the directory.
        _dirInnermost = _dirRootless[sls + 1 .. $];
    }

    override bool
    opEquals(Object rhs_obj) const
    {
        auto rhs = cast (const typeof(this)) rhs_obj;
        return rhs && this._rootless == rhs._rootless;
    }

    // This function exists only to please the runtime during AA lookup.
    // I got runtime crashes due to missing opCmp, but no compiler errors. :-/
    override int opCmp(Object rhs)
    {
        auto r = cast (immutable(typeof(this))) rhs;
        auto l = cast (immutable(typeof(this))) this;
        return r.fnLessThan(l) - l.fnLessThan(r);
    }

    @trusted override size_t toHash() const nothrow
    {
        return typeid(_rootless).getHash(&_rootless);
    }

    VfsFilename guaranteedDirOnly() immutable nothrow
    {
        assert (dirRootless.empty || dirRootless[$-1] == '/');
        return file.length == 0 ? this : new VfsFilename(dirRootless);
    }

protected:
    MutFilename[] findImpl(in SpanMode spanMode,
                           in bool wantDirs, in string what) immutable
    {
        assert (! rootsForReading.empty);
        const roots = rootsFor(dirRootless);
        MutFilename[] ret;
        ROOTS: foreach (root; roots) {
            string oneDir = root ~ dirRootless;
            if (! std.file.exists(oneDir) || ! std.file.isDir(oneDir))
                continue ROOTS;
            // true = follow symlinks
            ret ~= std.file.dirEntries(oneDir, spanMode, true)
                .filter!(f => std.file.isDir(f.name) == wantDirs
                           && f.name.hasEnding(what))
                .map!(s => s.tr("\\", "/") ~ (wantDirs ? "/" : ""))
                .map!(s => MutFilename(new VfsFilename(s)))
                .array;
        }
        if (roots.length == 1)
            return ret;
        return ret.sort!fnLessThan.uniq.array;
    }
}
// end class

unittest
{
    auto a = new VfsFilename("mydir/anotherdir/many.dots.in.this.one.txt");
    assert (a.extension == ".txt");
    assert (a.preExtension == 0);
    assert (a.file == "many.dots.in.this.one.txt");
    assert (a.fileNoExtNoPre == "many.dots.in.this.one");
    assert (a.dirRootless == "mydir/anotherdir/");

    Filename b = new VfsFilename("mydir/anotherdir/myfile.with.dots.P.txt");
    assert (b.preExtension == 'P');
    assert (b.file == "myfile.with.dots.P.txt");
    assert (b.fileNoExtNoPre == "myfile.with.dots");

    Filename c = new VfsFilename("noslashes");
    assert (c.file == "noslashes");
    assert (c.dirRootless == "");

    Filename d = new VfsFilename("dot.before/last/slash");
    assert (d.extension == "");
    assert (d.rootlessNoExt == "dot.before/last/slash");
    assert (d.file == "slash");
    assert (d.dirRootless == "dot.before/last/");
}

// #################################################################### private

private:

string rootForWriting;
string[] rootsForReading; // Try the roots from from to back.
                                  // The local, writeable root should be first.
                                  // The computer-global root should be last.
string overlayRoot; // rootForWriting ~ overlayDirName, or "" if no such dir
string[] rootsWithOverlay; // overlayRoot, then rootsForReading

enum overlayDirName = "local/";
static immutable overlaidDirs = ["data/", "images/", "levels/", "music/"];

// Does the overlay apply to this rootless path?
bool isOverlaid(in string rootless) nothrow @nogc
{
    if (rootless.startsWith("data/user/"))
        return false; // Lix writes there, overlay files would hide that
    foreach (dir; overlaidDirs)
        if (rootless.startsWith(dir))
            return true;
    return false;
}

// The roots to search for this rootless path, front to back.
const(string)[] rootsFor(in string rootless) nothrow @nogc
{
    return isOverlaid(rootless) ? rootsWithOverlay : rootsForReading;
}

enum LookFor { files, dirs, filesAndDirs }

string resolveForReading(VfsFilename fn, in LookFor lookFor) nothrow
{
    assert (rootsForReading.length, "call VFS initialize() before this");
    assert (fn !is null, "Don't pass null VfsFilenames to this.");
    try foreach (root; rootsFor(fn.rootless)) {
        immutable realFile = root ~ fn.rootless;
        if (! std.file.exists(realFile))
            continue;
        immutable bool dir = std.file.isDir(realFile);
        if (lookFor == LookFor.filesAndDirs
            || lookFor == LookFor.files && ! dir
            || lookFor == LookFor.dirs && dir)
            return realFile;
    }
    catch (Exception)
        { }
    return null;
}

string pruneRoots(in string tail) nothrow @nogc
{
    // local/themes/x is no overlay path; keep it as local/themes/x.
    if (overlayRoot != "" && tail.startsWith(overlayRoot)
        && isOverlaid(tail[overlayRoot.length .. $]))
        return pruneRoots(tail[overlayRoot.length .. $]);
    foreach (root; rootsForReading)
        if (tail.startsWith(root))
            return pruneRoots(tail[root.length .. $]);
    return tail;
}

unittest {
    import std.conv;
    import basics.globals;
    initialize();
    Filename fn = new VfsFilename(basics.globals.dirDataSound.rootless ~
        "hatch.ogg");
    assert (fn !is null);
    assert (fn.rootless != "");
    assert (fn.fileExists, "unittest relies on sound file `hatch.ogg'");
    Filename fn2 = new VfsFilename(fn.stringForReading);
    assert (fn == fn2);
}

// The local overlay, in a temporary tree with its own roots.
unittest {
    import std.process : thisProcessID;
    import file.filename.argfile;
    immutable base = format!"%s/lix-vfs-overlay-test-%d/"(
        std.file.tempDir.tr("\\", "/").chomp("/"), thisProcessID);
    void put(string rootless, string content = "x")
    {
        std.file.mkdirRecurse(base ~ rootless[0 .. rootless.lastIndexOf('/')]);
        std.file.write(base ~ rootless, content);
    }
    put("images/a.png", "normal");
    put("levels/both.txt", "normal");
    put("levels/normal.txt");
    put("levels/dir/n.txt");
    put("local/levels/both.txt", "local");
    put("local/levels/onlylocal.txt");
    put("local/levels/dir/l.txt");
    put("local/levels/newdir/x.txt");
    put("local/data/user/hidden.txt");
    put("local/themes/t/theme.txt");
    put("local/local/themes/t/theme.txt"); // overlay must not see this

    immutable oldW = rootForWriting, oldO = overlayRoot;
    immutable string[] oldR = rootsForReading.idup, oldRO = rootsWithOverlay.idup;
    scope (exit) {
        rootForWriting = oldW;
        rootsForReading = oldR.dup;
        overlayRoot = oldO;
        rootsWithOverlay = oldRO.dup;
        std.file.rmdirRecurse(base);
    }
    void setRoots(bool withLocal)
    {
        rootForWriting = base;
        rootsForReading = [ base ];
        overlayRoot = withLocal ? base ~ overlayDirName : "";
        rootsWithOverlay = withLocal ? [ overlayRoot, base ] : [ base ];
    }
    string[] names(MutFilename[] arr) { return arr.map!(f => f.rootless).array; }
    string content(string rootless)
    {
        return cast (string) new VfsFilename(rootless).readIntoVoidArray;
    }

    setRoots(true);
    // Reading: local wins, else the normal file.
    assert (content("levels/both.txt") == "local");
    assert (content("images/a.png") == "normal");
    assert (new VfsFilename("levels/onlylocal.txt").fileExists);
    assert (new VfsFilename("levels/newdir/").dirExists);
    // Names stay rootless, independent of where the file is.
    assert (new VfsFilename(base ~ "local/levels/dir/l.txt").rootless
        == "levels/dir/l.txt");
    assert (new VfsFilename(base ~ "levels/dir/n.txt").rootless
        == "levels/dir/n.txt");
    // Listings: union, sorted, without duplicates.
    auto lv = new VfsFilename("levels/");
    assert (names(lv.findFiles) == [ "levels/both.txt", "levels/normal.txt",
        "levels/onlylocal.txt" ], names(lv.findFiles).to!string);
    assert (names(lv.findDirs) == [ "levels/dir/", "levels/newdir/" ]);
    assert (names(lv.findTree).length == 6);
    // data/user/ is not overlaid.
    assert (! new VfsFilename("data/user/hidden.txt").fileExists);
    // Themes: local/themes/ is an ordinary path below the normal root.
    auto th = new VfsFilename("local/themes/");
    assert (names(th.findDirs) == [ "local/themes/t/" ]);
    assert (new VfsFilename(base ~ "local/themes/t/theme.txt").rootless
        == "local/themes/t/theme.txt");
    // Writing goes to the normal root. Overlay files are hidden-by-overlay.
    assert (new VfsFilename("levels/onlylocal.txt").stringForWriting
        == base ~ "levels/onlylocal.txt");
    assert (! std.file.exists(base ~ "levels/onlylocal.txt")); // only mkdir
    assert (isHiddenByOverlay(new VfsFilename("levels/both.txt")));
    assert (! isHiddenByOverlay(new VfsFilename("levels/normal.txt")));
    assert (! isHiddenByOverlay(new VfsFilename("local/themes/t/theme.txt")));
    // Deleting an overlay file must not delete the hidden normal file.
    bool threw = false;
    try new VfsFilename("levels/both.txt").deleteFile();
    catch (FileException)
        threw = true;
    assert (threw && std.file.exists(base ~ "levels/both.txt"));
    // Command-line arguments: Paths into the overlay become rootless.
    auto arg = new ArgumentFilename(base ~ "local/levels/dir/l.txt");
    assert (preferVfsForArgument(arg).rootless == "levels/dir/l.txt");
    assert (preferVfsForArgument(arg).fileExists);

    // Without local/, everything is as before.
    setRoots(false);
    assert (content("levels/both.txt") == "normal");
    assert (! new VfsFilename("levels/onlylocal.txt").fileExists);
    assert (names(lv.findDirs) == [ "levels/dir/" ]);
    assert (new VfsFilename(base ~ "local/levels/dir/l.txt").rootless
        == "local/levels/dir/l.txt");
    assert (preferVfsForArgument(arg) is arg);
}
